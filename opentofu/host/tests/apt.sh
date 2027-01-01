#!/usr/bin/env bash
# Test the module apt without a NAS and without root, in a container. A tmpfs
# stands in for the RAID. Needs: podman, and the internet for the Debian packages.
set -euo pipefail

files=$(readlink -f "$(dirname "$(readlink -f "${0}")")/../files/apt")
name=nas-apt-test-$$
trap 'podman rm -f "${name}" "${name}-nomount" &>/dev/null || true' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}
ok() { echo "ok: $*"; }
in_nas() { podman exec "${name}" bash -euo pipefail -c "$1"; }

# The container has no systemd. This stand-in reports the state in /unit-state.
# The rm removes the configuration of the image that turns the cache files off.
setup='printf "#!/bin/sh\ncat /unit-state 2>/dev/null || echo inactive\n" >/usr/local/bin/systemctl
chmod 755 /usr/local/bin/systemctl
rm -f /etc/apt/apt.conf.d/docker-*'
start() {
    podman run -d --name "$1" --security-opt label=disable -v "${files}:/files:ro" "${@:2}" \
        docker.io/library/debian:trixie sleep infinity >/dev/null
    podman exec "$1" bash -euc "${setup}"
}

start "${name}-nomount"
podman exec "${name}-nomount" bash /files/install.sh 2>/dev/null && fail "ran without the RAID"
podman exec "${name}-nomount" test ! -e /etc/apt/apt.conf.d/54storage-cache || fail "changed apt without the RAID"
ok "nothing changes without the RAID"

start "${name}" --tmpfs /mnt/storage:mode=0755,nosuid,nodev
in_nas 'apt-get update -qq && apt-get install -yqq --download-only hello >/dev/null && apt-cache policy hello >/dev/null'
in_nas 'test -s /var/cache/apt/pkgcache.bin && ls /var/cache/apt/archives/hello_*.deb >/dev/null'

in_nas 'echo activating >/unit-state'
in_nas 'bash /files/install.sh' 2>/dev/null && fail "ran during an update"
in_nas 'test ! -e /etc/apt/apt.conf.d/54storage-cache; rm /unit-state'
ok "nothing changes during an update"

in_nas 'mv /etc/apt/sources.list.d /saved; mkdir /etc/apt/sources.list.d
    echo "deb http://127.0.0.1:1/debian trixie main" >/etc/apt/sources.list.d/broken.list'
in_nas 'bash /files/install.sh' &>/dev/null && fail "accepted a failed update"
in_nas 'test ! -e /etc/apt/apt.conf.d/54storage-cache; ls /var/cache/apt/archives/hello_*.deb >/dev/null
    rm -r /etc/apt/sources.list.d; mv /saved /etc/apt/sources.list.d'
ok "a failed update restores the configuration"

for run in first second; do
    in_nas 'bash /files/install.sh' >/dev/null || fail "the ${run} run failed"
done
in_nas 'ls /mnt/storage/apt/cache/archives/hello_*.deb >/dev/null'
ok "the script runs twice and keeps the packages"

in_nas 'touch /marker; sleep 1; apt-get update -qq; apt-get install -yqq hello &>/dev/null
    apt-get install -yqq --download-only jq >/dev/null; apt-cache policy jq >/dev/null; hello >/dev/null
    test -s /mnt/storage/apt/cache/pkgcache.bin'
left=$(in_nas 'find /var/cache/apt /var/lib/apt/lists -type f ! -name lock')
[[ -z ${left} ]] || fail "apt still writes to the eMMC: ${left}"
ok "apt installs a package and writes its cache only to the RAID"

in_nas 'rm /etc/apt/apt.conf.d/54storage-cache; apt-get update -qq; apt-cache policy jq | grep Candidate >/dev/null'
ok "apt works again without the configuration"
