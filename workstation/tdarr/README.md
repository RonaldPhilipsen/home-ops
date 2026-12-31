# Tdarr node on the desktop

The Tdarr server runs in the cluster. This folder installs the node `odin`,
which converts the films, on the desktop. The node uses the RX 7900 and reads
and replaces the films over the NAS mount `/mnt/Media`.

| Installed | Purpose |
| --- | --- |
| `mesa-va-drivers-freeworld` (RPM Fusion) | GPU driver with an H.265 encoder |
| User and group `tdarr`, ID 2000 | Owner of the films on the NAS |
| `/opt/tdarr-node/<version>`, link `current` | Tdarr, `dovi_tool`, `hdr10plus_tool`, `hdr-meta` |
| `/etc/NetworkManager/conf.d/50-wait-for-ethernet.conf` | Waits for the network cable at boot, so that the NAS mounts work |
| `/etc/tdarr-node.env` | API key, only root can read it |
| `/etc/systemd/system/tdarr-node.service` | The service |
| `/usr/local/bin/tdarr-gpu` | Pause, resume, stop, status |
| `/var/lib/tdarr-node` | Settings, logs and work files. The service creates it |

## Install

1. Make sure that the Tdarr server runs and that 1Password is unlocked.
2. If a system update waits for a restart of the desktop, install that update
   first. The driver install cancels it.
3. Run `./install.sh` as your own user. It checks everything first and asks
   before each change.
4. Restart the desktop. The network setting starts to work then.
5. Run `tdarr-gpu status`. It must show `Service: active` and `Paused: false`.

If you answer no, the script stops. Run it again to continue.

## Update

The server and the node must have the same version. After Renovate opens the pull
request for a new version:

1. In that branch, go to `workstation/tdarr` and get the new checksum. If the
   download fails, the command shows only an error:

   ```sh
   bash -c 'set -o pipefail; source ./versions.env; sum=$(curl -fsSL "$TDARR_URL" | sha256sum) && echo "${sum%% *}"'
   ```

2. Write it to `TDARR_SHA256` in `kubernetes/apps/media/tdarr-node/app/versions.env`.
   Push the change and merge. `versions.env` and `hdr-meta` in this folder are only
   links to that folder, because the node in the cluster uses the same files.
3. Pull `main` and run `./install.sh`.

Between the merge and step 3, the node does not work. It logs that the versions
do not match and tries again.

The script keeps the old version folder. To go back, revert the pull request and
run `./install.sh` again. Delete folders that you do not need any more by hand.

## Pause and stop

- `tdarr-gpu pause`: the current film continues, no new film starts. The pause
  stays after a restart, until `tdarr-gpu resume`.
- `tdarr-gpu stop`: the GPU is free at once. The current film starts again later.
  The service starts again at the next start of the desktop, or with
  `sudo systemctl start tdarr-node`.

## The node in the cluster

The second node has the name `alpha`. It is the app
`kubernetes/apps/media/tdarr-node`, and it runs one conversion at a time.

- `tdarr-cli node pause alpha`: the current film continues, no new film starts.
  After one hour, the alert `TdarrNodeNotWorking` starts.
- `tdarr-cli node resume alpha`: the node starts to work again.

A restart of the pod also ends a pause. The current film starts again from the
beginning. A result that waits for approval on this node is lost. The original
always stays.

The pod can use 200 GiB for work files, so a new video can be 60 GB at most on
this node. The desktop has no such limit. Its work files are on the same disk as
your home folder.

## The flow

`flow-h265.json` is the Tdarr flow that converts the films. It skips a file if
there is any doubt, for example if the video is interlaced or has a variable
frame rate. It replaces the original only after all checks pass. The new file
is always an MKV file with the same name, 10-bit H.265 video and the tag
`TDARR=h265`. A file with this tag is never converted again.

A converted film keeps only its English and Dutch subtitles, and subtitles without
a known language. Subtitles in other languages are dropped, also forced ones. The
job report lists them as `Dropped subtitle`. Films that are not converted, and
subtitle files next to a film, do not change.

The step "One plain film?" selects the graphics card:

| Node | Graphics card |
| --- | --- |
| A node with `/dev/dri/by-path/pci-0000:03:00.0-render` | That card. On `odin`, it is the RX 7900 |
| The node `alpha` without that path | `/dev/dri/renderD128` |
| Any other node | None. The job fails and the original stays |

Only the film track is encoded again. For an MKV original, all other tracks that
stay are copies with the same packets at the same times. The code of some languages
changes to the other code for the same language, for example `fra` to `fre`.

