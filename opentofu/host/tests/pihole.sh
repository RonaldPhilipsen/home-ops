#!/usr/bin/env bash
# Test the module pihole without a NAS and without root, with Pi-hole in a
# container. A tmpfs stands in for the RAID. Needs: podman, and the internet.
# shellcheck disable=SC2016 # The container expands the commands
set -euo pipefail

files=$(readlink -f "$(dirname "$(readlink -f "${0}")")/../files/pihole")
name=nas-pihole-test-$$
trap 'podman rm -f -t 0 "${name}" &>/dev/null || true' EXIT

fail() {
    echo "FAIL: $*" >&2
    exit 1
}
ok() { echo "ok: $*"; }
in_nas() { podman exec "${name}" bash -euo pipefail -c "$1"; }

podman run -d --init --name "${name}" --security-opt label=disable --cap-add NET_ADMIN,NET_RAW,SYS_NICE \
    --tmpfs /mnt/storage:mode=0755,nosuid,nodev -v "${files}:/files:ro" \
    --entrypoint sleep docker.io/pihole/pihole:latest infinity >/dev/null

# The container has no systemd. This stand-in starts and stops Pi-hole. With
# /broken, Pi-hole does not start from the RAID.
podman exec -i "${name}" bash -euc 'cat >/usr/local/bin/systemctl; chmod 755 /usr/local/bin/systemctl
    printf "#!/bin/sh\n" >/usr/local/bin/journalctl; chmod 755 /usr/local/bin/journalctl' <<'STUB'
#!/bin/bash
case "$1" in
stop)
    pkill -x pihole-FTL
    while pgrep -x pihole-FTL >/dev/null; do sleep 0.2; done
    ;;
start)
    if [[ -e /broken && $(pihole-FTL --config files.gravity) == /mnt/* ]]; then exit 1; fi
    setsid pihole-FTL -f >/dev/null 2>&1 </dev/null &
    ;;
esac
exit 0
STUB
in_nas 'mkdir -p /var/log/pihole /etc/systemd/system; chown -R pihole:pihole /etc/pihole /var/log/pihole
    pihole-FTL --config dns.upstreams "[\"9.9.9.9\"]" >/dev/null
    echo "0.0.0.0 blocked.example.com" >/list.txt; chmod 644 /list.txt
    echo "file:///list.txt" >/etc/pihole/adlists.list
    pihole -g >/gravity.log 2>&1 || { tail -20 /gravity.log; exit 1; }
    systemctl start pihole-FTL.service; sleep 2'
sql() { podman exec "${name}" pihole-FTL sqlite3 "$1" "$2"; }
sql /etc/pihole/gravity.db "INSERT INTO \"group\" (name) VALUES ('kids');"

in_nas 'touch /broken; bash /files/install.sh' &>/dev/null && fail "accepted a failed start"
in_nas 'rm /broken; test "$(pihole-FTL --config files.gravity)" = /etc/pihole/gravity.db
    test -s /etc/pihole/gravity.db; test -n "$(dig +short +time=2 @127.0.0.1 example.com A)"'
ok "a failed start brings back the previous setup"

for run in first second; do
    in_nas 'bash /files/install.sh' &>/dev/null || fail "the ${run} run failed"
done
in_nas 'test "$(pihole-FTL --config files.gravity)" = /mnt/storage/pihole/gravity.db
    test "$(pihole-FTL --config files.database)" = /mnt/storage/pihole/pihole-FTL.db
    test ! -e /etc/pihole/gravity.db; test ! -e /etc/pihole/listsCache; test ! -e /etc/pihole/pihole-FTL.db'
[[ $(sql /mnt/storage/pihole/gravity.db "SELECT count(*) FROM \"group\" WHERE name = 'kids';") == 1 ]] || fail "a group is lost"
ok "the script runs twice, moves the databases and keeps the groups"

[[ $(in_nas 'dig +short +time=2 @127.0.0.1 blocked.example.com A') == 0.0.0.0 ]] || fail "Pi-hole does not block"
ok "Pi-hole still blocks"

in_nas 'pihole -g >/gravity.log 2>&1 || { tail -20 /gravity.log; exit 1; }
    test -e /mnt/storage/pihole/listsCache; test ! -e /etc/pihole/gravity.db; test ! -e /etc/pihole/listsCache'
ok "an update of the lists writes only to the RAID"
