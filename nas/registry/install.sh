#!/usr/bin/env bash
# Install or update the registry and the publisher on the NAS. Run as root.
# Safe to run again: it keeps the credentials and the stored artifacts.
set -Eeuo pipefail

ZOT_VERSION="2.1.24"
ZOT_SHA256="274b2999fe584d44a8bd004ad60450141d07edbe8763dd840e5daa17dc5776e4"
FLUX_VERSION="2.10.1"
FLUX_SHA256="da18ddb25c9614405d9e2f13ad014fd660bfcbe7218674cabf9325db73f811e2"

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
[[ $(uname -m) == aarch64 ]] || { echo "the pinned binaries are for arm64" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT

command -v htpasswd >/dev/null || apt-get install -y apache2-utils

curl -fsSL -o "${tmp}/zot" \
    "https://github.com/project-zot/zot/releases/download/v${ZOT_VERSION}/zot-linux-arm64"
echo "${ZOT_SHA256}  ${tmp}/zot" | sha256sum --check --quiet
curl -fsSL -o "${tmp}/flux.tar.gz" \
    "https://github.com/fluxcd/flux2/releases/download/v${FLUX_VERSION}/flux_${FLUX_VERSION}_linux_arm64.tar.gz"
echo "${FLUX_SHA256}  ${tmp}/flux.tar.gz" | sha256sum --check --quiet
tar -xzf "${tmp}/flux.tar.gz" -C "${tmp}" flux

for user in zot flux-publisher; do
    id "${user}" &>/dev/null \
        || useradd --system --user-group --no-create-home --home-dir "/var/lib/${user}" --shell /usr/sbin/nologin "${user}"
done

install -m 0755 "${tmp}/zot" "${tmp}/flux" /usr/local/bin/
install -m 0755 flux-publish.sh /usr/local/bin/flux-publish
install -d -m 0750 -o root -g zot /etc/zot
install -d -m 0750 -o root -g flux-publisher /etc/flux-publisher
install -m 0640 -o root -g zot zot.json /etc/zot/config.json

# The publisher password exists only on the NAS
if [[ ! -f /etc/flux-publisher/config.json ]]; then
    password=$(openssl rand -hex 32)
    touch /etc/zot/htpasswd
    htpasswd -iB /etc/zot/htpasswd flux-publisher <<<"${password}"
    auth=$(printf 'flux-publisher:%s' "${password}" | base64 -w0)
    (umask 077; printf '{"auths":{"127.0.0.1:5000":{"auth":"%s"}}}\n' "${auth}" > "${tmp}/docker.json")
    install -m 0640 -o root -g flux-publisher "${tmp}/docker.json" /etc/flux-publisher/config.json
fi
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
