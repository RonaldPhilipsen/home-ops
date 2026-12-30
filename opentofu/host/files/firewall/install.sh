#!/usr/bin/env bash
# Allow only the ports in use on the NAS, each from the networks that need it.
# The script loads only its own nftables table, so other tables stay as they are.
# It also removes the older table that limited only the Garage RPC port, and the
# older DNS redirect of iptables-persistent, because the new table contains both
# rules. OpenTofu runs this as root. Safe to run again. If a step fails, the
# script restores the previous rules.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

rules=/etc/nftables.d/nas-firewall.nft
unit=/etc/systemd/system/nas-firewall.service
backup=/var/backups/opentofu-nas-firewall
old_rules=/etc/nftables.d/garage-rpc.nft
old_unit=/etc/systemd/system/garage-rpc-firewall.service
old_backup=/var/backups/opentofu-garage-rpc
old_iptables=/etc/iptables/rules.v4
iptables_packages=(iptables-persistent netfilter-persistent)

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

# The sources that the rules accept for each port. Keep this in step with
# nas-firewall.nft.
nodes_and_management='^(172\.16\.20\.[4-6]|172\.16\.99\.[0-9]+)$'
nfs_clients='^(172\.16\.20\.[4-6]|172\.16\.99\.[0-9]+|172\.16\.10\.24)$'
lan='^(10\.[0-9.]+|172\.(1[6-9]|2[0-9]|3[01])\.[0-9.]+|192\.168\.[0-9.]+)$'
home_ipv6='^fddb:f9d5:b4a7:1:'
nfs_ports='^(111|2049|4045|20048|32765)$'
allowed() {
    local port=${1} address=${2}
    case ${port} in
        22 | 8443 | 3901) [[ ${address} =~ ${nodes_and_management} ]] ;;
        53) [[ ${address} =~ ${lan} || ${address} =~ ${home_ipv6} ]] ;;
        80 | 443) [[ ${address} =~ ${lan} ]] ;;
        *) [[ ${port} =~ ${nfs_ports} && ${address} =~ ${nfs_clients} ]] ;;
    esac
}

dpkg-query -W -f '${Status}' nftables 2>/dev/null | grep -q 'install ok installed' \
    || DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nftables

# A syntax error must not change anything
nft -c -f nas-firewall.nft

# The older DNS redirect, as iptables-save prints it
old_redirect=$(
    for protocol in udp tcp; do
        for address in 8.8.8.8 8.8.4.4; do
            echo "-A PREROUTING -d ${address}/32 -p ${protocol} -m ${protocol} --dport 53 -j REDIRECT --to-ports 53"
        done
    done
)
# Print each line of iptables-save that is not part of the older redirect, and not
# an empty chain of the table nat
other_rules() {
    awk -v old="${old_redirect}" '
        BEGIN { count = split(old, lines, "\n"); for (i = 1; i <= count; i++) known[lines[i]] = 1 }
        /^$/ || /^# (Generated|Completed|Warning)/ || /^\*nat$/ || /^COMMIT$/ { next }
        /^:(PREROUTING|INPUT|OUTPUT|POSTROUTING) ACCEPT / || ($0 in known) { next }
        { print }'
}

# The table "ip nat" and iptables-persistent go away below. Stop if they hold
# anything else.
had_redirect=false
nat=""
if nft list table ip nat >/dev/null 2>&1; then
    had_redirect=true
    nat=$(iptables-save -t nat)
fi
others=$(other_rules <<<"${nat}")
for file in "${old_iptables}" /etc/iptables/rules.v6; do
    if [[ -e ${file} ]]; then others+=$(other_rules <"${file}"); fi
done
if [[ -n ${others} ]]; then
    echo "The table ip nat or /etc/iptables has more than the DNS redirect. Nothing changed." >&2
    echo "${others}" >&2
    exit 1
fi

# Print those of the packages that are not completely gone
installed_packages() {
    { dpkg-query -W -f '${db:Status-Status} ${Package}\n' "${iptables_packages[@]}" 2>/dev/null || true; } \
        | awk '$1 != "not-installed" { print $2 }'
}

# NFSv3 finds mountd, statd and lockd through rpcbind. Each of them must use a
# port that the rules allow. The module nfs fixes the ports, but they change only
# when the NFS server starts again.
registered=$(rpcinfo -p)
wrong=$(awk 'NR > 1 && $4 !~ /^(111|2049|4045|20048|32765)$/ { print $5 "/" $3 " on port " $4 }' <<<"${registered}" | sort -u)
if [[ -n ${wrong} ]]; then
    echo "These RPC services use ports that the rules would drop. Nothing changed." >&2
    echo "${wrong}" >&2
    echo "Reboot the NAS, or restart the NFS server, so that they use the ports in /etc/nfs.conf.d. Then apply again." >&2
    exit 1
fi

