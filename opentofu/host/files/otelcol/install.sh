#!/usr/bin/env bash
# Prepare the OpenTelemetry agent: user, directories and unit. The user tofu
# installs the binary and the configuration. Also install the node exporter and
# push-metrics, which the timers of the other modules use.
# OpenTofu runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

unit=/etc/systemd/system/otelcol.service
backup=/var/backups/opentofu-otelcol.service
defaults=/etc/default/prometheus-node-exporter
defaults_backup=/var/backups/opentofu-prometheus-node-exporter.default

# After a new installation of the NAS, "services" still has to install the binary
# and the configuration
ready() {
    [[ -x /opt/otelcol/bin/otelcol-contrib && -f /etc/otelcol/config.yaml ]]
}

installed() {
    [[ $(dpkg-query -W -f '${Status}' "${1}" 2>/dev/null) == 'install ok installed' ]]
}

# The exporter answers with the state and the use of the RAID, and only on the
# loopback address
exporter_answers() {
    local metrics
    metrics=$(curl -fsS --retry 30 --retry-delay 1 --retry-connrefused http://127.0.0.1:9100/metrics)
    [[ ${metrics} == *$'\nnode_md_disks{'* ]]
    [[ ${metrics} == *$'\nnode_filesystem_avail_bytes{'*'mountpoint="/mnt/storage"'* ]]
    [[ $(ss -Hltn 'sport = :9100' | awk '{ print $4 }') == 127.0.0.1:9100 ]]
}

# Restart=on-failure restarts a broken agent after 10 seconds, so after 15 seconds
# a running agent is a working agent
agent_runs() {
    sleep 15
    systemctl is-active --quiet otelcol.service
}

# The agent reads the journal and the log files of nginx and Pi-hole
id otelcol &>/dev/null \
    || useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin otelcol
usermod -a -G systemd-journal,adm,pihole otelcol

# tofu owns the files. New files in /etc/otelcol get the group otelcol, so the
# agent can read them. Root never changes a file in these directories, because
# tofu can swap it for a link to any file.
install -d -m 0755 -o root -g root /opt/otelcol
install -d -m 0755 -o tofu -g tofu /opt/otelcol/bin
install -d -m 2750 -o tofu -g otelcol /etc/otelcol

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous files" >&2
    journalctl -u otelcol.service -u prometheus-node-exporter.service -n 20 --no-pager >&2
    [[ ! -f ${backup} ]] || install -m 0644 "${backup}" "${unit}"
    [[ ! -f ${defaults_backup} ]] || install -m 0644 "${defaults_backup}" "${defaults}"
    systemctl daemon-reload
    systemctl restart prometheus-node-exporter.service
    if ready; then systemctl restart otelcol.service; fi
    exit 1
}
[[ ! -f ${unit} ]] || install -m 0644 "${unit}" "${backup}"
[[ ! -f ${defaults} ]] || install -m 0644 "${defaults}" "${defaults_backup}"
trap rollback ERR

# The defaults file comes first, so the exporter never listens on all
# addresses. --force-confold keeps it when the package installs.
install -m 0644 node-exporter.default "${defaults}"
# The recommended collectors package adds timers that write to the eMMC
if ! installed prometheus-node-exporter; then
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y --no-install-recommends \
        -o Dpkg::Options::=--force-confold prometheus-node-exporter
fi
if installed prometheus-node-exporter-collectors; then
    apt-get -o DPkg::Lock::Timeout=600 purge -y prometheus-node-exporter-collectors
fi
systemctl enable --quiet prometheus-node-exporter.service
systemctl restart prometheus-node-exporter.service
exporter_answers

installed jq || DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 install -y --no-install-recommends jq
install -m 0755 push-metrics /usr/local/sbin/

install -m 0644 otelcol.service "${unit}"
systemctl daemon-reload
systemctl enable --quiet otelcol.service
if ready; then
    systemctl restart otelcol.service
    agent_runs
fi

echo "the agent is ready"
