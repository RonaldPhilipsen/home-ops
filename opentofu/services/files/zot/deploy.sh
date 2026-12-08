#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source=../lib.sh
. "$(dirname "$(readlink -f "${0}")")/../lib.sh"

activate() { sudo -n /usr/bin/systemctl restart zot.service; }

# Flux reads this manifest. A new registry does not have it yet.
manifest() {
    http_status --retry 30 --retry-delay 1 --retry-connrefused \
        -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
        http://127.0.0.1:5000/v2/home-ops/manifests/manifests/latest
}
healthy() { [[ $(manifest) == "${expected}" ]]; }

expected=404
[[ ! -d /mnt/storage/zot || ! -x /opt/zot/bin/zot ]] || expected=200

version=$(setting version)
curl -fsSL --retry 3 -o zot "https://github.com/project-zot/zot/releases/download/${version}/zot-linux-$(setting arch)"
echo "$(setting sha256)  zot" | sha256sum --check --quiet
jq '{clientid: "zot", clientsecret: .oidc_client_secret}' "${root}/settings.json" >oidc-credentials.json

begin /opt/zot/bin/zot /etc/zot/config.json /etc/zot/oidc-credentials.json
put 0755 zot /opt/zot/bin/zot
put 0640 oidc-credentials.json /etc/zot/oidc-credentials.json
put 0640 config.json /etc/zot/config.json
activate
healthy
finish
