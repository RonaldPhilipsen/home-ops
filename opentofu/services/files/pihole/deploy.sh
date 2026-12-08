#!/usr/bin/env bash
# Update Pi-hole. "pihole -up" always installs the newest release, so the versions
# in Git start the update, but they do not pin it. There is no way back.
# shellcheck source-path=SCRIPTDIR source=../lib.sh
. "$(dirname "$(readlink -f "${0}")")/../lib.sh"

# Succeeds if each installed version is at least the version in Git
current() {
    local part installed wanted
    for part in Core Web FTL; do
        installed=$(pihole -v | sed -nE "s/^${part} version is (v[0-9.]+).*/\1/p")
        wanted=$(setting "${part,,}")
        echo "${part}: installed ${installed:-unknown}, wanted ${wanted}"
        [[ -n ${installed} && $(printf '%s\n' "${wanted}" "${installed}" | sort -V | head -n 1) == "${wanted}" ]] || return 1
    done
}

resolves() {
    local name
    for name in registry.rphilipsen.nl example.com; do
        [[ -n $(dig +short +time=3 +tries=5 @127.0.0.1 "${name}" A) ]] || { echo "Pi-hole does not resolve ${name}" >&2; return 1; }
    done
}

if ! current; then
    sudo -n /usr/local/bin/pihole -up
    current
fi
resolves
echo "Pi-hole is up to date"
