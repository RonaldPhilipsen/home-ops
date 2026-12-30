#!/usr/bin/env bash
# Make the NAS the IPv6 router of the home network. A WireGuard tunnel to the VPS
# carries the traffic. The script also makes the WireGuard key of the NAS. The
# private key never leaves the NAS, and each user can read the public key.
# The script changes nothing on eth0. OpenTofu runs this as root. Safe to run
# again. If a step fails, the script restores the previous files and services.
# The rollback uses the EXIT trap, because set -e in a function does not run an
# ERR trap.
set -euo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

key=/etc/wireguard/wg-vps.key
public_key=/var/lib/home-ipv6/nas.pub
backup=/var/backups/opentofu-home-ipv6
connection=/etc/NetworkManager/system-connections/home6.nmconnection

# First of all, because the tunnel cannot work without this key
vps_key=$(sed -n 's/^PublicKey = //p' wg-vps.conf)
[[ ${vps_key} =~ ^[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]=$ ]] \
    || { echo "wg-vps.conf has no valid public key of the VPS: '${vps_key}'. Nothing changed." >&2; exit 1; }

# Name, mode and place of each file
files=(
    "home-ipv6.nft 0644 /etc/nftables.d/home-ipv6.nft"
    "home-ipv6-firewall.service 0644 /etc/systemd/system/home-ipv6-firewall.service"
    "wg-vps.conf 0600 /etc/wireguard/wg-vps.conf"
    "wg-vps-service.conf 0644 /etc/systemd/system/wg-quick@wg-vps.service.d/home-ipv6.conf"
    "home6.nmconnection 0600 ${connection}"
    "radvd.conf 0644 /etc/radvd.conf"
    "radvd-service.conf 0644 /etc/systemd/system/radvd.service.d/home-ipv6.conf"
    "home-ipv6-watch 0755 /usr/local/lib/home-ipv6-watch"
    "home-ipv6-watch.service 0644 /etc/systemd/system/home-ipv6-watch.service"
)
# radvd is not in this list, because only the watch starts it
units=(home-ipv6-firewall.service wg-quick@wg-vps.service home-ipv6-watch.service)

need_package() {
    dpkg-query -W -f '${Status}' "${1}" 2>/dev/null | grep -q 'install ok installed' \
        || DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=600 \
            install -y --no-install-recommends "${1}"
}

# --- The key ------------------------------------------------------------------

need_package wireguard-tools

if [[ ! -e ${key} ]]; then
    # Write to a second file first, so an interrupted run leaves no partial key
    new=$(mktemp "${key}.XXXXXX")
    trap 'rm -f "${new}"' EXIT
    wg genkey >"${new}"
    sync "${new}"
    mv "${new}" "${key}"
    trap - EXIT
fi
chown root:root "${key}"
chmod 0600 "${key}"

# Stop on a damaged key. A new one would not match the other end of the tunnel.
public=$(wg pubkey <"${key}") \
    || { echo "${key} is not a valid key. Nothing changed." >&2; exit 1; }

install -d -m 0755 -o root -g root "$(dirname "${public_key}")"
printf '%s\n' "${public}" >"${public_key}"
chmod 0644 "${public_key}"

# --- Checks before any other change -------------------------------------------

nft -c -f home-ipv6.nft

eth0_state() {
    ip -4 -o addr show dev eth0 | awk '{ print $4 }'
    ip -4 route show default
    cat /proc/sys/net/ipv6/conf/eth0/accept_ra
}
eth0_before=$(eth0_state)

