#!/usr/bin/env bash
# Test the files of the IPv6 router without a NAS and without root. The network
# exists only in namespaces, and radvd runs in a container, so nothing changes on
# this machine. Needs: nft, ip, ping, unshare, podman, and the internet for the
# package radvd.
set -euo pipefail

self=$(readlink -f "${0}")
files=$(dirname "${self}")/../files/ipv6
files=$(readlink -f "${files}")

fail() {
    echo "FAIL: $*" >&2
    exit 1
}
ok() { echo "ok: $*"; }

# --- The rules, in network namespaces -----------------------------------------

# works <namespace> <address> [ping options]: one answer is enough
works() {
    local from=${1} to=${2}
    shift 2
    ip netns exec "${from}" ping -n -q -c 1 -W 1 "$@" "${to}" >/dev/null 2>&1
}

# reaches_port <namespace> <address>: no program listens on the port, so a refusal
# shows that the packet arrived
reaches_port() {
    local answer
    answer=$(ip netns exec "${1}" timeout 1 bash -c "</dev/tcp/${2}/8080" 2>&1) || true
    [[ ${answer} == *"Connection refused"* ]]
}

# link <interface here> <namespace>: a cable from here to eth0 in the namespace
link() {
    ip link add "${1}" type veth peer name eth0 netns "${2}"
    ip link set "${1}" up
    ip -n "${2}" link set lo up
    ip -n "${2}" link set eth0 up
}

# These paths must be closed with the rules, and open without them. Without the
# second part, a broken test network would look like a good firewall.
closed_paths=(
    "the internet to a device|internet|2a03:4000:20:367::a"
    "the internet to another home network|internet|fd00:20::2"
    "another home network to a device|other|2a03:4000:20:367::a"
    "another home network to the internet|other|2001:db8::2"
    "a device to another home network|device1|fd00:20::2"
    "a device with a wrong source address to the internet|device1|2001:db8::2|-I fd00:bad::a"
    "a device with IPv4 to the NAS|device1|172.16.20.7"
)

