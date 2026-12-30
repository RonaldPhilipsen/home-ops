#!/usr/bin/env bash
# Put the lines of the file entries into /etc/hosts, between two marker lines.
# The rest of /etc/hosts stays as it is. Also install /etc/resolv.conf.
# OpenTofu runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

target=/etc/hosts
begin="# BEGIN home-ops"
end="# END home-ops"

new=$(mktemp)
trap 'rm -f "${new}"' EXIT

# Everything outside the block, then the block at the end
awk -v b="${begin}" -v e="${end}" '$0==b{skip=1; next} $0==e{skip=0; next} !skip' "${target}" >"${new}"
{
    echo "${begin}"
    cat entries
    echo "${end}"
} >>"${new}"

if ! cmp -s "${new}" "${target}"; then
    cp -p "${target}" "${target}.previous"
    install -m 0644 -o root -g root "${new}" "${target}"
fi

# Each name in the block must now resolve to its address
while read -r address name _; do
    [[ -z ${address} || ${address} == \#* ]] && continue
    got=$(getent hosts "${name}" | awk '{print $1; exit}')
    [[ ${got} == "${address}" ]] || { echo "${name} resolves to '${got}', not ${address}" >&2; exit 1; }
done <entries

# A normal file, not a link. resolvconf and NetworkManager write their servers,
# which include Pi-hole on the NAS itself, only to files in /run.
resolv=/etc/resolv.conf
if [[ -L ${resolv} ]] || ! cmp -s resolv.conf "${resolv}"; then
    if [[ -e ${resolv} ]]; then cp -pL "${resolv}" "${resolv}.previous"; fi
    # A rename replaces the file in one step, and also replaces a link
    install -m 0644 -o root -g root resolv.conf "${resolv}.new"
    mv -T "${resolv}.new" "${resolv}"
    if ! getent ahostsv4 debian.org >/dev/null; then
        if [[ -e ${resolv}.previous ]]; then cp -p "${resolv}.previous" "${resolv}"; fi
        echo "the DNS servers in resolv.conf do not answer, restored the previous file" >&2
        exit 1
    fi
fi

echo "/etc/hosts has the home-ops entries, and /etc/resolv.conf the DNS servers"
