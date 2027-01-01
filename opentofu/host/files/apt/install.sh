#!/usr/bin/env bash
# Move the package lists and the cache of apt to the RAID, because frequent
# writes wear out the eMMC. OpenTofu runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

mountpoint -q /mnt/storage || { echo "/mnt/storage is not mounted. Nothing changed." >&2; exit 1; }
# A running update still uses the old folders
for unit in apt-daily.service apt-daily-upgrade.service; do
    [[ $(systemctl show -P ActiveState "${unit}") != activating ]] \
        || { echo "${unit} runs now. Nothing changed. Try again later." >&2; exit 1; }
done

config=/etc/apt/apt.conf.d/54storage-cache
storage=/mnt/storage/apt
old_cache=/var/cache/apt
old_lists=/var/lib/apt/lists
backup=/var/backups/opentofu-apt.conf

rm -f "${backup}"
[[ ! -f ${config} ]] || cp -p "${config}" "${backup}"

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous configuration" >&2
    rm -f "${config}"
    [[ ! -f ${backup} ]] || cp -p "${backup}" "${config}"
    exit 1
}
trap rollback ERR

# The user _apt downloads the files, so it must reach these folders
install -d -m 0755 -o root -g root "${storage}" "${storage}"/{cache,cache/archives,lists}
install -d -m 0700 -o _apt -g root "${storage}"/{cache/archives,lists}/partial
install -m 0644 54storage-cache "${config}"

cache='' lists=''
eval "$(apt-config shell cache Dir::Cache/d lists Dir::State::lists/d)"
[[ ${cache%/} == "${storage}/cache" && ${lists%/} == "${storage}/lists" ]] \
    || { echo "apt does not use ${storage}: ${cache} ${lists}" >&2; false; }
apt-get -o DPkg::Lock::Timeout=600 -o APT::Update::Error-Mode=any update -q
[[ -n $(find "${storage}/lists" -maxdepth 1 -name '*Packages*' -print -quit) ]]

# The packages can help to go back to an older version, so keep them. apt
# downloads the lists again, and makes the cache files again.
find "${old_cache}/archives" -maxdepth 1 -name '*.deb' -exec cp -pn -t "${storage}/cache/archives" {} +
trap - ERR
find "${old_cache}/archives" -maxdepth 1 -name '*.deb' -delete
rm -f "${old_cache}"/{pkgcache,srcpkgcache}.bin
find "${old_lists}" -maxdepth 1 -type f ! -name lock -delete

echo "the lists and the cache of apt are on the RAID"
