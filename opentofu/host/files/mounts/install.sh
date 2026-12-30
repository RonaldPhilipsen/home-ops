#!/usr/bin/env bash
# Mount the data disk and the shares with nosuid and nodev. Nothing on the NAS
# needs a setuid program or a device file there. The options change nothing for the
# NFS clients. OpenTofu runs this as root. Safe to run again.
# The script changes only the options of these lines in /etc/fstab, because a
# wrong line can stop the boot. All other lines stay as they are. It does not
# unmount anything and restarts no service. If a step fails, it restores the
# previous file and options. The rollback uses the EXIT trap, because set -e in a
# function does not run an ERR trap.
set -euo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }

# /exports/home-assistant is not in this list. It has these options already.
mounts=(/mnt/storage /exports/Media /exports/Photos /exports/Volsync /exports/config /exports/data)
wanted=(nosuid nodev)

fstab=/etc/fstab
new=/etc/fstab.opentofu-new
backup=/var/backups/opentofu-fstab

# has_wanted <options>: succeeds if the options contain all wanted ones
has_wanted() {
    local option
    for option in "${wanted[@]}"; do
        [[ ,${1}, == *",${option},"* ]] || return 1
    done
}

# Only the options of the mount itself, not those of the file system
mount_options() { findmnt -nro VFS-OPTIONS --mountpoint "${1}"; }
all_options() { findmnt -nro OPTIONS --mountpoint "${1}"; }

# With bind, remount changes only this mount and never the file system, so btrfs
# keeps its own options. Without --options-source, mount adds the options in
# /etc/fstab, and "defaults" there turns off options such as ro.
set_options() { mount --options-source disable -o "remount,bind,${2}" "${1}"; }

# sorted <options>: one option on each line, without the wanted ones
sorted() { tr ',' '\n' <<<"${1}" | grep -vxF "$(printf '%s\n' "${wanted[@]}")" | sort; }

# --- Checks before any change -------------------------------------------------

for target in "${mounts[@]}"; do
    # One line, or two if something else is mounted on top
    [[ $(mount_options "${target}" | wc -l) -eq 1 ]] \
        || { echo "${target} is not mounted exactly once. Nothing changed." >&2; exit 1; }
    [[ $(awk -v target="${target}" '$1 !~ /^#/ && $2 == target' "${fstab}" | wc -l) -eq 1 ]] \
        || { echo "${fstab} must have exactly one line for ${target}. Nothing changed." >&2; exit 1; }
done

trap 'rm -f "${new}"' EXIT
rm -f "${new}"
install -m 0644 -o root -g root /dev/null "${new}"
# Add the missing options after the fourth field, and keep the spaces
awk -v mounts="${mounts[*]}" -v wanted="${wanted[*]}" '
    BEGIN {
        count = split(mounts, list, " ")
        for (i = 1; i <= count; i++) ours[list[i]] = 1
        options = split(wanted, option, " ")
    }
    $1 !~ /^#/ && ($2 in ours) && match($0, /^[ \t]*[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+[ \t]+[^ \t]+/) {
        head = substr($0, 1, RLENGTH)
        tail = substr($0, RLENGTH + 1)
        for (i = 1; i <= options; i++)
            if (index("," $4 ",", "," option[i] ",") == 0) head = head "," option[i]
        $0 = head tail
    }
    { print }
' "${fstab}" >"${new}"
for target in "${mounts[@]}"; do
    has_wanted "$(awk -v target="${target}" '$1 !~ /^#/ && $2 == target { print $4 }' "${new}")" \
        || { echo "could not add the options of ${target}. Nothing changed." >&2; exit 1; }
done
findmnt --verify --tab-file "${new}" >&2 \
    || { echo "${fstab} would have an error. Nothing changed." >&2; exit 1; }

# --- The changes --------------------------------------------------------------

# For each changed mount, the options that bring back the previous state
declare -A undo=()
fstab_changed=false

rollback() {
    local status=$? target
    trap - EXIT
    set +e
    rm -f "${new}"
    if [[ ${status} -ne 0 ]]; then
        echo "failed, restoring the previous mount options" >&2
        for target in "${!undo[@]}"; do set_options "${target}" "${undo[${target}]}"; done
        if [[ ${fstab_changed} == true ]]; then
            cp -p "${backup}" "${new}" && sync "${new}" && mv "${new}" "${fstab}"
            systemctl daemon-reload
        fi
    fi
    exit "${status}"
}
trap rollback EXIT

if ! cmp -s "${new}" "${fstab}"; then
    install -d -m 0755 -o root -g root /var/backups
    cp -p "${fstab}" "${backup}"
    sync "${backup}" "${new}"
    fstab_changed=true
    # In one step, so that a power failure leaves the old or the new file
    mv "${new}" "${fstab}"
    sync /etc
fi

# systemd makes its mount units from /etc/fstab. This mounts nothing.
systemctl daemon-reload
for target in "${mounts[@]}"; do
    unit=$(systemd-escape --path --suffix=mount "${target}")
    has_wanted "$(sed -n 's/^Options=//p' "/run/systemd/generator/${unit}")" \
        || { echo "${unit} does not have the options" >&2; exit 1; }
    systemctl is-active --quiet "${unit}" || { echo "${unit} is not active" >&2; exit 1; }
done

# A bind mount keeps its own options, so change each mount
for target in "${mounts[@]}"; do
    before=$(all_options "${target}")
    missing='' undone=''
    for option in "${wanted[@]}"; do
        # The opposite of nosuid is suid, and of nodev it is dev
        [[ ,${before}, == *",${option},"* ]] || { missing+=",${option}"; undone+=",${option#no}"; }
    done
    [[ -n ${missing} ]] || continue
    undo[${target}]=${undone#,}
    set_options "${target}" "${missing#,}"
    has_wanted "$(mount_options "${target}")" || { echo "${target} did not get the options" >&2; exit 1; }
    after=$(all_options "${target}")
    [[ $(sorted "${after}") == "$(sorted "${before}")" ]] \
        || { printf '%s changed from:\n%s\nto:\n%s\n' "${target}" "${before}" "${after}" >&2; exit 1; }
done

echo "the data disk and the shares have the options ${wanted[*]}"
