#!/usr/bin/env bash
# Install /etc/exports, and turn off NFSv3 with its helpers rpcbind and rpc.statd.
# The exports change at once. The script does not restart the NFS server, because
# all clients then wait for its grace period. So NFSv3 and the helpers, if they
# run, stay until the next reboot. After that, only NFSv4 starts. If a step fails,
# the script restores the previous state. OpenTofu runs this as root. Safe to run
# again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

conf=/etc/nfs.conf.d/10-home-ops-nfsv4-only.conf
exports=/etc/exports
backup=/var/backups/opentofu-exports
# The fixed ports of the NFSv3 helpers, from an older version of this module
old_files=(/etc/nfs.conf.d/10-home-ops-ports.conf /etc/modprobe.d/lockd-ports.conf)
# nfs-server.service only wants these units, so it also starts without them
helpers=(rpcbind.service rpcbind.socket rpc-statd.service)

# is-enabled fails for a masked unit
masked() { [[ $(systemctl is-enabled "${1}" 2>/dev/null || true) == masked ]]; }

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

server=$(systemctl is-active nfs-server.service || true)
saved=$(mktemp -d)
trap 'rm -rf "${saved}"' EXIT
for file in "${conf}" "${old_files[@]}"; do
    if [[ -f ${file} ]]; then cp -p "${file}" "${saved}/"; fi
done
new_exports=false
new_masks=()

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous exports and settings" >&2
    if [[ ${new_exports} == true ]]; then
        install -m 0644 -o root -g root "${backup}" "${exports}"
        exportfs -ra
    fi
    local file
    for file in "${conf}" "${old_files[@]}"; do
        if [[ -f ${saved}/${file##*/} ]]; then cp -p "${saved}/${file##*/}" "${file}"; else rm -f "${file}"; fi
    done
    if ((${#new_masks[@]} > 0)); then systemctl unmask --quiet "${new_masks[@]}"; fi
    exit 1
}
trap rollback ERR

if ! cmp -s exports "${exports}"; then
    install -d -m 0755 -o root -g root /var/backups
    # A new NAS has a file with only comments, or none
    if [[ -f ${exports} ]]; then cp -p "${exports}" "${backup}"; else : >"${backup}"; fi
    new_exports=true
    install -m 0644 -o root -g root exports "${exports}"
    load_exports
fi

install -d -m 0755 -o root -g root /etc/nfs.conf.d
install -m 0644 -o root -g root "${conf##*/}" "${conf}"
rm -f "${old_files[@]}"
# nfsconf reads the same files as the NFS services
[[ $(nfsconf --get nfsd vers2) == n && $(nfsconf --get nfsd vers3) == n ]]

# A mask does not stop a unit that runs. The NFS server signs off at rpcbind when
# it stops, so rpcbind stays until the reboot.
for unit in "${helpers[@]}"; do
    if masked "${unit}"; then continue; fi
    new_masks+=("${unit}")
    systemctl mask --quiet "${unit}"
    masked "${unit}"
done
[[ $(systemctl is-active nfs-server.service || true) == "${server}" ]]

trap - ERR
# For example "+3 +4 +4.1 +4.2"
if grep -qwF -- '+3' /proc/fs/nfsd/versions 2>/dev/null; then
    echo "NFSv3 is off from the next start of the NAS. Until then, the NFS server still offers it."
else
    echo "NFSv3 is off"
fi