MKV files have two fields for the language of a track. If only one field has a known
language, the new file gets that language. If the fields have two different languages,
for example `eng` and `fr`, the flow skips the film. Correct the wrong field with
`mkvpropedit`, and then the flow can convert it. The flow also skips H.265 films in
TS files, because the sound would get other times.

One of the checks compares the picture of 20 short parts with the original. It
finds systematic faults, for example wrong frames, wrong brightness or gray
blocks. It does not see a fault between these parts. The job report shows the
largest difference, for example `largest difference 8.8`. The limit is 30.
In our tests, good results with a `qp` from 20 to 28 stayed below 16. Those tests
used one real clip and generated clips, so compare this with the values of your
first films. With a `qp` above 36, good results can fail.

The commands in this section need `TDARR_SERVER` and `TDARR_API_KEY` in the
environment. `tdarr-cli` is in `/opt/tdarr-node/current/bin`.

Load the flow the first time, or load a new version:

```sh
tdarr-cli flow create h265 --file flow-h265.json
tdarr-cli flow replace h265 flow-h265.json
```

`tdarr-cli flow validate h265` reports six problems about the steps "Tell
Jellyfin", "Radarr or Sonarr?" and "Notify Radarr or Sonarr". They are wrong: the
command does not know that the step "Replace the original" already used the result.

If you change the flow on the server page, write it back to this folder:

```sh
tdarr-cli flow get h265 --full > flow-h265.json
```

Each library that uses the flow needs these library variables. If one of the
first four is missing or wrong, every file fails.

| Variable | Value |
| --- | --- |
| `stage` | `1`: only files that are not H.265. `2`: also 4K H.265 films of 35 Mbit/s or more. `3`: also those with Dolby Vision |
| `qp` | Quality, 1 to 51. A lower number gives a better picture and a larger file |
| `review` | `on`: each result waits for your approval. `off`: it replaces the original at once |
| `arr` | `radarr`, `sonarr` or `none`: the program that must read the new file |
| `arr_url` | Address of that program. Each node must be able to reach it |
| `arr_api_key` | API key of that program. Set it as a secret variable |

The flow also uses two global variables. They tell Jellyfin to read each new file
again. Without this, Jellyfin uses the old codec until its next library scan, and
players that need a converted stream cannot play the film.

| Variable | Value |
| --- | --- |
| `jellyfin_url` | `https://jellyfin.rphilipsen.nl` |
| `jellyfin_api_key` | API key of Jellyfin. Make it in the Jellyfin dashboard, under API Keys. Set it as a secret variable |

Set them on the variables page of Tdarr, so that the key does not go into your
shell history. If one is missing, the films are still converted, but Jellyfin is
not told.

After you change `stage` or `qp`, Tdarr does not look at the old files again by
itself. Run `tdarr-cli library requeue <library>`.

These server settings must stay off: "Auto accept successful transcodes", because
it skips the approval, and the worker stall detector, because some steps show
no progress for a long time.

### Approve a result

With `review` set to `on`, finished files wait in the staging section of the
Tdarr page. The node goes on with the next film, and each waiting film uses
space on the desktop. Approve or reject with the buttons on the page, or with
`tdarr-cli staged approve <file>` and `tdarr-cli staged reject <file>`.

Only `tdarr` and root can read the waiting files. To look at one before you
approve it, copy it to your own folder on the desktop:

1. Run `tdarr-cli staged list`. The new file is the `_id` below
   `lastCompletedCacheFile`.
2. Copy it, and use that path between the quotes:

   ```sh
   sudo install -D -o "$USER" -m 600 "<path of the new file>" ~/Videos/tdarr-check.mkv
   ```

3. Play `~/Videos/tdarr-check.mkv` and compare it with the original.
4. Delete the copy: `rm ~/Videos/tdarr-check.mkv`.

Do not change the waiting file itself. The flow replaces the original only with
the exact file that it checked.

### When a file fails

The original stays, except if the job report says `The film IS replaced` or
`was NOT deleted`. Tdarr does not try the file again until the file changes.
The job report shows the reason. To try again, run
`tdarr-cli file requeue <file>`.

- "does not have the graphics card": the node cannot find its card, and many films can
  fail at once. After you correct this, try each failed film again. The name of the
  second node must be exactly `alpha`. On the desktop, run `ls -l /dev/dri/by-path`. If the
  RX 7900 has another address there, do these steps:
  1. Change the address in three files: `flow-h265.json` (the step "One plain film?"),
     `tdarr-node.service` and `install.sh`.
  2. Run `./install.sh` again.
  3. Replace the flow on the server. If there is no terminal, add `--yes`:

     ```sh
     tdarr-cli flow replace h265 flow-h265.json
     ```