test_rules() {
    local name address path what from to options state

    mount -t tmpfs tmpfs /run
    for name in device1 device2 other internet; do ip netns add "${name}"; done
    ip link set lo up

    # home6 is a bridge here, so that two devices are behind one interface
    ip link add home6 type bridge
    ip link set home6 address 02:00:00:00:00:01
    ip link set home6 up
    link port1 device1
    link port2 device2
    ip link set port1 master home6
    ip link set port2 master home6
    link eth0 other
    link wg-vps internet

    sysctl -q -w net.ipv6.conf.all.forwarding=1
    sysctl -q -w net.ipv4.conf.all.rp_filter=0 net.ipv4.conf.home6.rp_filter=0
    ip addr add 2a03:4000:20:367::1/128 dev home6 nodad
    ip addr add fe80::1/64 dev home6 nodad
    ip addr add fe80::1/64 dev eth0 nodad
    ip addr add fe80::1/64 dev wg-vps nodad
    ip addr add 172.16.20.7/23 dev eth0
    ip route add 2a03:4000:20:367::/64 dev home6
    ip route add fd00:bad::/64 dev home6
    ip route add fd00:20::/64 dev eth0
    ip route add 2001:db8::/64 dev wg-vps
    # So that the answer to a device with IPv4 finds its way
    ip route add 172.16.50.0/24 dev home6

    for path in device1=2a03:4000:20:367::a device2=2a03:4000:20:367::b \
        other=fd00:20::2 internet=2001:db8::2; do
        name=${path%%=*} address=${path#*=}
        ip -n "${name}" addr add "${address}/128" dev eth0 nodad
        ip -n "${name}" route add default via fe80::1 dev eth0 src "${address}"
    done
    # A redirect would send device1 straight to device2, past the router
    ip netns exec device1 sysctl -q -w net.ipv6.conf.all.accept_redirects=0 net.ipv6.conf.eth0.accept_redirects=0
    ip -n device1 addr add fd00:bad::a/128 dev eth0 nodad
    ip -n device1 addr add 172.16.50.10/24 dev eth0
    ip -n device1 route add 172.16.20.7/32 dev eth0
    ip -n other addr add 172.16.20.8/23 dev eth0

    for state in open closed; do
        if [[ ${state} == closed ]]; then
            nft -f "${files}/home-ipv6.nft"
            # A second load must replace the table, not add to it
            nft -f "${files}/home-ipv6.nft"
        fi
        for path in "${closed_paths[@]}"; do
            IFS='|' read -r what from to options <<<"${path}"
            # shellcheck disable=SC2086 # the options are separate words
            if works "${from}" "${to}" ${options}; then
                [[ ${state} == open ]] || fail "the rules let through: ${what}"
            else
                [[ ${state} == closed ]] || fail "the test network is broken: ${what}"
            fi
        done
        if reaches_port internet 2a03:4000:20:367::1; then
            [[ ${state} == open ]] || fail "the rules let through: the internet to a TCP port of the NAS"
        else
            [[ ${state} == closed ]] || fail "the test network is broken: the internet to a TCP port of the NAS"
        fi
        works internet 2a03:4000:20:367::1 || fail "the internet cannot ping the NAS (${state})"
        ping -n -q -c 1 -W 1 -I 2a03:4000:20:367::1 2001:db8::2 >/dev/null 2>&1 \
            || fail "the pings of the watch get no answer (${state})"
        works device1 2001:db8::2 || fail "a device cannot reach the internet (${state})"
        works device1 2a03:4000:20:367::b || fail "a device cannot reach another device (${state})"
        works device1 2a03:4000:20:367::1 || fail "a device cannot reach the router (${state})"
        works other 172.16.20.7 || fail "IPv4 on eth0 does not work (${state})"
    done
    ok "devices reach the internet and each other, and all other paths are closed"
}

# --- The watch, with fake programs --------------------------------------------

# watch <rounds> <table> [forwarding]: run the watch for these rounds and print
# what it does. The fake sysctl gives the forwarding, not this machine.
# Each letter is one round: 1 or 2 for the address that answers, 0 for none.
watch() {
    local dir
    dir=$(mktemp -d)
    echo 0 >"${dir}/round"
    cat >"${dir}/ping" <<'FAKE'
#!/usr/bin/env bash
round=$(<"${DIR}/round")
[[ " $* " == *" -I 2a03:4000:20:367::1 "* ]] || { echo "ping without the source address" >>"${DIR}/log"; exit 1; }
case "${ROUNDS:round:1} ${*: -1}" in
    "1 2620:fe::fe" | "2 2001:500:2::c") exit 0 ;;
    *) exit 1 ;;
esac
FAKE
    cat >"${dir}/systemctl" <<'FAKE'
#!/usr/bin/env bash
echo "$(<"${DIR}/round"): $*" >>"${DIR}/log"
FAKE
    cat >"${dir}/nft" <<'FAKE'
#!/usr/bin/env bash
[[ ${TABLE} == loaded ]]
FAKE
    cat >"${dir}/sysctl" <<'FAKE'
#!/usr/bin/env bash
[[ $* == "-n net.ipv6.conf.all.forwarding" ]] || { echo "sysctl $*" >>"${DIR}/log"; exit 1; }
echo "${FORWARDING}"
FAKE
    cat >"${dir}/sleep" <<'FAKE'
