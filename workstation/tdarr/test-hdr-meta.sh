#!/usr/bin/env bash
# Tests hdr-meta on generated video. Set CLIP to also test a real film.
# Needs ffmpeg (libx265), ffprobe, mkvmerge, mkvpropedit, xxd, python3, dovi_tool and hdr10plus_tool.

# The cases are functions that "run" calls by name.
# shellcheck disable=SC2329
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
hdr_meta=$here/hdr-meta
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

frames=120
rate=24000/1001

fail() { echo "  $*" >&2; exit 1; }

# The fixtures.

encode_source() { # FRAMES OUT.hevc [x265 parameters] [ffmpeg filter]
  ffmpeg -v error -nostdin -f lavfi -i "testsrc2=s=320x180:r=$rate" -frames:v "$1" -vf "${4:-null}" \
    -pix_fmt yuv420p10le -c:v libx265 -preset ultrafast \
    -x265-params log-level=error:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:repeat-headers=1${3:+:$3} \
    -f hevc "$2"
}

hdr10p_json() { # FRAMES OUT.json
  local i sep=''
  {
    printf '{"JSONInfo":{"HDR10plusProfile":"B","Version":"1.0"},"SceneInfo":['
    for ((i = 0; i < $1; i++)); do
      printf '%s{"BezierCurveData":{"Anchors":[0,128,256,384,512,640,768,896,1000],"KneePointX":0,"KneePointY":0},' "$sep"
      printf '"LuminanceParameters":{"AverageRGB":%d,"LuminanceDistributions":{"DistributionIndex":[1,5,10,25,50,75,90,95,99],' $((100 + i))
      printf '"DistributionValues":[1,2,3,4,5,6,7,8,9]},"MaxScl":[1000,1000,1000]},"NumberOfWindows":1,'
      printf '"TargetedSystemDisplayMaximumLuminance":400,"SceneFrameIndex":%d,"SceneId":0,"SequenceFrameIndex":%d}' "$i" "$i"
      sep=,
    done
    printf '],"SceneInfoSummary":{"SceneFirstFrameIndex":[0],"SceneFrameNumbers":[%d]},"ToolInfo":{"Tool":"test","Version":"1"}}' "$1"
  } >"$2"
}

pgs() { # MILLISECONDS...: a picture subtitle track with an empty picture at each time
  local time
  for time; do
    time=$(printf '%08x' $((time * 90)))
    # The header has the time, the type (16: picture, 80: end) and the size of what follows.
    printf '5047%s0000000016000b014000b410000080000000' "$time"
    printf '5047%s00000000800000' "$time"
  done | xxd -r -p
}

film() { # VIDEO.hevc OUT.mkv [mkvmerge options for the video]
  local video=$1 out=$2
  shift 2
  mkvmerge -q -o "$out" --default-duration "0:${rate}p" --language 0:eng --track-name 0:Film "$@" "$video" \
    --language 0:eng --track-name "0:${audio_title:-Main}" "$work/${audio:-audio.mka}" \
    --language 0:dut "$work/${subs:-subs.srt}" \
    --chapters "$work/chapters.txt" \
    --attachment-mime-type image/jpeg --attach-file "$work/cover.jpg" \
    --attachment-mime-type font/ttf --attach-file "$work/font.ttf"
}

two_fields() { # OUT.mkv FILM.mkv TRACK OLD_LANGUAGE IETF_LANGUAGE
  cp "$2" "$1"
  # Setting the old field also sets the other one, so that one comes last.
  mkvpropedit -q "$1" --edit "track:$3" --set "language=$4" --edit "track:$3" --set "language-ietf=$5"
}

