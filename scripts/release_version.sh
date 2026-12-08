#!/usr/bin/env bash
# Print the version for the commit that is checked out, without the leading v.
# Usage: release_version.sh <release> <version>, both from semVersie
# Needs the full history and the tags. It does not create a tag.
set -Eeuo pipefail

release=${1-} version=${2-}

fail() { echo "${1}" >&2; exit 1; }
versions() { grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1; }

# A second run for the same commit publishes the same version again
tagged=$(git tag --points-at HEAD | versions) || true
if [[ -n ${tagged} ]]; then
    echo "${tagged#v}"
    exit 0
fi

latest=$(git tag | versions) || true
[[ -n ${latest} ]] || fail "there is no version tag"
# A late run for an old commit would give old content the highest version
git merge-base --is-ancestor "${latest}" HEAD || fail "${latest} is not in the history of this commit"

# semVersie gives no new version for types such as chore, but Flux needs one
if [[ ${release} != true ]]; then
    version=${latest#v}
    version="${version%.*}.$((${version##*.} + 1))"
fi

[[ ${version} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "'${version}' is not a version"
[[ v${version} != "${latest}" && $(printf '%s\n' "${latest}" "v${version}" | versions) == "v${version}" ]] \
    || fail "${version} is not higher than ${latest}"
echo "${version}"
