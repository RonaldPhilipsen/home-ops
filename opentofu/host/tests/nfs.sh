#!/usr/bin/env bash
# Test the modules mounts and nfs without a NAS and without root. A container with
# systemd gets a /etc/fstab like the one of the NAS, so nothing changes on this
# machine. Needs: podman, and the internet for the Debian packages.
set -euo pipefail

files=$(readlink -f "$(dirname "$(readlink -f "${0}")")/../files")
name=nas-nfs-test-$$

fail() {
    echo "FAIL: $*" >&2
    exit 1
}
ok() { echo "ok: $*"; }

# --- The clients in the exports and in the firewall ----------------------------

exported=$(grep '^/' "${files}/nfs/exports" | grep -oE '[0-9]+(\.[0-9]+){3}(/[0-9]+)?' | sort -u)
# The firewall allows a whole /24, so it does not name one address in it
for net in $(grep '\.0/24$' <<<"${exported}"); do
    exported=$(grep -vE "^${net%.0/24}\.[0-9]+$" <<<"${exported}")
done
nft=${files}/firewall/nas-firewall.nft
# The set names its elements through "define", and has the nodes as one range
allowed=$(
    sed -n '/set nfs_clients {/,/}$/s/.*elements = { \(.*\) }/\1/p' "${nft}" | tr -d '$,' | tr ' ' '\n' \
        | while read -r define; do sed -n "s/^define ${define} = //p" "${nft}"; done \
        | while IFS=- read -r first last; do
            [[ -n ${last} ]] || { echo "${first}"; continue; }
            for i in $(seq "${first##*.}" "${last##*.}"); do echo "${first%.*}.${i}"; done
        done | sort -u
)
[[ -n ${exported} && ${exported} == "${allowed}" ]] \
    || fail "the clients differ. Exports: ${exported//$'\n'/ }. Firewall: ${allowed//$'\n'/ }."
