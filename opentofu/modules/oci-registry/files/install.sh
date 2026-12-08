#!/usr/bin/env bash
# Install or update the registry and the publisher. OpenTofu runs this as root.
# Safe to run again: it keeps the credentials and the stored artifacts.
set -Eeuo pipefail

ARCH="${1:?}" ZOT_VERSION="${2:?}" ZOT_SHA256="${3:?}" FLUX_VERSION="${4:?}" FLUX_SHA256="${5:?}"

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

command -v htpasswd >/dev/null || apt-get install -y apache2-utils

curl -fsSL -o "${tmp}/zot" \
    "https://github.com/project-zot/zot/releases/download/v${ZOT_VERSION}/zot-linux-${ARCH}"
echo "${ZOT_SHA256}  ${tmp}/zot" | sha256sum --check --quiet
curl -fsSL -o "${tmp}/flux.tar.gz" \
    "https://github.com/fluxcd/flux2/releases/download/v${FLUX_VERSION}/flux_${FLUX_VERSION}_linux_${ARCH}.tar.gz"
echo "${FLUX_SHA256}  ${tmp}/flux.tar.gz" | sha256sum --check --quiet
tar -xzf "${tmp}/flux.tar.gz" -C "${tmp}" flux

for user in zot flux-publisher; do
    id "${user}" &>/dev/null \
        || useradd --system --user-group --no-create-home --home-dir "/var/lib/${user}" --shell /usr/sbin/nologin "${user}"
done

install -m 0755 "${tmp}/zot" "${tmp}/flux" /usr/local/bin/
install -m 0755 flux-publish.sh /usr/local/bin/flux-publish
install -d -m 0755 /etc/zot
install -d -m 0750 -o root -g flux-publisher /etc/flux-publisher
# deploy.sh creates this file from 1Password
install -m 0640 -o root -g zot oidc-credentials.json /etc/zot/oidc-credentials.json
install -m 0644 zot.json /etc/zot/config.json

# The publisher password exists only on the NAS
if [[ ! -f /etc/flux-publisher/config.json ]]; then
    password=$(openssl rand -hex 32)
    touch /etc/zot/htpasswd
    htpasswd -iB /etc/zot/htpasswd flux-publisher <<<"${password}"
    auth=$(printf 'flux-publisher:%s' "${password}" | base64 -w0)
    (umask 077; printf '{"auths":{"127.0.0.1:5000":{"auth":"%s"}}}\n' "${auth}" > "${tmp}/docker.json")
    install -m 0640 -o root -g flux-publisher "${tmp}/docker.json" /etc/flux-publisher/config.json
fi
# deploy.sh creates this file from 1Password. GitHub has the same password.
htpasswd -iB /etc/zot/htpasswd github-actions < github-actions-password
chown root:zot /etc/zot/htpasswd
chmod 0640 /etc/zot/htpasswd

install -m 0644 zot.service flux-publish.service flux-publish.timer /etc/systemd/system/
systemctl daemon-reload
systemctl enable zot.service
systemctl restart zot.service
# Any HTTP answer means that the registry listens
curl -sS --retry 30 --retry-delay 1 --retry-connrefused -o /dev/null http://127.0.0.1:5000/v2/

install -m 0644 registry.rphilipsen.nl.conf /etc/nginx/sites-available/registry.rphilipsen.nl
ln -sfn ../sites-available/registry.rphilipsen.nl /etc/nginx/sites-enabled/registry.rphilipsen.nl
nginx -t
systemctl reload nginx

systemctl start flux-publish.service
systemctl enable --now flux-publish.timer
echo "registry is running, main is published"
