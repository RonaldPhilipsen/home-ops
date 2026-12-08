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
data=/exports/data/garage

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

[[ $(readlink -f /var/lib/garage/data) == "${data}/data" && $(readlink -f /var/lib/garage/meta) == "${data}/meta" ]] \
    || { echo "Garage does not store its data in ${data}" >&2; exit 1; }
healthy 1 || { echo "not all Garage nodes are healthy, nothing changed" >&2; exit 1; }

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous unit" >&2
    journalctl -u garage.service -n 30 --no-pager >&2
    systemctl stop garage.service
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

install -m 0644 "${unit}" "${backup}"
trap rollback ERR

# tofu owns the binary and the configuration. The configuration holds the RPC
# secret and the admin token. New files in /etc/garage get the group garage.
install -d -m 0755 -o root -g root /opt/garage
install -d -m 0755 -o tofu -g tofu /opt/garage/bin
install -d -m 2750 -o tofu -g garage /etc/garage
[[ -f /etc/garage/garage.toml ]] \
    || install -m 0640 -o tofu -g garage /etc/garage.toml /etc/garage/garage.toml
[[ -x /opt/garage/bin/garage ]] \
    || install -m 0755 -o tofu -g tofu /usr/local/bin/garage /opt/garage/bin/garage

# Most of the work happens while Garage runs. The second run gets the new files.
chown -R -h garage:garage "${data}"
systemctl stop garage.service
chown -R -h garage:garage "${data}"
chmod 0750 "${data}" "${data}/data"
chmod 0700 "${data}/meta"

install -m 0644 garage.service "${unit}"
systemctl daemon-reload
systemctl enable --quiet garage.service
systemctl start garage.service

healthy 60
pgrep -u garage -x garage >/dev/null
[[ -z $(pgrep -u root -x garage || true) ]]

# The command line. Root must not run a binary that tofu can replace.
trap - ERR
rm -f /usr/local/bin/garage
install -m 0755 garage-cli /usr/local/bin/garage
rm -f /etc/garage.toml

echo "Garage runs as the user garage"