pattern=$(sed -n "s/^nfs_clients='\(.*\)'$/\1/p" "${files}/firewall/install.sh")
while read -r client; do
    [[ ${client%/*} =~ ${pattern} ]] || fail "the check in firewall/install.sh does not know ${client}"
done <<<"${exported}"
ok "the exports and the firewall have the same clients"

# --- The container -------------------------------------------------------------

podman build --quiet --tag localhost/nas-nfs-test - >/dev/null <<'EOF'
FROM docker.io/library/debian:trixie
RUN apt-get update -q && DEBIAN_FRONTEND=noninteractive apt-get install -yq --no-install-recommends \
    systemd systemd-sysv nfs-kernel-server mount
# The NFS server does not run in a container
RUN systemctl mask nfs-server.service rpcbind.service rpcbind.socket nfs-blkmap.service \
    && useradd --system --uid 989 ha-backup \
    && printf '#!/bin/sh\necho "100005 3 tcp 20048 mountd"\n' >/usr/local/bin/rpcinfo \
    && chmod 0755 /usr/local/bin/rpcinfo
RUN mkdir -p /exports/Media /exports/Photos /exports/Volsync /exports/config /exports/data \
        /exports/home-assistant /mnt/storage /disk
# The same spaces, tabs and spelling as on the NAS. A bind mount stands in for the
# btrfs disk, and a tmpfs for the image of Home Assistant.
RUN printf '%s\n' \
    '/disk	/mnt/storage		none	defaults,bind	0	0' \
    '/mnt/storage/config				/exports/config		none	defaults,bind	0	0' \
    '/mnt/storage/Media				/exports/Media		none	default,bind	0	0	' \
    '/mnt/storage/Photos				/exports/Photos		none	default,bind	0	0	' \
    '/mnt/storage/data				/exports/data		none	defaults,bind	0	0' \
    '/mnt/storage/Volsync				/exports/Volsync	none	defaults,bind	0	0' \
    'tmpfs /exports/home-assistant tmpfs nofail,nosuid,nodev,noexec,noatime 0 0' >/fstab.nas
CMD ["/sbin/init"]
EOF

trap 'podman rm --force --time 0 "${name}" >/dev/null 2>&1; podman volume rm "${name}" >/dev/null 2>&1' EXIT
# The root file system of a rootless container has nodev, but a volume does not
podman run --detach --name "${name}" --systemd=always --cap-add SYS_ADMIN \
    --security-opt label=disable --security-opt seccomp=unconfined --security-opt unmask=ALL \
    --volume "${name}:/disk:suid,dev" --volume "${files}:/files:ro" localhost/nas-nfs-test >/dev/null

run() { podman exec "${name}" "$@"; }
booted() {
    local _
    for _ in $(seq 60); do
        [[ $(run systemctl is-system-running 2>/dev/null || true) =~ ^(running|degraded)$ ]] && return 0
        sleep 0.5
    done
    fail "the container did not start"
}
restart() {
    podman restart --time 5 "${name}" >/dev/null
    booted
}
options() { run findmnt -nro VFS-OPTIONS --mountpoint "${1}"; }
shares="/mnt/storage /exports/Media /exports/Photos /exports/Volsync /exports/config /exports/data"
# all_have <options>: each mount has exactly these options
all_have() {
    local share
    for share in ${shares}; do
        [[ $(options "${share}") == "${1}" ]] || fail "${share} has $(options "${share}"), not ${1}"
    done
}

booted
run mkdir /disk/Media /disk/Photos /disk/Volsync /disk/config /disk/data
run cp /fstab.nas /etc/fstab
restart
all_have rw,relatime

# --- A failure restores everything ----------------------------------------------

# This mount fails for the fourth mount
run sh -c 'printf "%s\n" "#!/bin/sh" "case \"\$*\" in *nosuid*/exports/Volsync) exit 1 ;; esac" "exec /usr/bin/mount \"\$@\"" >/usr/local/bin/mount && chmod 0755 /usr/local/bin/mount'
if run /files/mounts/install.sh >/dev/null 2>&1; then fail "the script did not see the failure"; fi
run rm /usr/local/bin/mount
all_have rw,relatime
run cmp /fstab.nas /etc/fstab || fail "the previous fstab is not back"
[[ -z $(run sh -c 'ls /etc/fstab.*' 2>/dev/null) ]] || fail "a temporary file is left"
[[ -z $(run sh -c 'ls -d /etc/systemd/system/exports-*' 2>/dev/null) ]] || fail "a condition is left"
ok "a failure restores the options and the file"

run sh -c "sed '/Photos/d' /fstab.nas >/etc/fstab"
if run /files/mounts/install.sh >/dev/null 2>&1; then fail "the script accepted a missing line"; fi
all_have rw,relatime
run cp /fstab.nas /etc/fstab
ok "a missing line changes nothing"

run sh -c 'mv /disk/Photos /disk/real && ln -s /disk/real /disk/Photos'
if run /files/mounts/install.sh >/dev/null 2>&1; then fail "the script accepted a link"; fi
run cmp /fstab.nas /etc/fstab || fail "the script changed fstab in spite of a link"
run sh -c 'rm /disk/Photos && mv /disk/real /disk/Photos'
ok "a share folder that is a link changes nothing"

# --- The normal run ---------------------------------------------------------------

# A program with the setuid bit, and a process that keeps a file open
run sh -c 'cp /usr/bin/id /disk/Media/id && chmod 4755 /disk/Media/id'
effective() { run setpriv --reuid=65534 --clear-groups /exports/Media/id -u; }
[[ $(effective) == 0 ]] || fail "the test program does not work"
run sh -c 'nohup sh -c "exec 3>/exports/data/open; while sleep 0.2; do echo x >&3 || exit; done" >/dev/null 2>&1 & echo $! >/writer'
run mount --options-source disable -o remount,bind,ro /exports/config

run /files/mounts/install.sh
[[ $(options /exports/config) == ro,nosuid,nodev,relatime ]] || fail "the script dropped another option: $(options /exports/config)"
run mount --options-source disable -o remount,bind,rw /exports/config
all_have rw,nosuid,nodev,relatime
[[ $(effective) == 65534 ]] || fail "the setuid bit still works"
ok "all mounts have the options, and the setuid bit does nothing"

run sh -c 'size=$(stat -c %s /exports/data/open); sleep 1; kill -0 $(cat /writer) && test $(stat -c %s /exports/data/open) -gt "$size"' \
    || fail "the writer stopped"
ok "an open file stays usable"

expected=$(run sed 's/defaults\?,bind/&,nosuid,nodev/' /fstab.nas)
[[ $(run cat /etc/fstab) == "${expected}" ]] || fail "other parts of fstab changed"
ok "only the options in fstab changed"

before=$(run stat -c '%i %y' /etc/fstab)
run /files/mounts/install.sh >/dev/null
[[ $(run stat -c '%i %y' /etc/fstab) == "${before}" ]] || fail "the second run changed fstab"
ok "a second run changes nothing"

restart
all_have rw,nosuid,nodev,relatime
[[ $(options /exports/home-assistant) == *noexec* ]] || fail "/exports/home-assistant is not mounted"
ok "the options stay after a restart"

# --- The exports ------------------------------------------------------------------

run /files/nfs/install.sh >/dev/null
run cmp /files/nfs/exports /etc/exports || fail "the exports are not in place"
count=$(grep '^/' "${files}/nfs/exports" | grep -o '(' | wc -l)
[[ $(run exportfs -s | wc -l) -eq ${count} ]] || fail "not all exports are active"
ok "all ${count} exports are active"

run sh -c 'cp -r /files/nfs /broken && echo "/exports/data 172.16.20.4(rw,unknown)" >>/broken/exports'
if run /broken/install.sh >/dev/null 2>&1; then fail "the script accepted a wrong option"; fi
run cmp /files/nfs/exports /etc/exports || fail "the previous exports are not back"
[[ $(run exportfs -s | wc -l) -eq ${count} ]] || fail "not all exports are active after the failure"
ok "wrong exports restore the previous ones"

# Without mountpoint, a client can reach the system disk through the empty folder
# below a share that is not mounted
if grep -E '^/exports/' "${files}/nfs/exports" | tr ' ' '\n' | grep '(' | grep -v mountpoint; then
    fail "an export has no option mountpoint"
fi
ok "all shares are exported only while they are mounted"

root_clients=$(grep '^/' "${files}/nfs/exports" | tr ' ' '\n' | grep no_root_squash | sed 's/(.*//' | sort -u)
[[ ${root_clients} == 172.16.99.10 ]] || fail "these clients can write as root: ${root_clients//$'\n'/ }"
ok "only the workstation can write as root"

# --- A share folder that is a link at the start -----------------------------------

run sh -c 'mv /disk/Volsync /disk/real && ln -s /etc /disk/Volsync'
restart
if run mountpoint -q /exports/Volsync; then fail "the NAS mounted a link"; fi
[[ -z $(run ls -A /exports/Volsync) ]] || fail "the folder below the mount is not empty"
for share in Media Photos config data; do
    run mountpoint -q "/exports/${share}" || fail "/exports/${share} is not mounted"
done
run systemctl is-active --quiet local-fs.target || fail "the start stopped at the mounts"
run sh -c 'rm /disk/Volsync && mv /disk/real /disk/Volsync'
run systemctl start exports-Volsync.mount
all_have rw,nosuid,nodev,relatime
ok "the NAS starts without a share folder that is a link, and mounts the folder later"
