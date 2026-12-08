#!/usr/bin/env bash
# Install or update the registry. OpenTofu runs this as root.
# Safe to run again: it keeps the credentials and the stored artifacts.
set -Eeuo pipefail

ARCH="${1:?}" ZOT_VERSION="${2:?}" ZOT_SHA256="${3:?}"

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

command -v htpasswd >/dev/null || apt-get install -y apache2-utils

curl -fsSL -o "${tmp}/zot" \
    "https://github.com/project-zot/zot/releases/download/${ZOT_VERSION}/zot-linux-${ARCH}"
echo "${ZOT_SHA256}  ${tmp}/zot" | sha256sum --check --quiet

id zot &>/dev/null \
    || useradd --system --user-group --no-create-home --home-dir /mnt/storage/zot --shell /usr/sbin/nologin zot

# Without the data disk, the registry would fill and wear out the eMMC
mountpoint -q /mnt/storage || { echo "/mnt/storage is not mounted" >&2; exit 1; }
# Earlier versions stored the registry on the eMMC. The rename goes last, so that
# an interrupted copy starts again.
if [[ -d /var/lib/zot && ! -d /mnt/storage/zot ]]; then
    systemctl stop zot.service
    usermod --home /mnt/storage/zot zot
    rm -rf /mnt/storage/zot.tmp
    cp -a /var/lib/zot /mnt/storage/zot.tmp
    mv -T /mnt/storage/zot.tmp /mnt/storage/zot
fi
install -d -m 0750 -o zot -g zot /mnt/storage/zot

install -m 0755 "${tmp}/zot" /usr/local/bin/
install -d -m 0755 /etc/zot
# deploy.sh creates this file from 1Password
install -m 0640 -o root -g zot oidc-credentials.json /etc/zot/oidc-credentials.json
install -m 0644 zot.json /etc/zot/config.json

# Earlier versions published the manifests from the NAS. The timer file goes last,
# so that an interrupted cleanup starts again.
if [[ -f /etc/systemd/system/flux-publish.timer ]]; then
    systemctl disable --now flux-publish.timer
    systemctl stop flux-publish.service
    ! id flux-publisher &>/dev/null || userdel flux-publisher
    ! grep -q '^flux-publisher:' /etc/zot/htpasswd || htpasswd -D /etc/zot/htpasswd flux-publisher
    rm -rf /etc/flux-publisher /var/lib/flux-publisher
    rm -f /usr/local/bin/{flux,flux-publish} /etc/systemd/system/flux-publish.{service,timer}
fi

# Holds the local admin user, if you created one
touch /etc/zot/htpasswd
chown root:zot /etc/zot/htpasswd
chmod 0640 /etc/zot/htpasswd

install -m 0644 zot.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable zot.service
systemctl restart zot.service
# Any HTTP answer means that the registry listens
curl -sS --retry 30 --retry-delay 1 --retry-connrefused -o /dev/null http://127.0.0.1:5000/v2/
# The registry now runs from the data disk
rm -rf /var/lib/zot

install -m 0644 registry.rphilipsen.nl.conf /etc/nginx/sites-available/registry.rphilipsen.nl
ln -sfn ../sites-available/registry.rphilipsen.nl /etc/nginx/sites-enabled/registry.rphilipsen.nl
nginx -t
systemctl reload nginx

# Earlier versions ran the image cache as a second service. The registry downloads
# the images again. The unit file goes last, so that an interrupted cleanup starts again.
if [[ -f /etc/systemd/system/zot-cache.service ]]; then
    systemctl disable --now zot-cache.service
    rm -rf /mnt/storage/zot-cache
    rm -f /etc/zot/cache.json /etc/systemd/system/zot-cache.service
    systemctl daemon-reload
fi

echo "registry is running"
