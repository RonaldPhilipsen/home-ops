#!/usr/bin/env bash
# Prepare the registry: user, directories and unit. The user tofu installs the
# binary and the configuration. OpenTofu runs this as root. Safe to run again.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

unit=/etc/systemd/system/zot.service
backup=/var/backups/opentofu-zot.service

# Zot reads its storage before it listens, which can take more than a minute
answers() {
    [[ $(curl -sS -o /dev/null -w '%{http_code}' --retry 180 --retry-delay 1 --retry-connrefused \
        http://127.0.0.1:5000/v2/) == 200 ]]
}

id zot &>/dev/null \
    || useradd --system --user-group --no-create-home --home-dir /mnt/storage/zot --shell /usr/sbin/nologin zot
command -v htpasswd >/dev/null || apt-get install -y apache2-utils

# Without the data disk, the registry would fill and wear out the eMMC
mountpoint -q /mnt/storage || { echo "/mnt/storage is not mounted" >&2; exit 1; }
install -d -m 0750 -o zot -g zot /mnt/storage/zot
# After a new installation of the NAS, the user can have another number
[[ -z $(find /mnt/storage/zot ! -user zot -print -quit) ]] || chown -R -h zot:zot /mnt/storage/zot

# tofu owns the files. New files in /etc/zot get the group zot, so Zot can read them.
install -d -m 0755 -o root -g root /opt/zot
install -d -m 0755 -o tofu -g tofu /opt/zot/bin
install -d -m 2750 -o tofu -g zot /etc/zot
# Zot needs the file, even when it is empty. tofu creates it, because root must
# never change a path in a directory that tofu can write.
if [[ ! -e /etc/zot/htpasswd && ! -L /etc/zot/htpasswd ]]; then
    runuser -u tofu -- install -m 0640 /dev/null /etc/zot/htpasswd
fi

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous unit" >&2
    journalctl -u zot.service -n 20 --no-pager >&2
    [[ ! -f ${backup} ]] || install -m 0644 "${backup}" "${unit}"
    systemctl daemon-reload
    systemctl restart zot.service
    if answers; then echo "restored" >&2; else echo "restored, but Zot does NOT answer" >&2; fi
    exit 1
}
[[ ! -f ${unit} ]] || install -m 0644 "${unit}" "${backup}"
trap rollback ERR

install -m 0644 zot.service "${unit}"
systemctl daemon-reload
systemctl enable --quiet zot.service
# After a new installation of the NAS, "services" still has to install the binary
# and the configuration
if [[ -x /opt/zot/bin/zot && -f /etc/zot/config.json ]]; then
    systemctl restart zot.service
    answers
fi

echo "the registry is ready"
