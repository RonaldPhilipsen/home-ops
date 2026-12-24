#!/usr/bin/env bash
# Installs or updates the Tdarr node on this desktop. Run it as your own user:
#
#   ./install.sh
#
# It checks everything first. Then it asks before each change. It is safe to run
# it again: it skips the parts that are already right.
set -euo pipefail

here=$(dirname -- "$(readlink -f -- "${BASH_SOURCE[0]}")")
# shellcheck source=versions.env
source "$here/versions.env"

# A test can source this file and change these two. Nothing else sets them.
root=''
owner=0:0

driver=mesa-va-drivers-freeworld
gpu=/dev/dri/by-path/pci-0000:03:00.0-render
key_ref=op://Kubernetes/tdarr/TDARR_API_KEY
service=tdarr-node.service
work=''
key=''

set_paths() {
  releases=$root/opt/tdarr-node
  release=$releases/$TDARR_VERSION
  current=$releases/current
  network_file=$root/etc/NetworkManager/conf.d/50-wait-for-ethernet.conf
  key_file=$root/etc/tdarr-node.env
  control=$root/usr/local/bin/tdarr-gpu
  unit=$root/etc/systemd/system/$service
}

say() { echo "==> $*"; }

die() {
  echo "install.sh: $*" >&2
  exit 1
}

cleanup() { [[ -z $work ]] || rm -rf -- "$work"; }

confirm() { # QUESTION
  local answer=''
  read -r -p "$1 [y/N] " answer || true
  [[ $answer == [yY] || $answer == [yY][eE][sS] ]] ||
    die "stopped, this step is not done. Run install.sh again to continue."
}

# --- Checks. Nothing on the system changes here. ---

check_host() {
  local tool
  ((EUID != 0)) || die "run this as your own user, not as root. It calls sudo itself."
  for tool in op curl unzip tar sudo rpm dnf restorecon setpriv findmnt ffmpeg ffprobe mkvmerge mkvpropedit; do
    command -v "$tool" >/dev/null || die "$tool is not installed"
  done
  rpm -q libavcodec-freeworld >/dev/null || die "libavcodec-freeworld is not installed"
  [[ -e $root$gpu ]] || die "$gpu does not exist. Is the RX 7900 in another slot?"
  [[ $TDARR_VERSION =~ ^[0-9]+(\.[0-9]+)+$ ]] || die "the Tdarr version in versions.env is not valid"
}

check_id() { # DATABASE ENTRY: passwd or group, and the start of the right entry
  local by_id by_name
  by_id=$(getent "$1" 2000 || true)
  by_name=$(getent "$1" tdarr || true)
  [[ -z $by_id || $by_id == tdarr:* ]] || die "ID 2000 in $1 belongs to ${by_id%%:*}, not to tdarr"
  [[ -z $by_name || $by_name =~ $2 ]] || die "tdarr in $1 exists with another ID than 2000"
}

check_driver() {
  rpm -q "$driver" >/dev/null || [[ -n $(dnf -q repoquery "$driver") ]] ||
    die "dnf does not find $driver. Is RPM Fusion enabled, and is there a network?"
}

read_key() {
  key=$(op read "$key_ref") || die "op cannot read $key_ref. Unlock 1Password and try again."
  [[ $key =~ ^tapi_[0-9a-f]{32}$ ]] || die "the key in $key_ref does not look like a Tdarr key"
}

release_is_right() { cmp -s "$here/versions.env" "$release/versions.env"; }

download() { # URL SHA256 FILE
  say "Download $1"
  curl -fL --proto '=https' --retry 3 --progress-bar -o "$3" "$1" || die "the download failed"
  echo "$2  $3" | sha256sum --check --status ||
    die "wrong checksum for $1. After a version update, change the checksum in versions.env."
}

# Builds the complete program folder in a temporary place
prepare_release() {
  if release_is_right; then return; fi
  work=$(mktemp -d "$root/var/tmp/tdarr-install.XXXXXX")
  download "$TDARR_URL" "$TDARR_SHA256" "$work/node.zip"
  download "$DOVI_TOOL_URL" "$DOVI_TOOL_SHA256" "$work/dovi.tar.gz"
  download "$HDR10PLUS_TOOL_URL" "$HDR10PLUS_TOOL_SHA256" "$work/hdr10plus.tar.gz"

  local new=$work/release
  mkdir -p "$new/bin"
  unzip -q "$work/node.zip" -d "$new"
  tar -xzf "$work/dovi.tar.gz" -C "$new/bin" --no-same-owner ./dovi_tool
  tar -xzf "$work/hdr10plus.tar.gz" -C "$new/bin" --no-same-owner ./hdr10plus_tool
  ln -s ../tools/tdarr-cli "$new/bin/tdarr-cli"
  cp "$here/hdr-meta" "$here/versions.env" "$new/"
  mv "$new/hdr-meta" "$new/bin/"
  chmod -R u=rwX,go=rX "$new"

  local program
  for program in Tdarr_Node bin/tdarr-cli bin/dovi_tool bin/hdr10plus_tool bin/hdr-meta; do
    [[ -x $new/$program ]] || die "$program is missing in the downloads"
  done
}

# --- Changes. Each one asks first. ---

