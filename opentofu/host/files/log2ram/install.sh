#!/usr/bin/env bash
# Keep /var/log in memory, because frequent writes wear out the eMMC. log2ram
# copies the logs to the eMMC at shutdown, and to the RAID once a day. OpenTofu
# runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

# log2ram does not start if /var/log is larger than this
size=512M
archive=/mnt/storage/old-logs
copy=/mnt/storage/log-copy

mountpoint -q /mnt/storage || { echo "/mnt/storage is not mounted" >&2; exit 1; }

command -v log2ram rsync >/dev/null || apt-get install -y log2ram rsync

# Debian no longer writes these files, and logrotate does not know them
for log in daemon.log debug messages; do
    [[ -s /var/log/${log} ]] || continue
    if grep -rqs "/var/log/${log}" /etc/rsyslog.conf /etc/rsyslog.d; then continue; fi
    install -d -m 0700 -o root -g root "${archive}"
    target="${archive}/${log}-$(date -r "/var/log/${log}" +%F).gz"
    gzip -c "/var/log/${log}" >"${target}.new"
    gzip -t "${target}.new"
    mv "${target}.new" "${target}"
    rm "/var/log/${log}"
done

# If /var/log is full, logrotate cannot compress and never recovers by itself.
# Rotate by size, and check each hour.
install -m 0644 logrotate-maxsize /etc/logrotate.d/00-maxsize
install -D -m 0644 logrotate-timer.conf /etc/systemd/system/logrotate.timer.d/hourly.conf
install -d -m 0700 -o root -g root "${copy}"
install -D -m 0644 log2ram-daily.conf /etc/systemd/system/log2ram-daily.service.d/storage.conf
systemctl daemon-reload
systemctl restart logrotate.timer

# These services keep their log files open
restart_writers() {
    local unit
    for unit in rsyslog.service nginx.service pihole-FTL.service; do
        if systemctl cat "${unit}" &>/dev/null; then systemctl try-restart "${unit}"; fi
    done
}

rollback() {
    trap - ERR
    set +e
    echo "failed, the logs stay on the eMMC" >&2
    journalctl -u log2ram.service -n 20 --no-pager >&2
    systemctl stop log2ram.service
    restart_writers
    exit 1
}

if ! grep -qx "SIZE=${size}" /etc/log2ram.conf || [[ $(findmnt -no FSTYPE /var/log) != tmpfs ]]; then
    # Stop with the old configuration, so that the logs go to the eMMC first
    systemctl stop log2ram.service
    sed -i "s/^SIZE=.*/SIZE=${size}/" /etc/log2ram.conf
    systemctl reset-failed log2ram.service log2ram-daily.service || true
    systemctl enable --quiet log2ram.service log2ram-daily.timer
    trap rollback ERR
    systemctl start log2ram.service
    restart_writers
fi

[[ $(findmnt -no FSTYPE /var/log) == tmpfs ]]
systemctl start log2ram-daily.service
[[ -s ${copy}/syslog ]]
systemctl is-active --quiet rsyslog.service nginx.service

echo "the logs are in memory"
