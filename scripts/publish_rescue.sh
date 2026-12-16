#!/usr/bin/env bash
# Publish the commit that is checked out from a workstation, when neither Forgejo nor
# GitHub can do it. It needs only the NAS and 1Password, and nothing from the cluster.
# See "Publish from a workstation" in opentofu/README.md.
#
# Usage: publish_rescue.sh [--yes]
set -Eeuo pipefail

registry=registry.rphilipsen.nl:8443
repository=home-ops/manifests
scripts=$(dirname "$(readlink -f "${0}")")

fail() { echo "error: ${1}" >&2; exit 1; }
highest() { grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1; }

for tool in cosign curl flux git jq op; do
    command -v "${tool}" >/dev/null || fail "${tool} is not installed"
done
[[ -z $(git status --porcelain --untracked-files=no) ]] || fail "commit your changes first"

version=$("${scripts}/release_version.sh" false "")
tags=$(curl -fsS --max-time 30 "https://${registry}/v2/${repository}/tags/list") \
    || fail "the registry on the NAS does not answer"
published=$(jq -r '.tags[]' <<< "${tags}" | highest) || true
[[ -z ${published} || $(printf '%s\n' "${published}" "${version}" | highest) == "${version}" ]] \
    || fail "the registry already has ${published}, which is higher than ${version}. Get the missing tags and commits first."

echo "commit:  $(git log -1 --format='%h %s')"
echo "version: ${version} (the registry has ${published:-none})"
if [[ ${1-} != --yes ]]; then
    read -r -p "Flux applies this commit to the cluster and the NAS. Type yes to continue: " answer
    [[ ${answer} == yes ]] || fail "stopped"
fi

DOCKER_CONFIG=$(mktemp -d)
export DOCKER_CONFIG
trap 'rm -rf "${DOCKER_CONFIG}"' EXIT
password=$(op read --no-newline op://Kubernetes-admin/nas-zot-admin/password)
COSIGN_PRIVATE_KEY=$(op read op://Kubernetes-admin/home-ops-manifests-signing/COSIGN_PRIVATE_KEY)
COSIGN_PASSWORD=$(op read --no-newline op://Kubernetes-admin/home-ops-manifests-signing/COSIGN_PASSWORD)
export COSIGN_PRIVATE_KEY COSIGN_PASSWORD
(umask 077; REGISTRY=${registry} PASSWORD=${password} \
    jq -n '{auths: {(env.REGISTRY): {auth: ("admin:" + env.PASSWORD | @base64)}}}' > "${DOCKER_CONFIG}/config.json")

# The tag reserves the version for this commit
git rev-parse --quiet --verify "refs/tags/v${version}" >/dev/null || git tag "v${version}"
"${scripts}/publish_manifests.sh" "${version}" "${registry}"

echo
echo "When Git is available again, push the commit and the tag without a squash or a rebase:"
echo "    git push origin HEAD:main v${version}"
