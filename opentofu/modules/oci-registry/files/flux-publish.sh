#!/usr/bin/env bash
# Publish the kubernetes/ directory of a Git branch as a Flux OCI artifact.
# Does nothing when the branch still points at the last published commit.
set -Eeuo pipefail

REPO_URL="${REPO_URL:-https://github.com/RonaldPhilipsen/home-ops.git}"
BRANCH="${BRANCH:-main}"
ARTIFACT="${ARTIFACT:-127.0.0.1:5000/home-ops/manifests}"
STATE_DIRECTORY="${STATE_DIRECTORY:?set it to a directory that keeps the last published commit}"
# Recorded in the artifact, also when REPO_URL is a local clone
SOURCE_URL="https://github.com/RonaldPhilipsen/home-ops.git"

state="${STATE_DIRECTORY}/published"
repo="${STATE_DIRECTORY}/repo.git"

remote=$(git ls-remote --exit-code "${REPO_URL}" "refs/heads/${BRANCH}" | cut -f1)
if [[ -f "${state}" && "$(<"${state}")" == "${remote}" ]]; then
    exit 0
fi

[[ -d "${repo}" ]] || git init --quiet --bare "${repo}"
git -C "${repo}" fetch --quiet --depth=1 "${REPO_URL}" "refs/heads/${BRANCH}"
# The branch can move between ls-remote and fetch, so use what was fetched
commit=$(git -C "${repo}" rev-parse FETCH_HEAD)

tree=$(mktemp -d)
trap 'rm -rf "${tree}"' EXIT
git -C "${repo}" archive "${commit}" kubernetes | tar -x -C "${tree}"

flux push artifact "oci://${ARTIFACT}:${commit}" \
    --path="${tree}" \
    --source="${SOURCE_URL}" \
    --revision="${BRANCH}@sha1:${commit}" \
    --reproducible
# Flux follows this tag. Move it only after the push is complete.
flux tag artifact "oci://${ARTIFACT}:${commit}" --tag latest

echo "${commit}" > "${state}"
