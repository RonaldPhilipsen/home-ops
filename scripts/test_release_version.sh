#!/usr/bin/env bash
# Tests for release_version.sh. Each case runs in its own Git repository.
set -Eeuo pipefail

script="$(dirname "$(readlink -f "${0}")")/release_version.sh"
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
failed=0

commit() { git commit -q --allow-empty -m "${1}"; }

# The tags of the cluster template are not in the history of main
repository() {
    cd "$(mktemp -d -p "${tmp}")"
    git init -q -b template
    commit template
    git tag v5.5.0
    git checkout -q --orphan main
    commit first
    git tag v6.0.0
    commit untagged
    git branch old
    commit second
    git tag v6.2.9
    commit new
}

# name, expected output or "fails", release, version
check() {
    local name=${1} expected=${2} actual
    actual=$("${script}" "${3}" "${4}" 2>error) || { [[ ${?} -eq 1 ]] && actual=fails || actual=crashes; }
    if [[ ${actual} == "${expected}" ]]; then
        echo "ok: ${name}"
    else
        echo "FAILED: ${name}: expected ${expected}, got ${actual} $(<error)"
        failed=1
    fi
}

repository; check feature 6.3.0 true 6.3.0
repository; check "no release" 6.2.10 false 6.2.9
repository; check "unknown type" 6.2.10 "" ""
repository; git tag v6.3.0; check "second run" 6.3.0 true 6.4.0
repository; git checkout -q old; check "old commit" fails true 6.3.0
repository; check "tags unreadable" fails true 0.1.0
repository; git tag v6.10.0; commit next; check "two digits" 6.10.1 false ""
repository; check "not a version" fails true 6.3.0+x
repository; git tag -d v6.0.0 v6.2.9 >/dev/null; check "only template tags" fails false ""
repository; git tag v7.0.0-rc1; git tag latest; check "other tags" 6.2.10 false ""

exit "${failed}"