fixtures() {
  cd "$work"
  encode_source "$frames" plain.hevc
  hdr10p_json "$frames" hdr10p.json
  echo "{\"cm_version\":\"V29\",\"length\":$frames,\"level6\":{\"max_display_mastering_luminance\":1000,\"min_display_mastering_luminance\":1,\"max_content_light_level\":1000,\"max_frame_average_light_level\":400}}" >gen.json
  dovi_tool generate -j gen.json -p 8.1 -o gen.bin >/dev/null
  hdr10plus_tool inject -i plain.hevc -j hdr10p.json -o plus.hevc >/dev/null
  dovi_tool inject-rpu -i plain.hevc -r gen.bin -o dv.hevc >/dev/null
  dovi_tool inject-rpu -i plus.hevc -r gen.bin -o both.hevc >/dev/null

  ffmpeg -v error -nostdin -f lavfi -i sine=duration=5 -c:a ac3 audio.mka
  printf '1\n00:00:00,500 --> 00:00:01,500\nEen\n\n2\n00:00:03,000 --> 00:00:04,000\nTwee\n' >subs.srt
  printf 'CHAPTER01=00:00:00.000\nCHAPTER01NAME=One\nCHAPTER02=00:00:02.500\nCHAPTER02NAME=Two\n' >chapters.txt
  ffmpeg -v error -nostdin -f lavfi -i color=red:s=32x48 -frames:v 1 cover.jpg
  head -c 2000 /dev/urandom >font.ttf

  local kind
  for kind in both dv plus plain; do
    film "$kind.hevc" "$kind.mkv"
  done
  # The subtitles are before the sound.
  mkvmerge -q -o sound-last.mkv --track-order 0:0,0:2,0:1 plain.mkv
  # The same film with a gap in the sound, without a subtitle in the middle, and with another title.
  # The first and last times stay the same.
  ffmpeg -v error -nostdin -i audio.mka -c copy -bsf:a "noise=drop='between(n,20,60)'" gap.mka
  printf '1\n00:00:00,500 --> 00:00:01,500\nEen\n\n2\n00:00:02,000 --> 00:00:02,500\nMidden\n\n3\n00:00:03,000 --> 00:00:04,000\nTwee\n' >subs3.srt
  audio=gap.mka film plain.hevc audio-gap.mkv
  subs=subs3.srt film plain.hevc three-subs.mkv
  audio_title=Commentary film plain.hevc other-title.mkv
  # Two tracks have a title without text. mkvmerge leaves such a title out.
  cp plain.mkv empty-title.mkv
  mkvpropedit -q empty-title.mkv --edit track:a1 --set name= --edit track:s1 --set name=
  # Picture subtitles that are not in the order of their times. In the second film one has another time.
  pgs 500 3000 2000 4000 >unordered.sup
  pgs 500 3000 2100 4000 >moved.sup
  for kind in unordered moved; do
    subs=$kind.sup film plain.hevc "$kind.mkv"
  done
  # mkvmerge divides PCM sound into other packets than ffmpeg, and writes "fre" for "fra". The second
  # film also has a track with a codec delay.
  ffmpeg -v error -nostdin -i plain.mkv -map 0:V:0 -map 0:a -c copy -c:a pcm_s24le \
    -metadata:s:a:0 language=fra pcm.mkv
  ffmpeg -v error -nostdin -i pcm.mkv -i audio.mka -map 0 -map 1 -c copy pcm-delay.mkv
  # Codes with two letters. The second film has another language. mkvmerge does not know the last code.
  ffmpeg -v error -nostdin -i pcm.mkv -map 0 -map 0:a -c copy \
    -metadata:s:a:0 language=en -metadata:s:a:1 language=fr two-letters.mkv
  ffmpeg -v error -nostdin -i two-letters.mkv -map 0 -c copy \
    -metadata:s:a:0 language=en-US -metadata:s:a:1 language=fr-CA regions.mkv
  # MKV has an old language field and a field for IETF tags. They can say something else.
  two_fields two-fields.mkv two-letters.mkv a2 dut fr-CA
  two_fields one-language.mkv two-letters.mkv a2 dut nl-BE
  two_fields no-ietf.mkv two-letters.mkv a2 fre und
  two_fields no-old.mkv two-letters.mkv a2 und fr
  two_fields cantonese.mkv two-letters.mkv a2 chi yue
  ffmpeg -v error -nostdin -i two-letters.mkv -map 0 -c copy -metadata:s:a:1 language=de other-language.mkv
  ffmpeg -v error -nostdin -i two-letters.mkv -map 0 -c copy -metadata:s:a:1 language=in unknown-language.mkv
  # Streams 0 to 6: video, subtitles eng and fre, sound eng, forced fre, sound fre, dut out of order.
  mkvmerge -q -o languages.mkv --track-order 0:0,1:0,2:0,0:1,3:0,0:2,4:0 two-letters.mkv \
    --language 0:eng subs.srt --language 0:fre subs3.srt --language 0:fre --forced-display-flag 0:1 subs.srt \
    --language 0:dut unordered.sup
  two_fields subtitle-no-ietf.mkv languages.mkv s1 eng und
  two_fields subtitle-differs.mkv languages.mkv s1 eng fr
  two_fields dropped-differs.mkv languages.mkv s2 fre de
  two_fields dropped-hidden.mkv languages.mkv s2 fre en-US
  two_fields dropped-unknown.mkv languages.mkv s2 und und
  # Only subtitles in languages that nobody needs.
  mkvmerge -q -o foreign.mkv --subtitle-tracks 2,4 languages.mkv
  # H.265 in a TS file. ffprobe prints its streams two times.
  ffmpeg -v error -nostdin -i plain.mkv -i unordered.sup -map 0:V:0 -map 0:a -map 1 -c copy -metadata:s:a:0 language=eng \
    -metadata:s:s:0 language=eng transport.m2ts
  # The same with a codec delay, so that mkvmerge parses the tracks.
  mkvmerge -q -o languages-delay.mkv --track-order 0:0,0:1,0:2,0:3 languages.mkv audio.mka
  ffmpeg -v error -nostdin -i plain.mkv -map 0:V:0 -map 0:a -map 0:s -map_metadata -1 -map_metadata:s -1 \
    -map_chapters -1 -c copy -c:s mov_text -tag:v hvc1 -metadata:s:a:0 language=eng -metadata:s:s:0 language=fre languages.mp4
  # The same number of subtitles at the same times, but one has another text.
  sed 's/Twee/Twee en meer/' subs.srt >other-text.srt
  mkvmerge -q -o text.mkv pcm.mkv subs.srt
  mkvmerge -q -o other-text.mkv pcm.mkv other-text.srt
  # The video starts later than the audio.
  film both.hevc offset.mkv --sync 0:250
  # The frame rate is not constant.
  {
    echo '# timestamp format v2'
    awk -v n="$frames" 'BEGIN { for (i = 0; i < n; i++) printf "%.3f\n", i * 1001 / 24 + (i < n / 2 ? 0 : 300) }'
  } >vfr.txt
  mkvmerge -q -o vfr.mkv --timestamps 0:vfr.txt both.hevc audio.mka
  # Data that starts after the part that the tools look at.
  local i
  for ((i = 0; i < 4; i++)); do
    cat plain.hevc
  done >start.hevc
  for kind in dv plus; do
    cat start.hevc "$kind.hevc" >"late-$kind.hevc"
    mkvmerge -q -o "late-$kind.mkv" --default-duration "0:${rate}p" "late-$kind.hevc"
  done

  # Only a video track.
  mkvmerge -q -o video-only.mkv --default-duration "0:${rate}p" both.hevc
  # Static HDR10 data and pixels that are not square: in the video, and only in
  # the Matroska headers.
  local display='master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)'
  encode_source "$frames" static.hevc "$display"'L(10000000,50):max-cll=1000,400' setsar=4/3
  film static.hevc static.mkv --display-dimensions 0:1280x540
  film plain.hevc headers.mkv --aspect-ratio-factor 0:427/320 \
    --chromaticity-coordinates 0:0.68,0.32,0.265,0.69,0.15,0.06 --white-colour-coordinates 0:0.3127,0.329 \
    --max-luminance 0:1000 --min-luminance 0:0.005 --max-content-light 0:1000 --max-frame-light 0:400

  # Static HDR10 data that is incomplete. ffprobe does not report it.
  film plain.hevc cll-only.mkv --max-content-light 0:1000
  film plain.hevc luminance-only.mkv --max-luminance 0:1000

  # A ratio that gives no whole display width.
  film plain.hevc wide.mkv --display-dimensions 0:1280x540

  # The "Tdarr" encode: it loses the metadata.
  ffmpeg -v error -nostdin -i both.mkv -map 0:V:0 -c:v libx265 -preset ultrafast \
    -pix_fmt yuv420p10le -x265-params log-level=error enc.mkv
  ffmpeg -v error -nostdin -i enc.mkv -map 0:v:0 -c copy -frames:v $((frames - 1)) short.mkv

  # Encodes that must not replace the original.
  bad_encode scaled.mkv -vf scale=160:90 -pix_fmt yuv420p10le
  bad_encode cropped.mkv -vf crop=320:160 -pix_fmt yuv420p10le
  bad_encode eight-bit.mkv -pix_fmt yuv420p
  encode_source "$frames" other-light.hevc "$display"'L(40000000,50):max-cll=4000,900' setsar=4/3
  mkvmerge -q -o other-light.mkv --default-duration "0:${rate}p" other-light.hevc
  encode_source "$frames" full-range.hevc range=full
  mkvmerge -q -o full-range.mkv --default-duration "0:${rate}p" full-range.hevc
  encode_source "$frames" other-aspect.hevc '' setsar=8/9
  mkvmerge -q -o other-aspect.mkv --default-duration "0:${rate}p" other-aspect.hevc
}

