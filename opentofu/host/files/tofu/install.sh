#!/usr/bin/env bash
# Create the user that OpenTofu in the cluster logs in as. OpenTofu runs this as
# root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

visudo -cqf sudoers

home=/var/lib/tofu
id tofu &>/dev/null \
    || useradd --system --user-group --no-create-home --home-dir "${home}" --shell /bin/bash tofu

# Root owns the home directory and the key, so tofu cannot allow other keys.
# The deployment scripts keep the previous files in the state directory.
install -d -m 0755 -o root -g root "${home}" "${home}/.ssh"
install -m 0644 -o root -g root authorized_keys "${home}/.ssh/authorized_keys"
install -d -m 0700 -o tofu -g tofu "${home}/state"
install -m 0440 -o root -g root sudoers /etc/sudoers.d/tofu

echo "the user tofu is ready"
