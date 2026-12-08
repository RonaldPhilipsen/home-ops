# shellcheck shell=bash
# Shared by the deployment scripts. They run on the NAS as the user tofu.
set -Eeuo pipefail
exec </dev/null

root=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
service=$(basename "$(dirname "$(readlink -f "${0}")")")
state="/var/lib/tofu/state/${service}"
cd "${root}/${service}"

setting() { jq -er --arg name "${1}" '.[$name]' "${root}/settings.json"; }
http_status() { curl -sS -o /dev/null -w '%{http_code}' --max-time 20 "$@" || true; }

# Only one deployment at a time
mkdir -p "${state}"
exec 9>/var/lib/tofu/state/lock
flock -w 600 9

# Copy only the mode. With the owner too, the files would lose the group of the
# directory, and the service could not read them.
restore() {
    local path
    while read -r path; do
        rm -rf "${path:?}.new"
        if [[ -e ${state}/previous${path} ]]; then
            if [[ -d ${path} ]]; then
                # tofu cannot replace the directory itself
                find "${path}" -mindepth 1 -delete
                cp -R --preserve=mode "${state}/previous${path}/." "${path}/"
            else
                cp --preserve=mode "${state}/previous${path}" "${path}.new"
                mv -f "${path}.new" "${path}"
            fi
        else
            rm -f "${path}"
        fi
    done <"${state}/paths"
}

# begin <path>...: keep the current files. If an earlier deployment stopped
# halfway, for example because the NAS lost power, first go back to its start.
begin() {
    local path
    if [[ -e ${state}/pending ]]; then
        echo "an earlier deployment of ${service} did not finish, restoring its previous files"
        restore
    fi
    rm -rf "${state}/previous" "${state}/pending"
    printf '%s\n' "$@" >"${state}/paths"
    for path in "$@"; do
        [[ ! -e ${path} ]] || { mkdir -p "${state}/previous$(dirname "${path}")"; cp -a "${path}" "${state}/previous${path}"; }
    done
    touch "${state}/pending"
    trap failed ERR
}

# The scripts define activate, which loads the files, and healthy.
failed() {
    trap - ERR
    set +e
    echo "the deployment of ${service} failed, restoring the previous files" >&2
    restore
    activate
    if healthy; then echo "restored" >&2; else echo "restored, but ${service} is NOT healthy" >&2; fi
    rm -f "${state}/pending"
    exit 1
}

finish() {
    trap - ERR
    rm -f "${state}/pending"
    echo "${service} is up to date"
}

# put <mode> <source> <target>: replace a file in one step. The target directory
# sets the group.
put() {
    cp --no-preserve=all "${2}" "${3}.new"
    chmod "${1}" "${3}.new"
    mv -f "${3}.new" "${3}"
}
