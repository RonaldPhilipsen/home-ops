#!/usr/bin/env bash
# Run Garage as its own user. OpenTofu runs this as root. Safe to run again.
# If a step fails, the script restores the previous unit.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

unit=/etc/systemd/system/garage.service
backup=/var/backups/opentofu-garage.service
data=/mnt/storage/garage
# Until 2026-12 the data was in the "data" NFS share. NFS clients could read the
# files there without S3 authentication.
old=/mnt/storage/data/garage
old_link=/exports/data/garage
moved=false

# The two pods in the cluster must serve all requests during the restart, so all
# three nodes must be up. Garage says "fully operational" only in that case.
healthy() {
    local _
    for _ in $(seq "${1}"); do
        if curl -sS --max-time 5 http://127.0.0.1:3903/health 2>/dev/null | grep -q 'fully operational'; then
            return 0
        fi
        sleep 2
    done
    return 1
}

# Without the data disk, Garage would start empty on the eMMC
mountpoint -q /mnt/storage || { echo "/mnt/storage is not mounted" >&2; exit 1; }

# After a new installation of the NAS, "services" still has to install the binary
# and the configuration. The data on the disk can be there already.
installed=false
if [[ -x /opt/garage/bin/garage && -f /etc/garage/garage.toml ]]; then
    installed=true
    healthy 1 || { echo "not all Garage nodes are healthy, nothing changed" >&2; exit 1; }
fi

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous unit" >&2
    journalctl -u garage.service -n 30 --no-pager >&2
    systemctl stop garage.service
    if [[ ${moved} == true ]]; then
        mv --no-copy -T "${data}" "${old}"
        ln -sfn "${old_link}/data" /var/lib/garage/data
        ln -sfn "${old_link}/meta" /var/lib/garage/meta
    fi
    install -m 0644 "${backup}" "${unit}"
    systemctl daemon-reload
    systemctl reset-failed garage.service
    # Root can use the files whoever owns them, so the owner can stay
    systemctl start garage.service
    if healthy 60; then echo "restored, Garage is healthy" >&2; else echo "restored, but Garage is NOT healthy" >&2; fi
    exit 1
}

id garage &>/dev/null \
    || useradd --system --user-group --no-create-home --home-dir /var/lib/garage --shell /usr/sbin/nologin garage

if [[ ${installed} == true ]]; then
    install -m 0644 "${unit}" "${backup}"
    trap rollback ERR
fi

# tofu owns the binary and the configuration. The configuration holds the RPC
# secret and the admin token. New files in /etc/garage get the group garage.
install -d -m 0755 -o root -g root /opt/garage
install -d -m 0755 -o tofu -g tofu /opt/garage/bin
install -d -m 2750 -o tofu -g garage /etc/garage

# Move the data out of the NFS share. Both paths are on the same file system,
# so this is a rename. --no-copy makes it fail instead of copying.
if [[ -d ${old} && ! -e ${data} ]]; then
    [[ ${installed} == false ]] || systemctl stop garage.service
    mv --no-copy -T "${old}" "${data}"
    moved=true
fi

# The unit and the configuration use these links
install -d -m 0755 -o garage -g garage /var/lib/garage
mkdir -p "${data}/data" "${data}/meta"
ln -sfn "${data}/data" /var/lib/garage/data
ln -sfn "${data}/meta" /var/lib/garage/meta

# Most of the work happens while Garage runs. The second run gets the new files.
chown -R -h garage:garage "${data}"
[[ ${installed} == false ]] || systemctl stop garage.service
chown -R -h garage:garage "${data}"
# Garage runs a program that tofu installs, so it can swap these directories for
# links. chmod follows links, so it runs as garage.
chmod 0750 "${data}"
runuser -u garage -- chmod 0750 "${data}/data"
runuser -u garage -- chmod 0700 "${data}/meta"

install -m 0644 garage.service "${unit}"
systemctl daemon-reload
systemctl enable --quiet garage.service
if [[ ${installed} == true ]]; then
    systemctl start garage.service
    healthy 60
    pgrep -u garage -x garage >/dev/null
    [[ -z $(pgrep -u root -x garage || true) ]]
fi

# The command line. Root must not run a binary that tofu can replace.
trap - ERR
install -m 0755 garage-cli /usr/local/bin/garage

echo "Garage is ready"
