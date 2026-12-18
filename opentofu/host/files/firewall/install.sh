#!/usr/bin/env bash
# Limit the Garage RPC port 3901 to the cluster nodes and the management VLAN.
# The script loads only its own nftables table, so the other ports stay open.
# OpenTofu runs this as root. Safe to run again. If a step fails, the script
# restores the previous rules.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

rules=/etc/nftables.d/garage-rpc.nft
unit=/etc/systemd/system/garage-rpc-firewall.service
backup=/var/backups/opentofu-garage-rpc

# Garage says "fully operational" only when all three nodes are up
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

# The addresses that the rules accept. Keep this in step with garage-rpc.nft.
allowed() {
    [[ ${1} =~ ^(127\.0\.0\.1|::1|172\.16\.20\.[4-6]|192\.168\.99\.[0-9]+)$ ]]
}

dpkg-query -W -f '${Status}' nftables 2>/dev/null | grep -q 'install ok installed' \
    || DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nftables

# A syntax error must not change anything
nft -c -f garage-rpc.nft

# Each node that is connected now must stay connected. A node outside the list,
# for example a pod without the address of its node, would lose Garage.
while read -r peer; do
    [[ -z ${peer} ]] && continue
    address=$(sed -E 's/^\[(::ffff:)?//; s/\]?:[0-9]+$//' <<<"${peer}")
    allowed "${address}" || { echo "${address} uses Garage RPC now, but the rules would drop it. Nothing changed." >&2; exit 1; }
done < <(ss -Htn state established '( sport = :3901 )' | awk '{ print $4 }')

garage=false
if healthy 1; then garage=true; fi

if cmp -s garage-rpc.nft "${rules}" && cmp -s garage-rpc-firewall.service "${unit}" \
    && systemctl is-enabled --quiet garage-rpc-firewall.service \
    && systemctl is-active --quiet garage-rpc-firewall.service; then
    echo "the Garage RPC port is limited, nothing changed"
    exit 0
fi

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous rules" >&2
    if [[ -f ${backup}.nft ]]; then
        install -m 0644 "${backup}.nft" "${rules}"
        nft -f "${rules}"
    else
        rm -f "${rules}"
        nft delete table inet garage_rpc 2>/dev/null
    fi
    if [[ -f ${backup}.service ]]; then
        install -m 0644 "${backup}.service" "${unit}"
    else
        systemctl disable --quiet garage-rpc-firewall.service 2>/dev/null
        rm -f "${unit}"
    fi
    systemctl daemon-reload
    exit 1
}

install -d -m 0755 -o root -g root /var/backups
rm -f "${backup}.nft" "${backup}.service"
if [[ -f ${rules} ]]; then install -m 0644 "${rules}" "${backup}.nft"; fi
if [[ -f ${unit} ]]; then install -m 0644 "${unit}" "${backup}.service"; fi
trap rollback ERR

install -d -m 0755 -o root -g root /etc/nftables.d
install -m 0644 -o root -g root garage-rpc.nft "${rules}"
install -m 0644 -o root -g root garage-rpc-firewall.service "${unit}"
systemctl daemon-reload
systemctl enable --quiet garage-rpc-firewall.service
# One nft transaction replaces the table, so the port is never open in between
if systemctl is-active --quiet garage-rpc-firewall.service; then
    systemctl reload garage-rpc-firewall.service
else
    systemctl start garage-rpc-firewall.service
fi

# Not with a pipe: grep -q stops early, and then nft fails with SIGPIPE
loaded=$(nft list table inet garage_rpc)
grep -q 'tcp dport 3901 counter packets [0-9]* bytes [0-9]* drop' <<<"${loaded}"
# The rules must not cut Garage off from the pods
[[ ${garage} == false ]] || healthy 30

trap - ERR
echo "only the nodes and the management VLAN reach the Garage RPC port"
