#!/usr/bin/env bash
# Give the health of the disks to the node exporter, and compare all data with its
# checksums each month. OpenTofu runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

units=/etc/systemd/system
files=(/usr/local/sbin/{disk-metrics,btrfs-scrub}
    "${units}"/{disk-metrics,btrfs-scrub}.{service,timer})
timers=(disk-metrics.timer btrfs-scrub.timer)
backup=/var/backups/opentofu-disks.tar

previous=()
for file in "${files[@]}"; do [[ ! -e ${file} ]] || previous+=("${file#/}"); done
rm -f "${backup}"
((${#previous[@]} == 0)) || tar -C / -cpf "${backup}" "${previous[@]}"

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous files" >&2
    journalctl -u disk-metrics.service -n 20 --no-pager >&2
    systemctl disable --quiet --now "${timers[@]}"
    rm -f "${files[@]}"
    [[ ! -f ${backup} ]] || tar -C / -xpf "${backup}"
    systemctl daemon-reload
    [[ ! -f ${backup} ]] || systemctl enable --quiet --now "${timers[@]}"
    exit 1
}
trap rollback ERR

packages=()
for package in btrfs-progs smartmontools jq; do
    [[ $(dpkg-query -W -f '${Status}' "${package}" 2>/dev/null) == 'install ok installed' ]] || packages+=("${package}")
done
if ((${#packages[@]} > 0)); then
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y -q --no-install-recommends "${packages[@]}"
fi

install -d -m 0755 /var/lib/disk-metrics /var/lib/btrfs
install -m 0755 disk-metrics btrfs-scrub /usr/local/sbin/
install -m 0644 disk-metrics.service disk-metrics.timer btrfs-scrub.service btrfs-scrub.timer "${units}/"
systemctl daemon-reload
systemctl enable --quiet "${timers[@]}"
systemctl restart "${timers[@]}"
systemctl start disk-metrics.service

metrics=$(curl -fsS http://127.0.0.1:9100/metrics)
[[ ${metrics} == *$'\nnode_emmc_life_time{'* && ${metrics} == *$'\nnode_btrfs_device_errors_total{'* ]]
# Each disk gave all its values
[[ $(grep -c '^node_nvme_media_errors_total{' <<<"${metrics}") -eq $(find /sys/class/nvme -mindepth 1 | wc -l) ]]

echo "the node exporter shows the health of the disks"
