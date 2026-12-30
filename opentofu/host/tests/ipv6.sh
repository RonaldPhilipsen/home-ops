#!/usr/bin/env bash
# Test the files of the IPv6 router without a NAS and without root. The network
# exists only in namespaces, and radvd runs in a container, so nothing changes on
# this machine. Needs: nft, ip, ping, unshare, setpriv, python3, podman, and the
# internet for the package radvd.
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

# reaches_port <namespace> <address> [port]: no program listens on the port, so a refusal
# shows that the packet arrived
reaches_port() {
    local answer
    answer=$(ip netns exec "${1}" timeout 1 bash -c "</dev/tcp/${2}/${3:-8080}" 2>&1) || true
    [[ ${answer} == *"Connection refused"* ]]
}

# A server that answers each client with the address that it sees. Arguments: the
# port and the address to listen on.
seen_server='
import socket, sys, threading
here = (sys.argv[2], int(sys.argv[1]))
udp = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM)
udp.bind(here)
def answer_udp():
    while True:
        _, client = udp.recvfrom(100)
        udp.sendto((client[0] + "\n").encode(), client)
threading.Thread(target=answer_udp, daemon=True).start()
tcp = socket.create_server(here, family=socket.AF_INET6)
while True:
    connection, client = tcp.accept()
    connection.sendall((client[0] + "\n").encode())
    connection.close()
'

# seen <namespace> <tcp|udp> <address> [port]: the source address that the server sees.
# head takes a whole UDP packet at once, but read takes only its first byte.
seen() {
    ip netns exec "${1}" timeout 2 bash -c \
        "exec 3<>/dev/${2}/${3}/${4:-7000}; echo >&3; head -n 1 <&3" 2>/dev/null || true
}

# is_seen <what> <namespace> <tcp|udp> <address> <wanted source> [port]
is_seen() {
    local got
    got=$(seen "${2}" "${3}" "${4}" "${6:-7000}")
    [[ ${got} == "${5}" ]] || fail "${1} (${3}): the other side sees '${got}', not ${5}"
}

# Send one TCP packet with these flags and this source, also a source that the
# device does not have (option 78 is IPV6_FREEBIND). The kernel fills in the checksum.
send_packet='
import socket, struct, sys
raw = socket.socket(socket.AF_INET6, socket.SOCK_RAW, socket.IPPROTO_TCP)
raw.setsockopt(socket.IPPROTO_IPV6, 78, 1)
raw.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_CHECKSUM, 16)
raw.bind((sys.argv[2], 0))
raw.sendto(struct.pack("!HHIIBBHHH", int(sys.argv[3]), 7999, 1, 1, 5 << 4, int(sys.argv[1]), 1000, 0, 0), ("2001:db8::2", 0))
'
port=20000

# leaves <flags> <source>: a packet from device1 arrives on the internet
leaves() {
    port=$((port + 1))
    ip netns exec internet nft reset counter ip6 count single >/dev/null
    ip netns exec device1 python3 -c "${send_packet}" "${1}" "${2}" "${port}"
    sleep 0.2
    [[ $(ip netns exec internet nft list counter ip6 count single) != *"packets 0 "* ]]
}

# These packets must not leave. A ping cannot show this, because no answer comes
# back to the device. Name, TCP flags, source.
closed_packets=(
    "a stray RST|4|fddb:f9d5:b4a7:1::a"
    "a stray SYN and ACK|18|fddb:f9d5:b4a7:1::a"
    "a SYN with FIN|3|fddb:f9d5:b4a7:1::a"
    "a packet with the private address of the NAS|2|fddb:f9d5:b4a7:1::1"
)

# The addresses, routes and rules of the NAS come from the real file, so that a
# mistake there fails the test
connection=${files}/home6.nmconnection
setting() { sed -n "s/^${1}=//p" "${connection}"; }