# Each client that is connected now must stay connected. A client outside the
# rules, for example on an unknown network, would lose its service. Traffic from
# the NAS to its own addresses goes through the loopback interface, which the
# rules accept.
own=$(ip -o addr show | awk '{ print $4 }' | cut -d/ -f1)
listening=$(ss -Hltn | awk '{ print $4 }' | sed -E 's/.*:([0-9]+)$/\1/' | sort -u)
while read -r local peer; do
    [[ -z ${local} ]] && continue
    port=${local##*:}
    grep -qx "${port}" <<<"${listening}" || continue
    address=$(sed -E 's/^\[(::ffff:)?//; s/\]?:[0-9]+$//' <<<"${peer}")
    grep -qxF "${address}" <<<"${own}" && continue
    allowed "${port}" "${address}" \
        || { echo "${address} uses port ${port} now, but the rules would drop it. Nothing changed." >&2; exit 1; }
done < <(ss -Htn state established | awk '{ print $3, $4 }')

garage=false
if healthy 1; then garage=true; fi

if cmp -s nas-firewall.nft "${rules}" && cmp -s nas-firewall.service "${unit}" \
    && systemctl is-enabled --quiet nas-firewall.service \
    && systemctl is-active --quiet nas-firewall.service \
    && [[ ! -e ${old_unit} && ! -e ${old_iptables} && ${had_redirect} == false && -z $(installed_packages) ]]; then
    echo "the firewall allows only the ports in use, nothing changed"
    exit 0
fi

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous rules" >&2
    # First the old Garage rule, so that port 3901 is never open to all
    if [[ -f ${old_backup}.service && ! -e ${old_unit} ]]; then
        install -m 0644 "${old_backup}.nft" "${old_rules}"
        install -m 0644 "${old_backup}.service" "${old_unit}"
        systemctl daemon-reload
        systemctl enable --quiet garage-rpc-firewall.service
        systemctl start garage-rpc-firewall.service
    fi
    # Also before the older rules, so that the DNS redirect never stops
    if [[ ${had_redirect} == true ]]; then iptables-restore -T nat <<<"${nat}"; fi
    if [[ -f ${backup}.nft ]]; then
        install -m 0644 "${backup}.nft" "${rules}"
        nft -f "${rules}"
    else
        rm -f "${rules}"
        nft delete table inet nas_firewall 2>/dev/null
    fi
    if [[ -f ${backup}.service ]]; then
        install -m 0644 "${backup}.service" "${unit}"
    else
        systemctl disable --quiet nas-firewall.service 2>/dev/null
        rm -f "${unit}"
    fi
    systemctl daemon-reload
    exit 1
}

install -d -m 0755 -o root -g root /var/backups
rm -f "${backup}.nft" "${backup}.service" "${old_backup}.nft" "${old_backup}.service"
if [[ -f ${rules} ]]; then install -m 0644 "${rules}" "${backup}.nft"; fi
if [[ -f ${unit} ]]; then install -m 0644 "${unit}" "${backup}.service"; fi
# Keep the old Garage rule until the new table works
if [[ -f ${old_unit} && -f ${old_rules} ]]; then
    install -m 0644 "${old_rules}" "${old_backup}.nft"
    install -m 0644 "${old_unit}" "${old_backup}.service"
fi
trap rollback ERR

install -d -m 0755 -o root -g root /etc/nftables.d
install -m 0644 -o root -g root nas-firewall.nft "${rules}"
install -m 0644 -o root -g root nas-firewall.service "${unit}"
systemctl daemon-reload
systemctl enable --quiet nas-firewall.service
# One transaction for both tables, so one DNS redirect is active at each moment
if [[ ${had_redirect} == true ]]; then
    nft -f - <<<"include \"${rules}\"
delete table ip nat"
fi
# One nft transaction replaces the table, so the ports are never open in between
if systemctl is-active --quiet nas-firewall.service; then
    systemctl reload nas-firewall.service
else
    systemctl start nas-firewall.service
fi

# Not with a pipe: grep -q stops early, and then nft fails with SIGPIPE
loaded=$(nft list table inet nas_firewall)
grep -q 'policy drop;' <<<"${loaded}"
grep -q 'tcp dport 3901 ip saddr @nodes_and_management accept' <<<"${loaded}"
grep -q 'th dport 53 redirect to :53' <<<"${loaded}"

# The new table limits port 3901 too, so the old table can go. Stop deletes it.
if [[ -e ${old_unit} ]]; then
    systemctl disable --quiet --now garage-rpc-firewall.service
    rm -f "${old_unit}" "${old_rules}"
    systemctl daemon-reload
fi

# The rules must not cut Garage off from the pods
[[ ${garage} == false ]] || healthy 30
for service in ssh nginx pihole-FTL nfs-server; do
    systemctl is-active --quiet "${service}.service"
done

trap - ERR
rm -f "${old_backup}.nft" "${old_backup}.service"

# Last, because the rollback does not install packages. First move the file away,
# so that the older redirect stays off at the next boot also if apt fails.
if [[ -e ${old_iptables} ]]; then mv "${old_iptables}" "${backup}.rules.v4"; fi
if [[ -n $(installed_packages) ]]; then
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 \
        purge -y --no-auto-remove "${iptables_packages[@]}"
fi
echo "the firewall allows only the ports in use"
