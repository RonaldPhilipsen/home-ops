#!/usr/bin/env bash
# Publish the manifests of the commit that is checked out, sign them with our key,
# and give them a version. The publish workflow and publish_rescue.sh use this script.
#
# Usage: publish_manifests.sh <version> <registry>...
# Needs flux, cosign, curl, git and jq, a login for each registry in the Docker
# configuration, and the key in COSIGN_PRIVATE_KEY and COSIGN_PASSWORD.
set -Eeuo pipefail

repository=home-ops/manifests
# The digest contains this address. It must not depend on where the script runs,
# because the same commit must always give the same digest.
source_url=https://github.com/RonaldPhilipsen/home-ops.git

fail() { echo "error: ${1}" >&2; exit 1; }

version=${1-}
[[ ${version} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "'${version}' is not a version"
shift
[[ $# -gt 0 ]] || fail "there is no registry"
registries=("$@")
: "${COSIGN_PRIVATE_KEY:?is not set}" "${COSIGN_PASSWORD:?is not set}"
export COSIGN_PRIVATE_KEY COSIGN_PASSWORD

cd "$(git rev-parse --show-toplevel)"
commit=$(git rev-parse HEAD)
tree=$(mktemp -d)
trap 'rm -rf "${tree}"' EXIT

git archive "${commit}" kubernetes opentofu | tar -x -C "${tree}"
key=${tree}/kubernetes/components/manifests-signing-key/cosign.pub
[[ -f ${key} ]] || fail "the commit has no public key"
# The artifact holds the file modes, and they differ between computers
chmod -R u=rwX,go=rX,g-s "${tree}"

# The date of the commit gives the same digest on each registry and in a second run.
# With different digests under one version, the registries would swap them.
digest=
for registry in "${registries[@]}"; do
    pushed=$(flux push artifact "oci://${registry}/${repository}:${commit}" \
        --path="${tree}" \
        --source="${source_url}" \
        --revision="main@sha1:${commit}" \
        --annotations="org.opencontainers.image.created=$(git show -s --format=%cI "${commit}")" \
        --output=json | jq -er .digest)
    echo "${registry}: ${pushed}"
    [[ ${pushed} == "${digest:=${pushed}}" ]] || fail "the digests differ"
done

# A version never moves to other content
for registry in "${registries[@]}"; do
    headers=$(curl -sS -o /dev/null -D - --max-time 30 \
        -H "Accept: application/vnd.oci.image.manifest.v1+json" \
        "https://${registry}/v2/${repository}/manifests/${version}" | tr -d '\r')
    status=$(awk '$1 ~ /^HTTP\// { code = $2 } END { print code }' <<< "${headers}")
    current=$(awk 'tolower($1) == "docker-content-digest:" { print $2 }' <<< "${headers}")
    case "${status}" in
        404) ;;
        200) [[ ${current} == "${digest}" ]] || fail "${registry} has other content for ${version}" ;;
        *) fail "${registry} answers ${status}" ;;
    esac
done

# Flux verifies a key without the public log, so the signature is not in that log
for registry in "${registries[@]}"; do
    image=${registry}/${repository}@${digest}
    cosign sign --yes --key env://COSIGN_PRIVATE_KEY \
        --use-signing-config=false --tlog-upload=false "${image}"
    cosign verify --key "${key}" --insecure-ignore-tlog "${image}" >/dev/null
done

# Flux follows the highest version. Set it only after the artifact has a valid
# signature on each registry.
for registry in "${registries[@]}"; do
    flux tag artifact "oci://${registry}/${repository}@${digest}" --tag "${version}"
done
echo "published ${version} (${digest})"
