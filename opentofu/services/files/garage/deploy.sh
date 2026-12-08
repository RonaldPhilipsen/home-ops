#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source=../lib.sh
. "$(dirname "$(readlink -f "${0}")")/../lib.sh"

activate() { sudo -n /usr/bin/systemctl restart garage.service; }

# Garage says "fully operational" only if all three nodes are up
operational() { curl -sS --max-time 5 http://127.0.0.1:3903/health 2>/dev/null | grep -q 'fully operational'; }
healthy() {
    local _
    for _ in {1..60}; do
        # The first installation cannot wait for the pods. If the cluster is new too,
        # they start only after Flux can read the registry behind nginx.
        if [[ -z ${installed} && $(http_status http://127.0.0.1:3903/health 2>/dev/null) != 000 ]]; then return 0; fi
        if operational; then return 0; fi
        sleep 2
    done
    return 1
}

# fetch <manifests|blobs> <digest> <file>: download from the registry by digest
repository=dxflrs/garage
token=$(curl -fsS --retry 3 "https://auth.docker.io/token?service=registry.docker.io&scope=repository:${repository}:pull" | jq -er .token)
fetch() {
    curl -fsSL --retry 3 -o "${3}" -H "Authorization: Bearer ${token}" \
        -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.oci.image.manifest.v1+json' \
        -H 'Accept: application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.docker.distribution.manifest.v2+json' \
        "https://registry-1.docker.io/v2/${repository}/${1}/${2}"
    echo "${2#sha256:}  ${3}" | sha256sum --check --quiet
}

version=$(setting version)
fetch manifests "$(setting digest)" index.json
fetch manifests "$(jq -er --arg arch "$(setting arch)" '.manifests[] | select(.platform.architecture == $arch) | .digest' index.json)" manifest.json
for layer in $(jq -er '.layers[].digest' manifest.json); do
    fetch blobs "${layer}" layer.tar.gz
    if tar -tzf layer.tar.gz | grep -qx garage; then tar -xzf layer.tar.gz garage; fi
done
chmod 0755 garage
number() { "${1}" --version | sed -nE 's/^garage (v[0-9.]+).*/\1/p'; }
[[ $(number ./garage) == "${version}" ]] || { echo "the image does not contain Garage ${version}" >&2; exit 1; }

(
    umask 077
    config=$(<garage.toml)
    config=${config//__RPC_SECRET__/$(setting rpc_secret)}
    config=${config//__ADMIN_TOKEN__/$(setting admin_token)}
    config=${config//__METRICS_TOKEN__/$(setting metrics_token)}
    printf '%s\n' "${config}" >garage.toml.filled
)

installed=
rollback=true
if [[ -x /opt/garage/bin/garage ]]; then
    installed=$(number /opt/garage/bin/garage)
    if [[ ${installed%%.*} != "${version%%.*}" ]]; then
        echo "Garage ${installed} to ${version} is a major update. Follow the migration guide of Garage." >&2
        exit 1
    fi
    # The metadata format can differ, so the old version must not open it again
    [[ ${installed%.*} == "${version%.*}" ]] || rollback=false
    # The pods in the cluster must serve all requests during the restart
    operational || { echo "not all Garage nodes are healthy, nothing changed" >&2; exit 1; }
fi

begin /opt/garage/bin/garage /etc/garage/garage.toml
put 0755 garage /opt/garage/bin/garage
put 0640 garage.toml.filled /etc/garage/garage.toml
if [[ ${rollback} == false ]]; then
    rm -f "${state:?}/pending"
    trap 'echo "Garage ${version} is not healthy. This was a minor update, so the script does not go back." >&2; exit 1' ERR
fi
activate
healthy
finish