- "The new video is too large for the space of this node": this happens only on
  `alpha`. Convert the film on the desktop: pause `alpha`, and then try the film
  again.
- "The result is not smaller": the file is now on the skip list of the library.
  Remove it from that list before you try again, for example with a higher `qp`.
- "The picture differs from the original": play the original at the time that the
  report shows. It is probably damaged.
- "The film IS replaced": the new file is complete. Only a later step failed.
- "was NOT deleted": the new file and the original are both there. Do the steps
  for two files below.
- "The result is not the file that was checked": the result changed on the
  desktop while it waited. Try again. If it happens again, check the disk.
- An error in the step "Notify Radarr or Sonarr": the film is already
  converted. Refresh it in Radarr or Sonarr by hand.

A problem in the step "Tell Jellyfin" does not fail the job. The job report then
says `Jellyfin is NOT told` and the reason. Run "Scan Media Library" in the
Jellyfin dashboard.

If the desktop stops during a job, the server waits five minutes. Then it puts
the film in the queue again.

Work files of stopped or cancelled jobs and of rejected results stay in
`/var/lib/tdarr-node/work`, and they can be larger than the film. Delete them
when no film waits for approval:

```sh
sudo systemctl stop tdarr-node
sudo find /var/lib/tdarr-node/work -mindepth 1 -delete
sudo systemctl start tdarr-node
```

If the desktop crashes each time on the same film, the server starts that film
again and again. To stop this, put the film on the skip list. The server must
run, but the desktop can be off. The library ID is in `tdarr-cli library list`:

```sh
tdarr-cli db F2FOutputJSONDB insert --id "<file>" --data '{"DB": "<library ID>"}'
```

To convert it later, remove it from the list:

```sh
tdarr-cli db F2FOutputJSONDB remove-one --id "<file>"
```

The new file replaces the original in one step, so a crash never leaves you
without the film. But a crash can leave extra files. Look for them:

```sh
find /mnt/Media/Movies /mnt/Media/TV -name '*.mkv.tmp'
find /mnt/Media/Movies /mnt/Media/TV -type f -regextype posix-extended \
  -iregex '.*\.(mp4|m4v|mov|avi|ts|webm|wmv|mpg|mpeg|flv|m2ts)' \
  -exec sh -c 'for f; do [ ! -e "${f%.*}.mkv" ] || echo "$f"; done' sh {} +
```

`<name>.mkv.tmp` is a copy that was not finished. The next try of this film
replaces it. If no job runs, you can delete it.

The second command shows originals that have an MKV file with the same name next
to them, for example `<name>.ts` and `<name>.mkv`. Tdarr skips such originals. The
MKV file can be the result of a crash, but it can also be another film or
another version. Do these steps:

1. Compare the two files:

   ```sh
   ls -l --time-style=full-iso "<name>.ts" "<name>.mkv"
   ffprobe -v error -show_entries format=duration:stream_tags=TDARR "<name>.ts"
   ffprobe -v error -show_entries format=duration:stream_tags=TDARR "<name>.mkv"
   ```

2. Make sure that all of this is true:
   - The MKV file has the tag `TDARR=h265`.
   - Both have the same duration, to the second.
   - The original is older than the MKV file.
   - The MKV file shows the same film, and plays at the start, in the middle and
     at the end.
3. If all is true, delete the original. If you have any doubt, do not delete it:
   move the original to a folder outside the library.
4. Refresh the film in Radarr or Sonarr.

## The NAS

The service only starts when `/mnt/Media/Movies` and `/mnt/Media/TV` are on the
NAS. If they are not, it tries to mount them and to start again every 30 seconds.

If you unmount or mount `/mnt/Media` by hand while the service runs, the service
keeps the old mount. Run `sudo systemctl restart tdarr-node` after that.

## The node does not connect

1. Run `tdarr-gpu status`.
2. Look at the log: `journalctl -u tdarr-node -n 50`.

| Log | Action |
| --- | --- |
| `is not on the NAS` | Run `systemctl status mnt-Media.mount`. Check the network cable and the NAS |
| `Connection refused` or a timeout | Check that the server runs in the cluster |
| `401 Unauthorized` | The key is wrong. Run `./install.sh` again |
| `does not match Server version` | Do the steps in Update |

## Uninstall

```sh
sudo systemctl disable --now tdarr-node
sudo rm /etc/systemd/system/tdarr-node.service /etc/tdarr-node.env /usr/local/bin/tdarr-gpu
sudo rm -r /opt/tdarr-node /var/lib/tdarr-node
sudo systemctl daemon-reload
sudo userdel tdarr
```

Keep the network setting and the driver: the NAS mounts and other programs use
them.
