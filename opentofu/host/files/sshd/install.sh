#!/usr/bin/env bash
# Limit SSH to keys and to the networks that need it. OpenTofu runs this as root.
# Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

target=/etc/ssh/sshd_config.d/10-home-ops.conf

# Without a key, nobody could log in after this
[[ -s /home/ronald245/.ssh/authorized_keys ]] || { echo "ronald245 has no SSH key" >&2; exit 1; }

rollback() {
    trap - ERR
    echo "failed, the previous SSH configuration stays" >&2
    if [[ -f ${target}.previous ]]; then mv "${target}.previous" "${target}"; else rm -f "${target}"; fi
    exit 1
}

if ! cmp -s sshd.conf "${target}"; then
    if [[ -f ${target} ]]; then cp -p "${target}" "${target}.previous"; fi
    trap rollback ERR
    install -m 0644 -o root -g root sshd.conf "${target}"
    sshd -t
    # Open sessions stay open
    systemctl reload ssh.service
    trap - ERR
    rm -f "${target}.previous"
fi

# Not with a pipe: grep -q stops early, and then sshd fails with SIGPIPE
settings=$(sshd -T)
grep -qx "passwordauthentication no" <<<"${settings}"
systemctl is-active --quiet ssh.service

echo "SSH accepts only keys"
