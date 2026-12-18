#!/usr/bin/env bash
# Put the lines of the file entries into /etc/hosts, between two marker lines.
# The rest of /etc/hosts stays as it is. OpenTofu runs this as root. Safe to run again.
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

echo "/etc/hosts has the home-ops entries"