configure_home6() {
    local number value options destination metric table
    for ((number = 1; ; number++)); do
        value=$(setting "address${number}")
        [[ -n ${value} ]] || break
        ip addr add "${value}" dev home6 nodad
    done
    for ((number = 1; ; number++)); do
        value=$(setting "route${number}")
        [[ -n ${value} ]] || break
        options=$(setting "route${number}_options")
        IFS=, read -r destination _ metric <<<"${value}"
        table=main
        if [[ ${options} =~ table=([0-9]+) ]]; then table=${BASH_REMATCH[1]}; fi
        if [[ ${options} == *type=unreachable* ]]; then
            ip -6 route add unreachable "${destination}" metric "${metric:-1024}" table "${table}"
        else
            ip -6 route add "${destination}" dev home6 metric "${metric:-1024}" table "${table}"
        fi
    done
    for ((number = 1; ; number++)); do
        value=$(setting "routing-rule${number}")
        [[ -n ${value} ]] || break
        # shellcheck disable=SC2086 # NetworkManager uses the words of "ip rule"
        ip -6 rule add ${value}
    done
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
    "the internet to the private address of a device|internet|fddb:f9d5:b4a7:1::a"
    "the internet to the public address of a device|internet|2a03:4000:20:367::a"
    "the internet to another home network|internet|fd00:20::2"
    "another home network to a device|other|fddb:f9d5:b4a7:1::a"
    "another home network to the internet|other|2001:db8::2"
    "a device to another home network|device1|fd00:20::2"
    "a device with a wrong source address to the internet|device1|2001:db8::2|-I fd00:bad::a"
    "a device with a public source address to the internet|device1|2001:db8::2|-I 2a03:4000:20:367::a"
    "a device with a public source address to a device|device1|fddb:f9d5:b4a7:1::b|-I 2a03:4000:20:367::a"
    "a device with a public cluster address to the internet|device1|2001:db8::2|-I 2a03:4000:20:367::20:a"
    "a device with a private address that becomes a cluster address|device1|2001:db8::2|-I fddb:f9d5:b4a7:1::20:a"
    "a device with IPv4 to the NAS|device1|172.16.20.7"
    "a device with IPv4 to the VPS|device1|10.255.255.1"
    "another home network with IPv4 to the VPS|other|10.255.255.1"
    "the VPS with IPv4 to the NAS|internet|10.255.255.2"
)

# ssh_as <user ID> <address>: open or closed. A server listens on port 22, because
# a refusal of the rules looks like a closed port.
ssh_as() {
    if setpriv --reuid "${1}" --regid "${1}" --clear-groups \
        timeout 2 bash -c "exec 3<>/dev/tcp/${2}/22" 2>/dev/null; then echo open; else echo closed; fi
}

