#!/usr/bin/env bash
# Copy the files to the host and run install.sh there as root.
set -Eeuo pipefail

: "${SUDO_PASSWORD:?the nas item in 1Password has no password}"

dir=$(ssh "${NAS_HOST}" mktemp -d)
trap 'ssh "${NAS_HOST}" rm -rf "${dir}"' EXIT

tar -C "${FILES}" -cf - . | ssh "${NAS_HOST}" tar -xf - -C "${dir}"
# The password goes through stdin, so it is not in a process list or a file
printf '%s\n' "${SUDO_PASSWORD}" | ssh "${NAS_HOST}" sudo -S -p "''" \
    bash "${dir}/install.sh" "${ARCH}" "${ZOT_VERSION}" "${ZOT_SHA256}" "${FLUX_VERSION}" "${FLUX_SHA256}"