# Replaces a file in one step, so that a stop in the middle leaves the old file
install_file() { # SOURCE TARGET MODE
  if cmp -s "$1" "$2" && [[ $(stat -c '%u:%g %a' "$2") == "$owner $3" ]]; then
    say "$2 is already right"
    return
  fi
  if [[ -e $2 ]]; then diff -u "$2" "$1" || true; else say "New file $2"; fi
  confirm "Install $2?"
  sudo install -D -o "${owner%:*}" -g "${owner#*:}" -m "$3" "$1" "$2.new"
  sudo mv -fT "$2.new" "$2"
  sudo restorecon "$2"
}

install_driver() {
  if rpm -q "$driver" >/dev/null; then
    say "$driver is already installed"
    return
  fi
  say "Install $driver: the driver of Fedora has no H.265 encoder. dnf asks."
  sudo dnf install "$driver" || die "$driver is not installed"
  rpm -q "$driver" >/dev/null || die "$driver is not installed"
}

create_user() {
  if [[ -z $(getent group tdarr) ]]; then
    confirm "Create the system group tdarr with ID 2000?"
    sudo groupadd --system --gid 2000 tdarr
  fi
  if [[ -z $(getent passwd tdarr) ]]; then
    confirm "Create the system user tdarr with ID 2000, without a login shell or home folder?"
    sudo useradd --system --uid 2000 --gid tdarr --no-create-home \
      --home-dir /var/lib/tdarr-node --shell /usr/sbin/nologin --comment "Tdarr node" tdarr
  fi
  say "The user and the group tdarr are right"
}

install_release() {
  if release_is_right; then
    say "$release is already right"
    return
  fi
  if [[ -e $release ]]; then
    say "This replaces the folder $release. If the node uses it now, the current film can fail. It starts again later."
  fi
  confirm "Install Tdarr $TDARR_VERSION, dovi_tool $DOVI_TOOL_VERSION and hdr10plus_tool $HDR10PLUS_TOOL_VERSION to $release?"
  sudo mkdir -p "$releases"
  sudo rm -rf -- "$release.partial"
  sudo cp -R "$work/release" "$release.partial"
  if [[ -e $release ]]; then
    # The same Tdarr version with other tools
    sudo mv --exchange -T "$release.partial" "$release"
    sudo rm -rf -- "$release.partial"
  else
    sudo mv -T "$release.partial" "$release"
  fi
  sudo restorecon -R "$release"
}

switch_release() {
  local old
  old=$(readlink "$current" || true)
  if [[ $old == "$TDARR_VERSION" ]]; then
    say "$current is already $TDARR_VERSION"
    return
  fi
  confirm "Switch $current from ${old:-nothing} to $TDARR_VERSION?"
  sudo ln -sfT "$TDARR_VERSION" "$current.new"
  sudo mv -fT "$current.new" "$current"
}

key_is_right() {
  [[ -e $key_file && $(stat -c '%u:%g %a' "$key_file") == "$owner 600" ]] &&
    [[ $(sudo cat "$key_file") == "apiKey=$key" ]]
}

# The key goes through a pipe: every user can see the arguments of a process
write_key() {
  if key_is_right; then
    say "$key_file is already right"
    return
  fi
  confirm "Write the API key from 1Password to $key_file (only root can read it)?"
  # shellcheck disable=SC2016  # the inner shell expands $1
  printf 'apiKey=%s\n' "$key" |
    sudo sh -c 'umask 077 && rm -f "$1.new" && cat >"$1.new" && mv -fT "$1.new" "$1"' sh "$key_file"
  sudo restorecon "$key_file"
}

# False if one of the installed parts is newer than the running service, or if
# systemd still has an older unit in memory
service_is_right() {
  local started file
  systemctl is-enabled --quiet "$service" && systemctl is-active --quiet "$service" || return 1
  [[ $(systemctl show -P NeedDaemonReload "$service") == no ]] || return 1
  started=$(systemctl show --timestamp=unix -P ActiveEnterTimestamp "$service")
  for file in "$unit" "$key_file" "$current" "$release/versions.env"; do
    (($(stat -c %Z "$file") <= ${started#@})) || return 1
  done
}

start_service() {
  if service_is_right; then
    say "$service already runs with this version"
    return
  fi
  confirm "Start $service, also at each start of the desktop? If it runs now, it restarts and the current film starts again later."
  sudo systemctl daemon-reload
  sudo systemctl enable "$service"
  sudo systemctl restart "$service" ||
    die "the service did not start. It tries again every 30 seconds. Look at: journalctl -u tdarr-node -n 30"
  say "The service runs. Check the connection with: tdarr-gpu status"
}

main() {
  trap cleanup EXIT
  set_paths

  say "Check this desktop, 1Password and the downloads. Nothing changes yet."
  check_host
  check_id passwd '^tdarr:[^:]*:2000:2000:'
  check_id group '^tdarr:[^:]*:2000:'
  check_driver
  read_key
  prepare_release
  sudo -v || die "sudo does not work"

  install_driver
  create_user
  install_release
  install_file "$here/hdr-meta" "$release/bin/hdr-meta" 755
  install_file "$here/50-wait-for-ethernet.conf" "$network_file" 644
  write_key
  install_file "$here/tdarr-gpu" "$control" 755
  install_file "$here/$service" "$unit" 644
  switch_release
  start_service
  say "Done. The network setting starts to work at the next start of the desktop."
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
  main
fi
