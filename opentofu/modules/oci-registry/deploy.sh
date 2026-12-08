#!/usr/bin/env bash
# Copy the files to the host and run install.sh there as root.
set -Eeuo pipefail

: "${SUDO_PASSWORD:?the nas item in 1Password has no password}"
: "${ZOT_OIDC_CLIENT_SECRET:?the zot item in 1Password has no password}"
: "${GITHUB_ACTIONS_PASSWORD:?the zot-github-actions item in 1Password has no password}"

dir=$(ssh "${NAS_HOST}" mktemp -d)
trap 'ssh "${NAS_HOST}" rm -rf "${dir}"' EXIT

tar -C "${FILES}" -cf - . | ssh "${NAS_HOST}" tar -xf - -C "${dir}"
# Only the SSH user and root can read the temporary directory
jq -n '{clientid: "zot", clientsecret: env.ZOT_OIDC_CLIENT_SECRET}' \
    | ssh "${NAS_HOST}" "umask 077; cat > '${dir}/oidc-credentials.json'"
printf '%s\n' "${GITHUB_ACTIONS_PASSWORD}" \
    | ssh "${NAS_HOST}" "umask 077; cat > '${dir}/github-actions-password'"
# The password goes through stdin, so it is not in a process list or a file
printf '%s\n' "${SUDO_PASSWORD}" | ssh "${NAS_HOST}" sudo -S -p "''" \
    bash "${dir}/install.sh" "${ARCH}" "${ZOT_VERSION}" "${ZOT_SHA256}" "${FLUX_VERSION}" "${FLUX_SHA256}"
