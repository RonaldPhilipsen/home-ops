#!/usr/bin/env bash
# Run talstomize with the Talos cluster secrets from 1Password.
#
# talstomize reads talos/talsecret.yaml (see talos/talstomize.yaml). This
# script writes that file from the 1Password document "talsecret", runs
# talstomize with all given arguments, and deletes the file on exit.
#
# Usage: scripts/talstomize.sh build talos --output talos/clusterconfig
set -Eeuo pipefail

source "$(dirname "${0}")/lib/common.sh"

export ROOT_DIR="$(git rev-parse --show-toplevel)"
readonly SECRETS_FILE="${ROOT_DIR}/talos/talsecret.yaml"

function main() {
    check_cli op talstomize

    local -r document="talsecret"
    local -r vault="Kubernetes"

    trap 'rm -f "${SECRETS_FILE}"' EXIT

    (umask 077 && op document get "${document}" --vault "${vault}" --out-file "${SECRETS_FILE}" --force >/dev/null) \
        || log error "Failed to read Talos secrets from 1Password" "document=${document}" "vault=${vault}"

    talstomize "${@}"
}

main "$@"