test_rules() {
    local name address path what from to options state table answer flags user

    mount -t tmpfs tmpfs /run
    # The rules name this user, and it does not exist on each machine
    { grep -v '^ronald245:' /etc/passwd || true; echo "ronald245:x:1001:1001::/:/bin/sh"; } >/run/passwd
    mount --bind /run/passwd /etc/passwd
    for name in device1 device2 other internet cluster; do ip netns add "${name}"; done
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
    link pods cluster

    sysctl -q -w net.ipv6.conf.all.forwarding=1
    sysctl -q -w net.ipv4.conf.all.rp_filter=0 net.ipv4.conf.home6.rp_filter=0
    configure_home6
    ip addr add fe80::1/64 dev home6 nodad
    ip addr add fe80::1/64 dev pods nodad
    ip addr add fe80::1/64 dev eth0 nodad
    ip addr add fe80::1/64 dev wg-vps nodad
    ip addr add 172.16.20.7/23 dev eth0
    # IPv4 of the tunnel. The NAS does not forward IPv4. It does here, so that only
    # the rules can close the paths.
    ip addr add "$(sed -n 's/^Address = //p' "${files}/wg-vps.conf")" dev wg-vps
    ip -n internet addr add 10.255.255.1/30 dev eth0
    ip -n internet route add 172.16.0.0/16 via 10.255.255.2
    sysctl -q -w net.ipv4.ip_forward=1

    # The tunnel here is a cable, so the route also needs the address of the other end
    grep -qx 'PostUp = ip -6 route add default dev %i table 367' "${files}/wg-vps.conf" \
        || fail "wg-vps.conf does not have the default route that this test uses"
    ip route add default via 2001:db8::2 dev wg-vps onlink table 367

    # The NAS does not have these routes. With them, only the rules can close the
    # forbidden paths.
    for table in main 367; do
        ip route add fd00:bad::/64 dev home6 table "${table}"
        ip route add 2a03:4000:20:367::a/128 dev home6 table "${table}"
        ip route add 2a03:4000:20:367::20:a/128 dev home6 table "${table}"
        ip route add fd00:20::/64 dev eth0 table "${table}"
    done
    ip -6 rule add priority 1003 iif eth0 table 367

    # A stand-in for the cluster, which will have public addresses
    ip -6 rule add priority 1002 iif pods table 367
    ip route add 2a03:4000:20:367::20:0/112 dev pods
    ip route add 2a03:4000:20:367::20:0/112 dev pods table 367

    # So that the answer to a device with IPv4 finds its way
    ip route add 172.16.50.0/24 dev home6

    for path in device1=fddb:f9d5:b4a7:1::a device2=fddb:f9d5:b4a7:1::b \
        cluster=2a03:4000:20:367::20:5 other=fd00:20::2 internet=2001:db8::2; do
        name=${path%%=*} address=${path#*=}
        ip -n "${name}" addr add "${address}/128" dev eth0 nodad
        ip -n "${name}" route add default via fe80::1 dev eth0 src "${address}"
    done
    # A redirect would send device1 straight to device2, past the router. device2
    # accepts redirects, as many real devices do, so its answers go straight to
    # device1. The rules must also let such half connections through.
    ip netns exec device1 sysctl -q -w net.ipv6.conf.all.accept_redirects=0 net.ipv6.conf.eth0.accept_redirects=0
    for address in fd00:bad::a 2a03:4000:20:367::a 2a03:4000:20:367::20:a fddb:f9d5:b4a7:1::20:a; do
        ip -n device1 addr add "${address}/128" dev eth0 nodad
    done
    ip -n device1 addr add 172.16.50.10/24 dev eth0
    ip -n device1 route add 172.16.20.7/32 dev eth0
    ip -n device1 route add 10.255.255.1/32 via 172.16.20.7
    ip -n other addr add 172.16.20.8/23 dev eth0
    ip -n other route add 10.255.255.1/32 via 172.16.20.7

    # WireGuard has no neighbor discovery, and the rules drop it on wg-vps
    ip link set wg-vps address 02:00:00:00:00:02
    ip -n internet link set eth0 address 02:00:00:00:00:03
    ip neigh replace 2001:db8::2 lladdr 02:00:00:00:00:03 nud permanent dev wg-vps
    ip -n internet neigh replace fe80::1 lladdr 02:00:00:00:00:02 nud permanent dev eth0

    # Behind the internet is a link that takes only small packets. The internet also
    # sends packets for the block back, as the VPS does, and counts them.
    ip netns exec internet sysctl -q -w net.ipv6.conf.all.forwarding=1
    ip -n internet link add small type dummy
    ip -n internet link set small mtu 1300 up
    ip -n internet route add 2001:db8:1::/64 dev small
    ip netns exec internet nft -f - <<'NFT'
table ip6 count {
    counter single { }
    chain prerouting {
        type filter hook prerouting priority raw;
        ip6 daddr 2a03:4000:20:367::dead counter
        tcp dport 7999 counter name single
    }
}
NFT
    # DNS servers on the internet, and Pi-hole on the NAS. The internet sees the
    # public address of a device and Pi-hole the private one, so the answer shows
    # which of them got the question.
    ip netns exec internet python3 -c "${seen_server}" 53 :: &
    ip netns exec internet python3 -c "${seen_server}" 853 :: &
    python3 -c "${seen_server}" 53 fddb:f9d5:b4a7:1::1 &
    for name in internet device2; do
        ip netns exec "${name}" python3 -c "${seen_server}" 7000 :: &
    done
    ip netns exec internet python3 -c 'import socket
server = socket.create_server(("10.255.255.1", 22))
while True: server.accept()[0].close()' &
    # shellcheck disable=SC2064 # the numbers of the servers are known now
    trap "kill $(jobs -p | xargs)" EXIT
    local number
    for path in "internet ::1 7000" "device2 ::1 7000" "internet ::1 53" "internet ::1 853" \
        "device1 fddb:f9d5:b4a7:1::1 53"; do
        read -r from to number <<<"${path}"
        for _ in {1..50}; do
            [[ -z $(seen "${from}" tcp "${to}" "${number}") ]] || break
            sleep 0.1
        done
    done

    for path in tcp udp; do
        is_seen "encrypted DNS without the rules" device1 "${path}" 2001:db8::2 fddb:f9d5:b4a7:1::a 853
    done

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
        for path in "${closed_packets[@]}"; do
            IFS='|' read -r what flags from <<<"${path}"
            if leaves "${flags}" "${from}"; then
                [[ ${state} == open ]] || fail "the rules let through: ${what}"
            else
                [[ ${state} == closed ]] || fail "the test network is broken: ${what}"
            fi
        done
        leaves 2 fddb:f9d5:b4a7:1::a || fail "a normal first packet does not leave (${state})"
        if reaches_port internet 2a03:4000:20:367::1; then
            [[ ${state} == open ]] || fail "the rules let through: the internet to a TCP port of the NAS"
        else
            [[ ${state} == closed ]] || fail "the test network is broken: the internet to a TCP port of the NAS"
        fi
        works internet 2a03:4000:20:367::1 || fail "the internet cannot ping the NAS (${state})"
        ping -n -q -c 1 -W 1 -I 2a03:4000:20:367::1 2001:db8::2 >/dev/null 2>&1 \
            || fail "the pings of the watch get no answer (${state})"
        works device1 2001:db8::2 || fail "a device cannot reach the internet (${state})"
        works device1 fddb:f9d5:b4a7:1::b || fail "a device cannot reach another device (${state})"
        works device1 fddb:f9d5:b4a7:1::1 || fail "a device cannot reach the router (${state})"
        works device1 2a03:4000:20:367::1 || fail "a device cannot reach the public address of the router (${state})"
        works other 172.16.20.7 || fail "IPv4 on eth0 does not work (${state})"
        ping -n -q -c 1 -W 1 10.255.255.1 >/dev/null 2>&1 || fail "the NAS cannot ping the VPS (${state})"
        [[ $(ssh_as 1001 10.255.255.1) == open ]] || fail "ronald245 cannot reach SSH on the VPS (${state})"
        # 0 is root, and 991 is a user such as tofu
        for user in 0 991; do
            [[ $(ssh_as "${user}" 10.255.255.1) == "${state}" ]] \
                || fail "SSH from the user ${user} on the NAS to the VPS is not ${state}"
        done
    done
    ok "devices reach the internet and each other, and all other paths are closed"
    ok "only ronald245 on the NAS reaches SSH on the VPS through the tunnel"

    for path in tcp udp; do
        is_seen "device1 to the internet" device1 "${path}" 2001:db8::2 2a03:4000:20:367::a
        is_seen "device2 to the internet" device2 "${path}" 2001:db8::2 2a03:4000:20:367::b
        is_seen "device to device" device1 "${path}" fddb:f9d5:b4a7:1::b fddb:f9d5:b4a7:1::a
    done
    ok "the internet sees the public address of each device, and devices see the private one"

    # Also with the firewall of the NAS itself, which must let Pi-hole answer
    nft -f "${files}/../firewall/nas-firewall.nft"
    for path in tcp udp; do
        for to in fddb:f9d5:b4a7:1::1 2001:db8::2; do
            is_seen "DNS from a device to ${to}" device1 "${path}" "${to}" fddb:f9d5:b4a7:1::a 53
        done
        is_seen "encrypted DNS from a device" device1 "${path}" 2001:db8::2 "" 853
        is_seen "DNS from a device to a device" device1 "${path}" fddb:f9d5:b4a7:1::b "" 53
        # The internet cannot use Pi-hole, not even with a route to its address
        is_seen "DNS from the internet to the public address" internet "${path}" 2a03:4000:20:367::1 "" 53
        is_seen "DNS from the internet to Pi-hole" internet "${path}" fddb:f9d5:b4a7:1::1 "" 53
        is_seen "DNS from another home network" other "${path}" fddb:f9d5:b4a7:1::1 "" 53
    done
    reaches_port device1 2001:db8::2 853 || fail "the rules do not refuse encrypted DNS at once"
    if reaches_port device1 fddb:f9d5:b4a7:1::1; then fail "a device reaches another port of the NAS"; fi
    nft delete table inet nas_firewall
    ok "DNS of the devices goes to Pi-hole, and only devices can use it"

    answer=$(ip netns exec device1 ping -n -c 1 -W 1 -M "do" -s 1352 2001:db8:1::5 2>&1) || true
    [[ ${answer} == *"Packet too big: mtu=1300"* || ${answer} == *"mtu: 1300"* ]] \
        || fail "a device gets no packet-too-big: ${answer}"
    ok "an ICMPv6 error for a translated connection reaches the device"

    # An address of the block that nobody uses. The router limits its ICMPv6 errors,
    # so the first ping can get no answer.
    answer=$(ip netns exec device1 ping -n -c 3 -i 0.5 -W 1 2a03:4000:20:367::dead 2>&1) || true
    [[ ${answer} == *"From fddb:f9d5:b4a7:1::1 "*"Destination unreachable"* ]] \
        || fail "the router does not refuse an unused public address: ${answer}"
    ip netns exec internet nft list chain ip6 count prerouting | grep -q 'dead counter packets 0 ' \
        || fail "a packet to an unused public address leaves through the tunnel"
    ip route del unreachable 2a03:4000:20:367::/64 metric 4096 table 367
    works device1 2a03:4000:20:367::dead || true
    if ip netns exec internet nft list chain ip6 count prerouting | grep -q 'dead counter packets 0 '; then
        fail "the test network is broken: the counter does not count"
    fi
    ok "a packet to an unused public address stays at home"

    is_seen "the cluster without its own rule" cluster tcp 2001:db8::2 ""
    nft add rule inet home_ipv6 forward iifname "pods" oifname "wg-vps" ip6 saddr 2a03:4000:20:367::20:0/112 accept
    for path in tcp udp; do
        is_seen "the cluster to the internet" cluster "${path}" 2001:db8::2 2a03:4000:20:367::20:5
    done
    ok "public addresses from another interface stay as they are"

    # Without the tunnel, and with a default route in the main table
    ip route del default via 2001:db8::2 dev wg-vps table 367
    ip route add default via fd00:20::2 dev eth0
    answer=$(ip -6 route get 2001:db8::2 from fddb:f9d5:b4a7:1::a iif home6 2>&1) || true
    [[ ${answer} == *"No route to host"* || ${answer} == *unreachable* ]] \
        || fail "without the tunnel, packets from home take another way: ${answer}"
    ok "without the tunnel, packets from home go nowhere"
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

for line in 'AdvDefaultLifetime 300;' 'AdvLinkMTU 1420;' 'prefix fddb:f9d5:b4a7:1::/64' \
    'AdvOnLink off;' 'AdvAutonomous on;' 'AdvValidLifetime 86400;' 'AdvPreferredLifetime 14400;' \
    'RDNSS fddb:f9d5:b4a7:1::1' 'AdvRDNSSLifetime 300;'; do
    grep -qF "${line}" /tmp/first || { echo "not announced: ${line}"; cat /tmp/first /tmp/radvd.log; exit 1; }
done
if grep -q 'AdvDefaultLifetime 0;' /tmp/first; then echo "lifetime 0 before the stop"; exit 1; fi
grep -q 'AdvDefaultLifetime 0;' /tmp/received \
    || { echo "no goodbye after the stop"; cat /tmp/received /tmp/radvd.log; exit 1; }
grep -q 'AdvRDNSSLifetime 0;' /tmp/received \
    || { echo "the DNS server stays after the stop"; cat /tmp/received /tmp/radvd.log; exit 1; }
CONTAINER
    ok "radvd accepts its file, announces the router, and withdraws it when it stops"
}

# ------------------------------------------------------------------------------

case ${1:-all} in
    rules) test_rules ;;
    watch) test_watch ;;
    radvd) test_radvd ;;
    all)
        for tool in nft ip ping unshare setpriv python3 podman sysctl timeout; do
            command -v "${tool}" >/dev/null || fail "${tool} is missing on this machine"
        done
        # --map-auto: the rules look at the user, so the test needs more than one
        unshare --map-root-user --map-auto -nm "${self}" rules &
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
