#!/usr/bin/env bash
# Keep the query database and the block lists of Pi-hole on the RAID. Pi-hole writes
# the queries all the time and the lists each week, and the eMMC was 90 to 100
# percent worn in December 2026. OpenTofu runs this as root. Safe to run again.
# No -E: with it, a failure inside $(...) runs the rollback in a subshell too
set -euo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

dir=/mnt/storage/pihole
db=${dir}/pihole-FTL.db
old=/etc/pihole/pihole-FTL.db
# Pi-hole keeps gravity_old.db and listsCache in the folder of this file
gravity=${dir}/gravity.db
old_gravity=/etc/pihole/gravity.db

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

previous=$(pihole-FTL --config files.database)
previous_gravity=$(pihole-FTL --config files.gravity)
if [[ ${previous} == "${db}" && ${previous_gravity} == "${gravity}" ]]; then
    resolves || { echo "Pi-hole does not resolve" >&2; exit 1; }
    echo "the databases are on the RAID"
    exit 0
fi
if pgrep -f /opt/pihole/gravity.sh >/dev/null; then
    echo "Pi-hole updates its lists now. Try again later." >&2
    exit 1
fi

rollback() {
    trap - ERR
    set +e
    echo "failed, Pi-hole goes back to ${previous} and ${previous_gravity}" >&2
    journalctl -u pihole-FTL.service -n 20 --no-pager >&2
    systemctl stop pihole-FTL.service
    pihole-FTL --config files.database "${previous}" >/dev/null
    pihole-FTL --config files.gravity "${previous_gravity}" >/dev/null
    systemctl start pihole-FTL.service
    if resolves; then echo "restored" >&2; else echo "restored, but Pi-hole does NOT resolve" >&2; fi
    exit 1
}
trap rollback ERR

# copy_db <from> <to>: copy a database while Pi-hole does not run
copy_db() {
    local check
    step "write the changes in ${1}-wal into the database"
    pihole-FTL sqlite3 "${1}" 'PRAGMA wal_checkpoint(TRUNCATE);'
    step "copy ${1} to ${2}.new"
    install -m 0640 -o pihole -g pihole "${1}" "${2}.new"
    step "check the copy"
    check=$(pihole-FTL sqlite3 "${2}.new" 'PRAGMA quick_check;')
    [[ ${check} == ok ]] || { echo "the check said: ${check}" >&2; return 1; }
    mv "${2}.new" "${2}"
}

# set_path <setting> <file>
set_path() {
    local setting
    step "set ${1} to ${2}"
    pihole-FTL --config "${1}" "${2}"
    setting=$(pihole-FTL --config "${1}")
    [[ ${setting} == "${2}" ]] || { echo "${1} is ${setting}" >&2; return 1; }
}

# DNS on the NAS stops until Pi-hole starts again. The copy of the query database
# takes about a minute.
step "stop Pi-hole"
systemctl stop pihole-FTL.service
if [[ ${previous} != "${db}" ]]; then
    if [[ -f ${previous} ]]; then copy_db "${previous}" "${db}"; fi
    set_path files.database "${db}"
fi
if [[ ${previous_gravity} != "${gravity}" ]]; then
    # It holds the groups and clients too, so Pi-hole cannot make it again
    [[ -f ${previous_gravity} ]] || { echo "${previous_gravity} is missing" >&2; false; }
    copy_db "${previous_gravity}" "${gravity}"
    if [[ -d ${previous_gravity%/*}/listsCache ]]; then
        cp -a "${previous_gravity%/*}/listsCache" "${dir}/"
    fi
    set_path files.gravity "${gravity}"
fi
step "start Pi-hole"
systemctl start pihole-FTL.service
step "wait until Pi-hole resolves"
resolves || { journalctl -u pihole-FTL.service -n 30 --no-pager >&2; false; }
trap - ERR

# Only the copies on the RAID are in use now
if [[ ${previous} == "${old}" ]]; then
    rm -f "${old}" "${old}-wal" "${old}-shm"
fi
if [[ ${previous_gravity} == "${old_gravity}" ]]; then
    rm -f "${old_gravity}" "${old_gravity%/*}/gravity_old.db"
    rm -rf "${old_gravity%/*}/listsCache"
fi
echo "the databases are on the RAID"
