#!/usr/bin/env bash
# Data source for the drift check: print the checksum of each file and the state
# of each unit as a JSON object. Needs no root.
set -Eeuo pipefail

input=$(cat)
host=$(jq -r .host <<<"${input}")
names=$(jq -r .names <<<"${input}")

ssh "${host}" bash -s -- "${names}" <<'REMOTE' | jq -Rn '[inputs | split("\t") | {(.[0]): .[1]}] | add'
for name in $*; do
    case "${name}" in
        unit:*) value=$(systemctl is-active "${name#unit:}") ;;
        *) value=$(sha256sum "${name}" 2>/dev/null | cut -d' ' -f1) ;;
    esac
    printf '%s\t%s\n' "${name}" "${value:-missing}"
done
REMOTE