#!/usr/bin/env bash
[[ $* == 20 ]] || echo "sleep $*" >>"${DIR}/log"
round=$(($(<"${DIR}/round") + 1))
echo "${round}" >"${DIR}/round"
((round < ${#ROUNDS})) || kill "${PPID}"
FAKE
    chmod +x "${dir}"/{ping,systemctl,nft,sysctl,sleep}
    touch "${dir}/log"
    DIR=${dir} ROUNDS=${1} TABLE=${2} FORWARDING=${3:-1} PATH="${dir}:${PATH}" \
        timeout 20 bash "${files}/home-ipv6-watch" >/dev/null 2>&1 || true
    cat "${dir}/log"
    rm -rf "${dir}"
}

# expect <what> <got> <wanted>
expect() {
    [[ ${2} == "${3}" ]] || fail "${1}
--- got
${2}
--- wanted
${3}"
    ok "${1}"
}

test_watch() {
    local start="start --job-mode=fail radvd.service"
    [[ -e ${files}/home-ipv6-watch ]] || fail "home-ipv6-watch is missing"
    expect "no start before the first answer" "$(watch 00 loaded)" ""
    expect "two failures do not stop radvd" "$(watch 1001001 loaded)" "0: ${start}
3: ${start}
6: ${start}"
    expect "three failures stop radvd, and one answer starts it" "$(watch 10002 loaded)" "0: ${start}
3: stop radvd.service
4: ${start}"
    expect "without the firewall table, all parts stop" "$(watch 1 missing)" \
        "0: stop --no-block home-ipv6-firewall.service"
    expect "without forwarding, all parts stop" "$(watch 1 loaded 0)" \
        "0: stop --no-block home-ipv6-firewall.service"
}

# --- radvd, in a container ----------------------------------------------------

test_radvd() {
    [[ -e ${files}/radvd.conf ]] || fail "radvd.conf is missing"
    podman run --rm -i --cap-add NET_ADMIN,NET_RAW --security-opt label=disable \
        --volume "${files}/radvd.conf:/etc/radvd.conf:ro" \
        docker.io/library/debian:trixie bash -s <<'CONTAINER' || fail "radvd"
set -euo pipefail
{
    apt-get update
    apt-get install -y --no-install-recommends radvd radvdump iproute2
} >/tmp/apt.log 2>&1 || { cat /tmp/apt.log; exit 1; }
radvd --configtest

# radvdump sees at "device" what radvd sends on home6
ip link add home6 type veth peer name device
ip link set device up
ip link set home6 up
sleep 2
radvdump >/tmp/received &
radvd --nodaemon --logmethod stderr >/tmp/radvd.log 2>&1 &
radvd=$!
for _ in {1..50}; do
    grep -q AdvDefaultLifetime /tmp/received && break
    sleep 0.2
done
cp /tmp/received /tmp/first
kill -TERM "${radvd}"
wait "${radvd}" || true
sleep 0.5

for line in 'AdvDefaultLifetime 300;' 'AdvLinkMTU 1420;' 'prefix 2a03:4000:20:367::/64' \
    'AdvOnLink off;' 'AdvAutonomous on;' 'AdvValidLifetime 86400;' 'AdvPreferredLifetime 14400;'; do
    grep -qF "${line}" /tmp/first || { echo "not announced: ${line}"; cat /tmp/first /tmp/radvd.log; exit 1; }
done
if grep -q RDNSS /tmp/first; then echo "announces a DNS server"; exit 1; fi
if grep -q 'AdvDefaultLifetime 0;' /tmp/first; then echo "lifetime 0 before the stop"; exit 1; fi
grep -q 'AdvDefaultLifetime 0;' /tmp/received \
    || { echo "no goodbye after the stop"; cat /tmp/received /tmp/radvd.log; exit 1; }
CONTAINER
    ok "radvd accepts its file, announces the router, and withdraws it when it stops"
}

# ------------------------------------------------------------------------------

case ${1:-all} in
    rules) test_rules ;;
    watch) test_watch ;;
    radvd) test_radvd ;;
    all)
        for tool in nft ip ping unshare podman sysctl timeout; do
            command -v "${tool}" >/dev/null || fail "${tool} is missing on this machine"
        done
        unshare -rnm "${self}" rules &
        pids=("$!")
        for part in watch radvd; do
            "${self}" "${part}" &
            pids+=("$!")
        done
        status=0
        for pid in "${pids[@]}"; do wait "${pid}" || status=1; done
        [[ ${status} == 0 ]] || fail "at least one part failed"
        ok "all parts passed"
        ;;
    *) fail "unknown part: ${1}" ;;
esac
