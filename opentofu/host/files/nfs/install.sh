#!/usr/bin/env bash
# Give the NFSv3 helpers mountd, statd and lockd fixed ports, so that the firewall
# can allow them. The script restarts nothing, because a restart of mountd also
# restarts the NFS server, and all clients then wait for its grace period. The
# ports change at the next start of the NFS server, for example at a reboot.
# OpenTofu runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

conf=/etc/nfs.conf.d/10-home-ops-ports.conf
modprobe=/etc/modprobe.d/lockd-ports.conf

install -d -m 0755 -o root -g root /etc/nfs.conf.d /etc/modprobe.d
install -m 0644 -o root -g root 10-home-ops-ports.conf "${conf}"
install -m 0644 -o root -g root lockd-ports.conf "${modprobe}"

# nfsconf reads the same files as the NFS services
[[ $(nfsconf --get mountd port) == 20048 ]]
[[ $(nfsconf --get statd port) == 32765 ]]
[[ $(nfsconf --get lockd port) == 4045 ]]

# Not with a pipe: grep -q stops early, and then rpcinfo fails with SIGPIPE
registered=$(rpcinfo -p)
if awk '$5 ~ /^(mountd|status|nlockmgr)$/ && $4 !~ /^(20048|32765|4045)$/ { found = 1 } END { exit !found }' <<<"${registered}"; then
    echo "the NFS helpers have fixed ports, but still use other ports until the NFS server starts again"
else
    echo "the NFS helpers use fixed ports"
fi
