#!/usr/bin/env bash
# Install /etc/exports, and give the NFSv3 helpers mountd, statd and lockd fixed
# ports, so that the firewall can allow them. The script restarts nothing, because a
# restart of mountd also restarts the NFS server, and all clients then wait for its
# grace period. The exports change at once. The ports change at the next start of
# the NFS server, for example at a reboot. If the new exports do not load, the
# script restores the previous ones. OpenTofu runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

conf=/etc/nfs.conf.d/10-home-ops-ports.conf
modprobe=/etc/modprobe.d/lockd-ports.conf
exports=/etc/exports
backup=/var/backups/opentofu-exports

install -d -m 0755 -o root -g root /etc/nfs.conf.d /etc/modprobe.d
install -m 0644 -o root -g root 10-home-ops-ports.conf "${conf}"
install -m 0644 -o root -g root lockd-ports.conf "${modprobe}"

# nfsconf reads the same files as the NFS services
[[ $(nfsconf --get mountd port) == 20048 ]]
[[ $(nfsconf --get statd port) == 32765 ]]
[[ $(nfsconf --get lockd port) == 4045 ]]

# clients: "<folder> <client>" for each export in the standard input
clients() {
    awk '$1 ~ /^\// { for (i = 2; i <= NF; i++) { sub(/\(.*/, "", $i); print $1, $i } }' | sort
}

# exportfs only warns about some mistakes, so also compare the result with the file
load_exports() {
    local active
    exportfs -ra || return 1
    active=$(exportfs -s) || return 1
    [[ $(clients <<<"${active}") == "$(clients <"${exports}")" ]]
}

# Without its folder, an export gives errors to its clients
while read -r folder _; do
    [[ -d ${folder} ]] || { echo "${folder} does not exist. The exports did not change." >&2; exit 1; }
done < <(grep '^/' exports)

# The file names the user of the Home Assistant backups by its number
backup_user=$(sed -n 's/.*[(,]anonuid=\([0-9]*\).*/\1/p' exports)
[[ $(id -u ha-backup) == "${backup_user}" ]] \
    || { echo "the user ha-backup does not have the number ${backup_user}. The exports did not change." >&2; exit 1; }

if ! cmp -s exports "${exports}"; then
    install -d -m 0755 -o root -g root /var/backups
    # A new NAS has a file with only comments, or none
    if [[ -f ${exports} ]]; then cp -p "${exports}" "${backup}"; else : >"${backup}"; fi
    install -m 0644 -o root -g root exports "${exports}"
    if ! load_exports; then
        echo "the exports did not load, restoring the previous ones" >&2
        install -m 0644 -o root -g root "${backup}" "${exports}"
        exportfs -ra || true
        exit 1
    fi
fi

# Not with a pipe: grep -q stops early, and then rpcinfo fails with SIGPIPE
registered=$(rpcinfo -p)
if awk '$5 ~ /^(mountd|status|nlockmgr)$/ && $4 !~ /^(20048|32765|4045)$/ { found = 1 } END { exit !found }' <<<"${registered}"; then
    echo "the NFS helpers have fixed ports, but still use other ports until the NFS server starts again"
else
    echo "the NFS helpers use fixed ports"
fi