bad_encode() { # OUT.mkv [ffmpeg options]
  local out=$1
  shift
  ffmpeg -v error -nostdin -i both.mkv -map 0:V:0 "$@" -c:v libx265 -preset ultrafast \
    -x265-params log-level=error "$out"
}

# Checks on a result.

annexb() { ffmpeg -v error -nostdin -i "$1" -map 0:V:0 -c copy -bsf:v hevc_mp4toannexb -f hevc -; }

rpu_of() { annexb "$1" | dovi_tool -m 2 extract-rpu - -o "$2" >/dev/null 2>&1; }

plus_of() { annexb "$1" | hdr10plus_tool extract - -o "$2" >/dev/null 2>&1; }

tracks_of() {
  ffprobe -v error -show_entries stream=codec_type,codec_name:stream_tags=language,title,filename,mimetype \
    -of compact=p=0 "$1" |
    # ffprobe adds "|" for a stream with side data. A title without text is the same as no title.
    sed -E 's/\|$//; s/language=fra/language=fre/; s/\|tag:title=(\||$)/\1/'
  ffprobe -v error -show_chapters -show_entries chapter=start_time,end_time:chapter_tags=title -of compact=p=0 "$1"
  mkvmerge -J "$1" | grep -E '"(content_type|file_name|size)"' | grep -v "$(basename "$1")"
}

