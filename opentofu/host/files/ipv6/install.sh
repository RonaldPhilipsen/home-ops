#!/usr/bin/env bash
# Make the WireGuard key of the NAS for the IPv6 tunnel. The private key never
# leaves the NAS. The public key goes to a file that each user can read.
# OpenTofu runs this as root. Safe to run again, and it keeps an existing key.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }

key=/etc/wireguard/wg-vps.key
public_key=/var/lib/home-ipv6/nas.pub

dpkg-query -W -f '${Status}' wireguard-tools 2>/dev/null | grep -q 'install ok installed' \
    || DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends wireguard-tools

if [[ ! -e ${key} ]]; then
    umask 077
    # Write to a second file first, so an interrupted run leaves no partial key
    new=$(mktemp "${key}.XXXXXX")
    trap 'rm -f "${new}"' EXIT
    wg genkey >"${new}"
    mv "${new}" "${key}"
fi

# Stop on a damaged key. A new one would not match the other end of the tunnel.
public=$(wg pubkey <"${key}") \
    || { echo "${key} is not a valid key. Nothing changed." >&2; exit 1; }

install -d -m 0755 -o root -g root "$(dirname "${public_key}")"
printf '%s\n' "${public}" >"${public_key}"
chmod 0644 "${public_key}"

echo "the public key of the NAS is in ${public_key}"
