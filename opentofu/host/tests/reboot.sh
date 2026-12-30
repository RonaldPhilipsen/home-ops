#!/usr/bin/env bash
# Test the checks of nas-reboot without a NAS and without root. A container gets a
# boot menu, a RAID and mounts like those of the NAS, so nothing changes on this
# machine. Needs: podman, and the internet for the Debian image.
set -euo pipefail

files=$(readlink -f "$(dirname "$(readlink -f "${0}")")/../files/kernel")

podman run --rm -i --cap-add SYS_ADMIN --security-opt label=disable --security-opt unmask=ALL \
    -v "${files}/nas-reboot:/nas-reboot:ro" docker.io/library/debian:trixie bash -s <<'EOF'
set -euo pipefail

old=7.3.9+deb14-arm64
new=7.3.11+deb14-arm64

# The programs that ask the kernel or need the real hardware
stub() { printf '#!/bin/bash\n%s\n' "${2}" >"/usr/local/bin/${1}"; chmod +x "/usr/local/bin/${1}"; }
stub uname "echo ${old}"
stub linux-version 'case $1 in list) cat /versions ;; sort) sort -V ;; esac'
stub lsinitramfs 'cat /initrd-content'
stub systemctl 'if [[ $1 == is-active ]]; then echo inactive; else echo "$*" >>/systemctl.log; fi'
stub pgrep 'exit 1'
stub losetup 'stat -c %i /disk/home-assistant/backups.img'
# The root of the container is not ext4
stub findmnt 'if [[ $* == *"SOURCE --mountpoint /" ]]; then echo /dev/mmcblk0p8
elif [[ $* == *"OPTIONS --mountpoint /" ]]; then echo rw,relatime
elif [[ $* == *--verify* ]]; then ! grep -q broken "${*: -1}"
else /usr/bin/findmnt "$@"; fi'
stub cat 'if [[ $* == /sys/fs/ext4/* ]]; then echo "$(</ext4-errors)"; else /usr/bin/cat "$@"; fi'

mount -t tmpfs tmpfs /sys/block
mkdir -p /sys/block/md0/md /boot/extlinux
echo 'root=PARTUUID=abc rw rootwait' >/cmdline
mount --bind /cmdline /proc/cmdline

mkdir -p /mnt/storage /exports/{Media,config,home-assistant} /disk/{Media,config,home-assistant}
truncate -s 1M /disk/home-assistant/backups.img
mount --bind /disk /mnt/storage
mount --bind /mnt/storage/Media /exports/Media
mount --bind /mnt/storage/config /exports/config
mount -t tmpfs tmpfs /exports/home-assistant

setup() {
    printf '%s\n' "${old}" "${new}" >/versions
    printf 'x/%s.ko.xz\n' sdhci-of-dwcmshc rk808-regulator spi-rockchip ext4 >/initrd-content
    echo 0 >/ext4-errors
    echo 0 >/sys/block/md0/md/degraded
    echo idle >/sys/block/md0/md/sync_action
    rm -f /var/lib/dpkg/updates/* /systemctl.log /run/reboot-required
    printf 'default l0\ntimeout 30\n' >/boot/extlinux/extlinux.conf
    local version number=0
    for version in "${new}" "${old}"; do
        echo kernel >"/boot/vmlinuz-${version}"
        echo initrd >"/boot/initrd.img-${version}"
        mkdir -p "/boot/dtbs/${version}" "/usr/lib/modules/${version}"
        echo dtb >"/boot/dtbs/${version}/nas.dtb"
        echo dep >"/usr/lib/modules/${version}/modules.dep"
        printf 'label l%s\n\tlinux /boot/vmlinuz-%s\n\tinitrd /boot/initrd.img-%s\n\tfdt /boot/dtbs/%s/nas.dtb\n\tappend root=PARTUUID=abc rw rootwait\n' \
            "${number}" "${version}" "${version}" "${version}" >>/boot/extlinux/extlinux.conf
        number=$((number + 1))
    done
    printf '%s\n' '# comment' 'UUID=1 /mnt/storage btrfs defaults 0 0' \
        '/mnt/storage/Media	/exports/Media	none	default,bind	0	0	' \
        '/mnt/storage/config /exports/config none defaults,bind,nosuid,nodev 0 0' \
        '/mnt/storage/home-assistant/backups.img /exports/home-assistant ext4 loop,nofail 0 0' >/etc/fstab
}

# refuses <what> <message>: the script gives this message and does not reboot
refuses() {
    local output
    if output=$(bash /nas-reboot 2>&1); then echo "FAIL: ${1}: it reboots" >&2; exit 1; fi
    [[ ${output} == *"PROBLEM: "*"${2}"* && ! -e /systemctl.log ]] || { printf 'FAIL: %s:\n%s\n' "${1}" "${output}" >&2; exit 1; }
    echo "ok: refuses: ${1}"
}

setup
output=$(bash /nas-reboot --check 2>&1) || { printf 'FAIL: the good state:\n%s\n' "${output}" >&2; exit 1; }
[[ ! -e /systemctl.log ]] || { echo 'FAIL: --check reboots' >&2; exit 1; }
bash /nas-reboot >/dev/null
[[ $(</systemctl.log) == reboot ]] || { echo 'FAIL: no reboot in the good state' >&2; exit 1; }
echo 'ok: --check does not reboot, and the good state reboots'

setup; echo "${old}" >/versions; sed -i '/^label l0/,/append/d; s/default l0/default l1/' /boot/extlinux/extlinux.conf
refuses 'the newest kernel runs' 'runs already'
setup; rm "/boot/initrd.img-${new}"; refuses 'no initrd' 'no usable initrd'
setup; : >"/boot/dtbs/${new}/nas.dtb"; refuses 'an empty board file' 'no usable fdt'
setup; sed -i 's/default l0/default l1/' /boot/extlinux/extlinux.conf; refuses 'an old default entry' 'the boot menu starts'
setup; sed -i 's/PARTUUID=abc/PARTUUID=def/' /boot/extlinux/extlinux.conf; refuses 'another root partition' 'another root'
setup; sed -i '/ext4/d' /initrd-content; refuses 'an initrd without ext4' 'no driver ext4'
setup; sed -i '/^label l1/,$d' /boot/extlinux/extlinux.conf; refuses 'no way back' 'no entry for the running kernel'
setup; echo 1 >/sys/block/md0/md/degraded; refuses 'a degraded RAID' 'is degraded'
setup; echo recover >/sys/block/md0/md/sync_action; refuses 'a RAID that recovers' 'is busy'
setup; touch /var/lib/dpkg/updates/0001; refuses 'an unfinished dpkg' 'unfinished packages'
setup; echo 2 >/ext4-errors; refuses 'errors on the system disk' 'file system errors'
setup; echo 'broken' >>/etc/fstab; refuses 'an error in fstab' 'findmnt --verify'
setup; echo '/mnt/storage/none /exports/none none bind 0 0' >>/etc/fstab; refuses 'a line that is not mounted' 'but not mounted'
setup; mv /disk/Media /disk/Media2; ln -s Media2 /disk/Media; refuses 'a source that is a link' 'is a symbolic link'
rm /disk/Media; refuses 'a source that is gone' 'missing'
mkdir /disk/Media; refuses 'a source that was replaced' 'is not the folder'
rm -r /disk/Media; mv /disk/Media2 /disk/Media
setup; mv /disk/home-assistant /disk/ha; ln -s ha /disk/home-assistant; refuses 'an image behind a link' 'is behind one'
echo 'all tests passed'
EOF