# The pixel aspect ratio and the static HDR10 data, as numbers.
picture_of() {
  ffprobe -v error -select_streams V:0 -show_entries stream=width,height,sample_aspect_ratio -of default=nw=1 "$1" |
    sed 's/=N\/A$/=1:1/'
  ffprobe -v error -select_streams V:0 -read_intervals '%+#1' -show_frames -show_entries frame_side_data -of default "$1" |
    awk -F '[=/]' '/^(red|green|blue|white_point)_|_luminance=|^max_(content|average)=/ {
      printf "%s %.4f\n", $1, (NF > 2 ? $2 / $3 : $2) }' | sort
}

packet_times_of() { # not of the video
  ffprobe -v error -select_streams "$2" -show_entries packet=pts_time -of csv=p=0 "$1" | sed 's/,$//'
}

starts_of() { ffprobe -v error -show_entries stream=start_time -of csv=p=0 "$1" | sed 's/,$//'; }

same_hdr() { # ORIGINAL OUT DV PLUS
  if [[ $3 == yes ]]; then
    rpu_of "$1" a.rpu || fail 'no RPU in the original'
    rpu_of "$2" b.rpu || fail 'no RPU in the result'
    cmp a.rpu b.rpu || fail 'the RPU differs'
    ffprobe -v error -select_streams V:0 -show_entries stream_side_data=dv_profile -of csv=p=0 "$2" |
      grep -q '^8' || fail 'the profile is not 8'
  else
    ! rpu_of "$2" b.rpu || fail 'unexpected RPU'
  fi
  if [[ $4 == yes ]]; then
    plus_of "$1" a.json || fail 'no HDR10+ in the original'
    plus_of "$2" b.json || fail 'no HDR10+ in the result'
    cmp a.json b.json || fail 'the HDR10+ data differs'
  else
    ! plus_of "$2" b.json || fail 'unexpected HDR10+'
  fi
}

no_leftovers() { # DIR
  local left
  left=$(find "$1" . -name '.hdr-meta*' -o -name '*.partial')
  [[ -z $left ]] || fail "left over: $left"
}

# The cases. Each one runs in its own folder.

