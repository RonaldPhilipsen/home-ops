#!/usr/bin/env bash
# Keep the query database of Pi-hole on the RAID. Pi-hole writes it all the time,
# and the eMMC was 90 to 100 percent worn in December 2026. OpenTofu runs this as
# root. Safe to run again.
# No -E: with it, a failure inside $(...) runs the rollback in a subshell too
set -euo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

dir=/mnt/storage/pihole
db=${dir}/pihole-FTL.db
old=/etc/pihole/pihole-FTL.db

# OpenTofu shows this output only when the script fails
step() { echo "step: $*" >&2; }

# Pi-hole reads the queries of the last day from the database before it answers
resolves() {
    local _
    for _ in $(seq 1 60); do
        [[ -z $(dig +short +time=2 +tries=1 @127.0.0.1 example.com A) ]] || return 0
        sleep 2
    done
    return 1
}

mountpoint -q /mnt/storage || { echo "/mnt/storage is not mounted" >&2; exit 1; }
install -d -m 0750 -o pihole -g pihole "${dir}"
install -D -m 0644 storage.conf /etc/systemd/system/pihole-FTL.service.d/storage.conf
systemctl daemon-reload

if [[ $(pihole-FTL --config files.database) == "${db}" ]]; then
    resolves || { echo "Pi-hole does not resolve" >&2; exit 1; }
    echo "the query database is on the RAID"
    exit 0
fi

previous=$(pihole-FTL --config files.database)
rollback() {
    trap - ERR
    set +e
    echo "failed, Pi-hole goes back to ${previous}" >&2
    journalctl -u pihole-FTL.service -n 20 --no-pager >&2
    systemctl stop pihole-FTL.service
    pihole-FTL --config files.database "${previous}" >/dev/null
    systemctl start pihole-FTL.service
    if resolves; then echo "restored" >&2; else echo "restored, but Pi-hole does NOT resolve" >&2; fi
    exit 1
}
trap rollback ERR

# DNS on the NAS stops until Pi-hole starts again. The copy takes about a minute.
step "stop Pi-hole"
systemctl stop pihole-FTL.service
if [[ -f ${previous} ]]; then
    step "write the queries of ${previous}-wal into the database"
    pihole-FTL sqlite3 "${previous}" 'PRAGMA wal_checkpoint(TRUNCATE);'
    step "copy ${previous} to ${db}.new"
    install -m 0640 -o pihole -g pihole "${previous}" "${db}.new"
    step "check the copy"
    check=$(pihole-FTL sqlite3 "${db}.new" 'PRAGMA quick_check;')
    [[ ${check} == ok ]] || { echo "the check said: ${check}" >&2; false; }
    mv "${db}.new" "${db}"
fi
step "set files.database to ${db}"
pihole-FTL --config files.database "${db}"
setting=$(pihole-FTL --config files.database)
[[ ${setting} == "${db}" ]] || { echo "files.database is ${setting}" >&2; false; }
step "start Pi-hole"
systemctl start pihole-FTL.service
step "wait until Pi-hole resolves"
resolves || { journalctl -u pihole-FTL.service -n 30 --no-pager >&2; false; }
trap - ERR

# Only the copy on the RAID is in use now
if [[ ${previous} == "${old}" ]]; then
    rm -f "${old}" "${old}-wal" "${old}-shm"
fi
echo "the query database is on the RAID"