# The parts of the NAS that this script must never disturb
check_nas() {
    local service state
    if grep -qx 1 /proc/sys/net/ipv4/ip_forward /proc/sys/net/ipv4/conf/*/forwarding; then
        echo "IPv4 forwarding is on" >&2
        return 1
    fi
    state=$(ip -6 route show default table main)
    if [[ -n ${state} ]]; then
        echo "the main table has an IPv6 default route: ${state}" >&2
        return 1
    fi
    state=$(eth0_state)
    if [[ ${state} != "${eth0_before}" ]]; then
        printf 'eth0 changed from:\n%s\nto:\n%s\n' "${eth0_before}" "${state}" >&2
        return 1
    fi
    for service in ssh nginx pihole-FTL nfs-server; do
        systemctl is-active --quiet "${service}.service" \
            || { echo "${service} is not active" >&2; return 1; }
    done
}
check_nas || { echo "Only the key files of the NAS changed." >&2; exit 1; }

# --- The steps ----------------------------------------------------------------

# Put the files of a folder in place, and remember the changed ones. A file that
# the backup does not have is new in this version, so a restore deletes it.
changed=" "
install_from() {
    local entry name mode target
    for entry in "${files[@]}"; do
        read -r name mode target <<<"${entry}"
        if [[ ${1} == "${backup}" && ! -e ${1}/${name} ]]; then
            rm -f "${target}"
            continue
        fi
        if ! cmp -s "${1}/${name}" "${target}"; then
            install -D -m "${mode}" -o root -g root "${1}/${name}" "${target}"
            changed+="${name} "
        fi
        chown root:root "${target}"
        chmod "${mode}" "${target}"
    done
}

is_changed() {
    local name
    for name in "$@"; do
        [[ ${changed} != *" ${name} "* ]] || return 0
    done
    return 1
}

vlan_id() { sed -n '/^\[vlan\]/,/^\[/s/^id=//p' "${connection}"; }

# setting <name>: the value of a line of the connection file
setting() { sed -n "s/^${1}=//p" "${connection}"; }

# Compare home6 with its file. The file gives the addresses and routes, because a
# restore puts an older file in place, which can have other ones.
home6_is_right() {
    local link rules addresses number value options table routes
    link=$(ip -d link show home6 2>/dev/null) || return 1
    [[ ${link} == *"vlan protocol 802.1Q id $(vlan_id) "* ]] || return 1
    rules=$(ip -6 rule)
    [[ ${rules} == *"1000:"*"from all iif home6 lookup 367"* ]] || return 1
    [[ ${rules} == *"1001:"*"from 2a03:4000:20:367::1 lookup 367"* ]] || return 1

    addresses=$(ip -6 addr show dev home6)
    for ((number = 1; ; number++)); do
        value=$(setting "address${number}")
        [[ -n ${value} ]] || break
        [[ ${addresses} == *"inet6 ${value} "* ]] || return 1
    done
    ((number > 1)) || return 1

    for ((number = 1; ; number++)); do
        value=$(setting "route${number}")
        [[ -n ${value} ]] || break
        value=${value%%,*}
        [[ ${value} != ::/0 ]] || value=default
        options=$(setting "route${number}_options")
        table=main
        if [[ ${options} =~ table=([0-9]+) ]]; then table=${BASH_REMATCH[1]}; fi
        if [[ ${options} == *type=unreachable* ]]; then
            value="unreachable ${value}"
        else
            value="${value} dev home6"
        fi
        routes=$(ip -6 route show table "${table}" 2>/dev/null) || return 1
        # Each route is at the start of a line
        [[ $'\n'${routes} == *$'\n'"${value} "* ]] || return 1
    done
    ((number > 1))
}

rules_are_loaded() {
    nft list chain inet home_ipv6 forward >/dev/null 2>&1 \
        && [[ $(</proc/sys/net/ipv6/conf/all/forwarding) == 1 ]]
}

# Bring the services in line with the files. A service without a change keeps
# running.
activate() {
    local _
    systemctl daemon-reload
    systemctl enable --quiet "${units[@]}"

    # First of all, because radvd must withdraw the router on the old network
    if is_changed home6.nmconnection radvd.conf radvd-service.conf home-ipv6-watch home-ipv6-watch.service; then
        systemctl stop home-ipv6-watch.service radvd.service
    fi

    # The rules, and only then forwarding. A reload replaces only the rules. The
    # restart also stops the tunnel, the watch and radvd. The steps below start them
    # again. It is also the way back when another program removed the rules, because
    # the unit is still active then.
    if is_changed home-ipv6-firewall.service || ! rules_are_loaded; then
        systemctl restart home-ipv6-firewall.service
    elif is_changed home-ipv6.nft; then
        systemctl reload-or-restart home-ipv6-firewall.service
    else
        systemctl start home-ipv6-firewall.service
    fi

    if is_changed home6.nmconnection || ! home6_is_right; then
        # Load only this file. "connection reload" would also read the one of eth0.
        nmcli connection load "${connection}"
        # NetworkManager cannot change the VLAN of an interface that exists
        if ip link show home6 >/dev/null 2>&1; then nmcli --wait 30 connection down home6 || true; fi
        nmcli --wait 30 connection up home6
        # The routes can come a moment later
        for _ in {1..20}; do
            if home6_is_right; then break; fi
            sleep 0.5
        done
    fi

    if is_changed wg-vps.conf wg-vps-service.conf || [[ $(wg show wg-vps public-key 2>/dev/null) != "${public}" ]]; then
        systemctl restart wg-quick@wg-vps.service
    else
        systemctl start wg-quick@wg-vps.service
    fi

    systemctl start home-ipv6-watch.service
}

ipv6_is_up() {
    local rules unit
    # Not with a pipe: grep -q stops early, and then nft fails with SIGPIPE
    rules=$(nft list chain inet home_ipv6 forward) || return 1
    [[ ${rules} == *"policy drop;"* ]] || { echo "the forward rules do not drop by default" >&2; return 1; }
    [[ $(</proc/sys/net/ipv6/conf/all/forwarding) == 1 ]] || { echo "IPv6 forwarding is off" >&2; return 1; }
    home6_is_right || { echo "home6 is not up with VLAN $(vlan_id) and its addresses and routes" >&2; return 1; }
    # One call for all units would succeed when only one of them is active
    for unit in "${units[@]}"; do
        systemctl is-active --quiet "${unit}" || { echo "${unit} is not active" >&2; return 1; }
    done
}

remove_all() {
    local entry target
    systemctl stop home-ipv6-watch.service radvd.service wg-quick@wg-vps.service home-ipv6-firewall.service
    systemctl disable --quiet "${units[@]}"
    nmcli --wait 30 connection delete home6
    for entry in "${files[@]}"; do
        read -r _ _ target <<<"${entry}"
        rm -f "${target}"
    done
    systemctl daemon-reload
    systemctl reset-failed "${units[@]}" radvd.service
}

rollback() {
    # Finish, also when the SSH connection closes
    trap '' HUP INT TERM PIPE
    trap - EXIT
    set +e
    if [[ ${had_previous} == true ]]; then
        echo "failed, restoring the previous IPv6 router" >&2
        changed=" "
        install_from "${backup}"
        activate
        if ipv6_is_up; then echo "restored" >&2; exit 1; fi
    fi
    echo "failed, removing the IPv6 router. IPv4 does not use it." >&2
    remove_all >/dev/null 2>&1
    exit 1
}

# --- Install ------------------------------------------------------------------

had_previous=false
if [[ -e /etc/systemd/system/home-ipv6-firewall.service ]]; then had_previous=true; fi
rm -rf "${backup}"
install -d -m 0700 -o root -g root "${backup}"
for entry in "${files[@]}"; do
    read -r name _ target <<<"${entry}"
    if [[ -e ${target} ]]; then cp -p "${target}" "${backup}/${name}"; fi
done
trap rollback EXIT

need_package iputils-ping
need_package radvd
# The package enables radvd, but only the watch starts it
systemctl disable --quiet radvd.service 2>/dev/null
radvd --configtest --config="${PWD}/radvd.conf" >/dev/null

install_from "${PWD}"
activate
ipv6_is_up
check_nas

trap - EXIT
if [[ ${changed} == " " ]]; then
    echo "the IPv6 router is active, no file changed"
else
    echo "the IPv6 router is active, changed files:${changed}"
fi