roundtrip() { # FILM DV PLUS
  local original=$work/$1.mkv sum
  sum=$(sha256sum <"$original")
  "$hdr_meta" extract "$original" dir
  [[ $2 == yes ]] && [[ -s dir/rpu.bin ]] || [[ $2 == no && ! -e dir/rpu.bin ]] || fail 'wrong rpu.bin'
  [[ $3 == yes ]] && [[ -s dir/hdr10p.json ]] || [[ $3 == no && ! -e dir/hdr10p.json ]] || fail 'wrong hdr10p.json'
  "$hdr_meta" restore "$original" "$work/enc.mkv" dir out.mkv
  same_hdr "$original" out.mkv "$2" "$3"
  diff <(tracks_of "$original") <(tracks_of out.mkv) || fail 'tracks, chapters or attachments differ'
  diff <(starts_of "$original") <(starts_of out.mkv) || fail 'start times differ'
  diff <(picture_of "$original") <(picture_of out.mkv) || fail 'the picture properties differ'
  [[ $(sha256sum <"$original") == "$sum" ]] || fail 'the original changed'
  no_leftovers dir
}

exact_pcm() {
  roundtrip pcm no no
  diff <(packet_times_of "$work/pcm.mkv" a:0) <(packet_times_of out.mkv a:0) || fail 'the packets differ'
}

codec_delay() {
  roundtrip pcm-delay no no
  delay=$(ffprobe -v error -select_streams a:1 -show_entries stream=initial_padding -of csv=p=0 out.mkv)
  ((delay > 0)) || fail 'the codec delay is lost'
}

kept_tracks() { # FILM LIST EXPECTED: only the subtitles in LIST stay
  local original=$work/$1 list=$2 stream n=0
  "$hdr_meta" extract "$original" dir
  "$hdr_meta" restore "$original" "$work/enc.mkv" dir out.mkv "$list"
  [[ $(ffprobe -v error -show_entries stream=codec_type:stream_disposition=forced:stream_tags=language \
    -of csv=p=0 out.mkv | sed 's/,$//' | paste -sd ' ') == "$3" ]] || fail 'wrong tracks'
  [[ $1 == *.mkv ]] || return 0
  # The times of the subtitles that stay.
  for stream in ${list//,/ }; do
    [[ $stream != none ]] || break
    diff <(packet_times_of "$original" "$stream") <(packet_times_of out.mkv "s:$n") || fail 'other times'
    n=$((n + 1))
  done
}

transport() { # the streams of a TS file are found one time, but mkvmerge gives its sound other times
  "$hdr_meta" extract "$work/transport.m2ts" dir
  ! "$hdr_meta" restore "$work/transport.m2ts" "$work/enc.mkv" dir out.mkv 2 2>error || fail 'restore succeeded'
  grep -q '^hdr-meta: the other tracks start or end at another time' error || { cat error; fail 'refused for another reason'; }
  no_leftovers dir
}

bad_list() { # LIST: a wrong list is not ignored
  "$hdr_meta" extract "$work/languages.mkv" dir
  ! "$hdr_meta" restore "$work/languages.mkv" "$work/enc.mkv" dir out.mkv "$1" 2>error || fail 'restore succeeded'
  grep -q '^hdr-meta: .*list of subtitles' error || { cat error; fail 'not refused for the list'; }
  [[ ! -e out.mkv ]] || fail 'out.mkv exists'
  no_leftovers dir
}

spoiled_tracks() { # REASON MKVMERGE_ARGUMENT NEW_ARGUMENTS: mkvmerge copies other tracks than the script asks
  local reason=$1
  "$hdr_meta" extract "$work/languages.mkv" dir
  mkdir bin
  # shellcheck disable=SC2016
  printf '#!/bin/bash\nif [[ $1 == -o ]]; then\n  for a; do shift; if [[ $a == %s ]]; then set -- "$@" %s; else set -- "$@" "$a"; fi; done\nfi\nexec %q "$@"\n' \
    "$2" "$3" "$(command -v mkvmerge)" >bin/mkvmerge
  chmod +x bin/mkvmerge
  ! PATH=$PWD/bin:$PATH "$hdr_meta" restore "$work/languages.mkv" "$work/enc.mkv" dir out.mkv 1,6 2>error ||
    fail 'restore succeeded'
  grep -q "^hdr-meta: .*$reason" error || { cat error; fail "not refused for: $reason"; }
  [[ ! -e out.mkv ]] || fail 'out.mkv exists'
  no_leftovers dir
}

new_codes() { # FILM TYPE EXPECTED [LIST]: both language fields of each track of one type in the result
  local original=$work/$1.mkv
  "$hdr_meta" extract "$original" dir
  "$hdr_meta" restore "$original" "$work/enc.mkv" dir out.mkv ${4:+"$4"}
  [[ $(mkvmerge -J out.mkv | python3 -c '
import json, sys
print(*(t["properties"]["language"] + "/" + t["properties"].get("language_ietf", "-")
        for t in json.load(sys.stdin)["tracks"] if t["type"] == sys.argv[1]))' "$2") == "$3" ]] ||
    fail 'wrong languages'
}

refuses_early() { # REASON FILM [LIST]: before the long work, so the files of "extract" are not even needed
  ! "$hdr_meta" restore "$work/$2.mkv" "$work/enc.mkv" dir out.mkv ${3:+"$3"} 2>error || fail 'restore succeeded'
  grep -q "^hdr-meta: .*$1" error || { cat error; fail "not refused for: $1"; }
  [[ ! -e out.mkv ]] || fail 'out.mkv exists'
  no_leftovers dir
}

unordered() {
  local times
  times=$(packet_times_of "$work/unordered.mkv" s:0)
  [[ $times != "$(sort -g <<<"$times")" ]] || fail 'the subtitles of the original are in order'
  roundtrip unordered no no
  [[ $(packet_times_of out.mkv s:0) == "$times" ]] || fail 'the times of the subtitles differ'
}

refuses() { # REASON FILM ENCODED SPOIL_COMMAND...
  local reason=$1 original=$work/$2.mkv encoded=$work/$3.mkv
  shift 3
  "$hdr_meta" extract "$original" dir
  "$@"
  echo stale >out.mkv
  ! "$hdr_meta" restore "$original" "$encoded" dir out.mkv 2>error || fail 'restore succeeded'
  grep -q "^hdr-meta: .*$reason" error || { cat error; fail "not refused for: $reason"; }
  [[ ! -e out.mkv ]] || fail 'out.mkv exists'
  no_leftovers dir
}

wrong_rpu() {
  echo "{\"cm_version\":\"V29\",\"length\":$frames,\"level6\":{\"max_display_mastering_luminance\":4000,\"min_display_mastering_luminance\":1,\"max_content_light_level\":4000,\"max_frame_average_light_level\":900}}" >other.json
  dovi_tool generate -j other.json -p 8.1 -o dir/rpu.bin >/dev/null
}

late() { # FILM REASON: data that the tools miss must not pass as "no data"
  ! "$hdr_meta" extract "$work/$1.mkv" dir 2>error || fail 'extract succeeded'
  grep -q "^hdr-meta: .*$2" error || { cat error; fail "not refused for $2"; }
  [[ -z $(ls -A dir) ]] || fail 'dir is not empty'
}

out_is_original() {
  cp "$work/both.mkv" film.mkv
  "$hdr_meta" extract film.mkv dir
  ! "$hdr_meta" restore film.mkv "$work/enc.mkv" dir ./film.mkv || fail 'restore succeeded'
  cmp film.mkv "$work/both.mkv" || fail 'the original changed'
}

lost_data() { # REASON FILM OTHER_FILM: mkvmerge takes the tracks from another film
  local reason=$1 original=$work/$2.mkv
  "$hdr_meta" extract "$original" dir
  mkdir bin
  # The film is the last argument when it writes a file.
  # shellcheck disable=SC2016
  printf '#!/bin/bash\n[[ $1 != -o ]] || set -- "${@:1:$#-1}" %q\nexec %q "$@"\n' \
    "$work/$3.mkv" "$(command -v mkvmerge)" >bin/mkvmerge
  chmod +x bin/mkvmerge
  ! PATH=$PWD/bin:$PATH "$hdr_meta" restore "$original" "$work/enc.mkv" dir out.mkv 2>error || fail 'restore succeeded'
  grep -q "^hdr-meta: .*$reason" error || { cat error; fail "not refused for: $reason"; }
  [[ ! -e out.mkv ]] || fail 'out.mkv exists'
  no_leftovers dir
}

terminated() {
  local pid i
  "$hdr_meta" extract "$work/both.mkv" dir
  # Runs the real mkvmerge, then waits so that the signal arrives while OUT.partial exists.
  mkdir bin
  # shellcheck disable=SC2016
  printf '#!/bin/sh\n%s "$@" || exit\n[ "$1" = -J ] && exit\n: >%s/merged\nsleep 3\n' "$(command -v mkvmerge)" "$PWD" >bin/mkvmerge
  chmod +x bin/mkvmerge
  PATH=$PWD/bin:$PATH setsid "$hdr_meta" restore "$work/both.mkv" "$work/enc.mkv" dir out.mkv &
  pid=$!
  for ((i = 0; i < 300; i++)); do
    [[ -e merged ]] && break
    sleep 0.1
  done
  [[ -e out.mkv.partial ]] || fail 'no partial file to clean up'
  kill -TERM -- "-$pid"
  ! wait "$pid" || fail 'restore succeeded'
  [[ ! -e out.mkv ]] || fail 'out.mkv exists'
  no_leftovers dir
}

real_clip() {
  local original=clip.mkv dv=no plus=no
  # mkvmerge cuts at a keyframe. A cut by ffmpeg can miss frames at the end.
  # It exits with 1 on warnings, for example on a film that is cut off.
  mkvmerge -q -o "$original" --split parts:00:00:00-00:00:05 "$CLIP" || (($? == 1))
  "$hdr_meta" extract "$original" dir
  [[ ! -e dir/rpu.bin ]] || dv=yes
  [[ ! -e dir/hdr10p.json ]] || plus=yes
  echo "Dolby Vision: $dv, HDR10+: $plus"
  ffmpeg -v error -nostdin -i "$original" -map 0:V:0 -c:v libx265 -preset ultrafast \
    -pix_fmt yuv420p10le -x265-params log-level=error enc.mkv
  "$hdr_meta" restore "$original" enc.mkv dir out.mkv
  same_hdr "$original" out.mkv "$dv" "$plus"
  diff <(tracks_of "$original") <(tracks_of out.mkv) || fail 'tracks, chapters or attachments differ'
  no_leftovers dir
}

(fixtures)

names=()
pids=()
run() { # NAME FUNCTION ARGS...
  local name=$1
  shift
  mkdir -p "$work/case-${#names[@]}/dir"
  # A subshell outside "if" or "||" keeps set -e active inside the case.
  (cd "$work/case-${#names[@]}" && "$@") >"$work/case-${#names[@]}.log" 2>&1 &
  pids+=($!)
  names+=("$name")
}

run 'Dolby Vision and HDR10+' roundtrip both yes yes
run 'only Dolby Vision' roundtrip dv yes no
run 'only HDR10+' roundtrip plus no yes
run 'neither' roundtrip plain no no
run 'video starts late' roundtrip offset yes yes
run 'only a video track' roundtrip video-only yes yes
run 'HDR10 data and aspect ratio in the video' roundtrip static no no
run 'HDR10 data and aspect ratio in the headers' roundtrip headers no no
run 'aspect ratio without a whole width' roundtrip wide no no
run 'PCM sound' exact_pcm
run 'PCM sound and a codec delay' codec_delay
run 'sound after the subtitles' roundtrip sound-last no no
run 'sound has a gap' lost_data 'number of packets' plain audio-gap
run 'a subtitle is missing' lost_data 'number of packets' three-subs plain
run 'subtitles out of order' unordered
run 'a subtitle has another time' lost_data 'another time' unordered moved
run 'a subtitle has another text' lost_data 'size of another track' text other-text
run 'language codes with two letters' new_codes two-letters audio 'eng/en fre/fr'
run 'language codes with a region' new_codes regions audio 'eng/en-US fre/fr-CA'
run 'two language fields that differ' refuses_early 'stream 2 has two languages' two-fields
run 'two language fields with the same language' new_codes one-language audio 'eng/en dut/nl-BE'
run 'only the old language field is known' new_codes no-ietf audio 'eng/en fre/fr'
run 'only the IETF language field is known' new_codes no-old audio 'eng/en fre/fr'
run 'Cantonese' new_codes cantonese audio 'eng/en chi/yue'
run 'only the old field of a subtitle is known' new_codes subtitle-no-ietf subtitles 'eng/en dut/nl' 1,6
run 'the fields of a subtitle that stays differ' refuses_early 'stream 1 has two languages' subtitle-differs 1,6
run 'the fields of a dropped subtitle differ' new_codes dropped-differs subtitles 'eng/en dut/nl' 1,6
run 'a dropped subtitle is English' refuses_early 'stream 1 must stay' languages 6
run 'a dropped subtitle is Dutch' refuses_early 'stream 6 must stay' languages 1
run 'a dropped subtitle is English in one field' refuses_early 'stream 2 must stay' dropped-hidden 1,6
run 'a dropped subtitle has no known language' refuses_early 'stream 2 must stay' dropped-unknown 1,6
run 'H.265 in a TS file' transport
run 'a track with a region has another language' lost_data 'tracks, chapters or attachments' regions other-language
run 'a track has another language' lost_data 'tracks, chapters or attachments' two-letters other-language
run 'a language that mkvmerge does not know' refuses 'tracks, chapters or attachments' unknown-language enc true
run 'some subtitles stay' kept_tracks languages.mkv 1,6 'video,0,eng subtitle,0,eng audio,0,eng audio,0,fre subtitle,0,dut'
run 'a forced subtitle stays' kept_tracks languages.mkv 1,4,6 'video,0,eng subtitle,0,eng audio,0,eng subtitle,1,fre audio,0,fre subtitle,0,dut'
run 'no subtitle stays' kept_tracks foreign.mkv none 'video,0,eng audio,0,eng audio,0,fre'
run 'some subtitles stay, with a codec delay' kept_tracks languages-delay.mkv 1,6 'video,0,eng subtitle,0,eng audio,0,eng audio,0,fre subtitle,0,dut audio,0'
run 'no subtitle of an MP4 stays' kept_tracks languages.mp4 none 'video,0 audio,0,eng'
run 'no list of subtitles' roundtrip languages no no
run 'the list is empty' bad_list ''
run 'the list is a name without a value' bad_list '{{{args.variables.user.subtitles}}}'
run 'the list has a sound track' bad_list 1,3
run 'the list has a track that does not exist' bad_list 1,60
run 'the list has a track two times' bad_list 1,1
run 'a subtitle that must stay is missing' spoiled_tracks 'tracks, chapters or attachments' 1,6 6
run 'a subtitle that must go is there' spoiled_tracks 'tracks, chapters or attachments' 1,6 1,2,6
run 'a sound track is missing' spoiled_tracks 'tracks, chapters or attachments' --no-video '--no-video --no-audio'
run 'a track has another title' lost_data 'tracks, chapters or attachments' plain other-title
run 'a track has a title without text' roundtrip empty-title no no
run 'a title without text is not another title' lost_data 'tracks, chapters or attachments' empty-title other-title
run 'encode has the full brightness range' refuses 'color_range' plain full-range true
run 'encode is scaled' refuses 'width' both scaled true
run 'encode is cropped' refuses 'height' both cropped true
run 'encode is 8-bit' refuses '10-bit' both eight-bit true
run 'encode has other HDR10 data' refuses 'HDR10 data' static other-light true
run 'only MaxCLL in the headers' refuses 'HDR10 data' cll-only enc true
run 'only max luminance in the headers' refuses 'HDR10 data' luminance-only enc true
run 'encode has another aspect ratio' refuses 'aspect ratio' static other-aspect true
run 'encode is one frame short' refuses 'frames' both short true
run 'hdr10p.json is missing' refuses 'hdr10p.json is missing' both enc rm dir/hdr10p.json
run 'rpu.bin is missing' refuses 'rpu.bin is missing' both enc rm dir/rpu.bin
run 'rpu.bin is empty' refuses 'rpu.bin is missing' both enc truncate -s 0 dir/rpu.bin
run 'rpu.bin is from another film' refuses 'rpu.bin differs' both enc wrong_rpu
run 'variable frame rate' refuses 'timestamps' vfr enc true
run 'Dolby Vision starts late' late late-dv 'Dolby Vision'
run 'HDR10+ starts late' late late-plus 'HDR10+'
run 'OUT is ORIGINAL' out_is_original
run 'SIGTERM' terminated
if [[ -n ${CLIP:-} ]]; then
  CLIP=$(realpath "$CLIP")
  run 'real clip' real_clip
else
  echo 'skip  real clip (set CLIP to a film to run it)'
fi

failed=0
for i in "${!pids[@]}"; do
  if wait "${pids[$i]}"; then
    echo "ok    ${names[$i]}"
    # What the real film had. Without this line "ok" could mean "nothing to keep".
    grep '^Dolby Vision: ' "$work/case-$i.log" | sed 's/^/      /' || true
  else
    echo "FAIL  ${names[$i]}"
    tail -n 25 "$work/case-$i.log" | sed 's/^/      /'
    failed=1
  fi
done
exit "$failed"
