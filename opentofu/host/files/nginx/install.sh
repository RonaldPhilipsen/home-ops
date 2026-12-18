#!/usr/bin/env bash
# Run nginx from nginx.org, with its OpenTelemetry module, as its own user.
# OpenTofu runs this as root. Safe to run again.
# If a step fails, the script restores the previous setup and packages.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null
export DEBIAN_FRONTEND=noninteractive

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

drop_in=/etc/systemd/system/nginx.service.d/user.conf
backup=/var/backups/opentofu-nginx.tar
# Only for manual recovery. The rollback uses the list in memory.
package_list=/var/backups/opentofu-nginx.packages
keyring=/usr/share/keyrings/nginx-org.gpg
sources=/etc/apt/sources.list.d/nginx-org.sources
pin=/etc/apt/preferences.d/nginx-org.pref
unattended=/etc/apt/apt.conf.d/51unattended-nginx-org
restart_hook=/etc/apt/apt.conf.d/52nginx-org-restart
# Keep the files that apt has and change only the ones that it does not
apt_options=(-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

# The keys that sign the packages of nginx.org, as https://nginx.org/en/linux_packages.html lists them
# A new nginx-org-signing.key needs this list changed too
expected_keys=$(printf '%s\n' \
    573BFD6B3D8FBC641079A6ABABF5BD827BD9BF62 \
    8540A6F18833A80E9C1653A42FD21310B49F6B46 \
    9E9BE90EACBCDE69FE9B204CBCDCD8A38D88A2B3)
gnupg_home=$(mktemp -d)
keys=$(GNUPGHOME=${gnupg_home} gpg --batch --show-keys --with-colons nginx-org-signing.key \
    | awk -F: '$1 == "fpr" && previous == "pub" {print $10} {previous = $1}' | sort)
rm -rf "${gnupg_home}"
[[ ${keys} == "${expected_keys}" ]] || { echo "nginx-org-signing.key holds other keys than expected" >&2; exit 1; }

# The HTTP status of each site, 000 without an answer. The sites must answer the same before and after.
status() {
    local name port
    for name in garage pihole registry s3; do
        printf '%s=%s ' "${name}" "$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 \
            --resolve "${name}.rphilipsen.nl:443:127.0.0.1" "https://${name}.rphilipsen.nl/" || true)"
    done
    # What Flux and the publish workflow need
    for port in 443 8443; do
        printf 'manifests:%s=%s ' "${port}" "$(curl -sS -o /dev/null -w '%{http_code}' --max-time 20 \
            -H 'Accept: application/vnd.oci.image.manifest.v1+json' \
            --resolve "registry.rphilipsen.nl:${port}:127.0.0.1" \
            "https://registry.rphilipsen.nl:${port}/v2/home-ops/manifests/manifests/latest" || true)"
    done
}

own() {
    # Root runs this. Change only real files and folders, never the target of
    # a symbolic link, so that a link in these folders cannot give away the
    # owner of another file.
    find /var/lib/nginx -mindepth 1 -maxdepth 1 -type d -exec chown -R -h "${1}" {} +
    find /var/log/nginx -maxdepth 1 -type f -name '*.log' -exec chown -h "${1}:adm" {} +
}

# name=version of each installed nginx package, one on each line
packages() {
    { dpkg-query -W -f '${db:Status-Abbrev} ${Package}=${Version}\n' \
        nginx nginx-common nginx-module-otel 2>/dev/null || true; } | awk '$1 == "ii" {print $2}'
}

# Put back the package versions of before. Remove the packages that were not there.
restore_packages() {
    local name wanted=() fallback=()
    for name in nginx nginx-common nginx-module-otel; do
        if grep -q "^${name}=" <<<"${previous_packages}"; then
            wanted+=("$(grep "^${name}=" <<<"${previous_packages}")")
            fallback+=("${name}")
        else
            wanted+=("${name}-")
            fallback+=("${name}-")
        fi
    done
    echo "restoring the packages ${wanted[*]}" >&2
    dpkg --configure -a
    apt-get -o DPkg::Lock::Timeout=600 update -q
    # The archive can lose an old version. Then take the newest one.
    apt-get -o DPkg::Lock::Timeout=600 install -y -q --allow-downgrades "${apt_options[@]}" "${wanted[@]}" \
        || apt-get -o DPkg::Lock::Timeout=600 install -y -q --allow-downgrades "${apt_options[@]}" "${fallback[@]}"
}

restore_files() {
    rm -f "${drop_in}" "${sources}" "${pin}" "${unattended}" "${restart_hook}" "${keyring}"
    find /etc/nginx/conf.d -mindepth 1 -delete
    tar -C / -xpf "${backup}"
}

previous_user=$(systemctl show --property=User --value nginx.service)
previous_user=${previous_user:-www-data}
previous_packages=$(packages)
before=$(status)
echo "before: ${before}"
echo "packages before: ${previous_packages//$'\n'/ }"

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous setup" >&2
    journalctl -u nginx.service -n 20 --no-pager >&2
    systemctl stop nginx.service
    restore_files
    if [[ $(packages) != "${previous_packages}" ]]; then
        restore_packages
        # The packages can leave their own files, such as conf.d/default.conf
        restore_files
    fi
    own "${previous_user}"
    systemctl daemon-reload
    systemctl reset-failed nginx.service
    systemctl start nginx.service
    echo "packages now: $(packages | tr '\n' ' ')" >&2
    echo "restored: $(status)" >&2
    exit 1
}

id nginx &>/dev/null \
    || useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin nginx

paths=(etc/nginx/nginx.conf etc/nginx/sites-enabled etc/nginx/conf.d etc/logrotate.d/nginx)
for path in "${drop_in}" "${sources}" "${pin}" "${unattended}" "${restart_hook}" "${keyring}"; do
    [[ ! -e ${path} ]] || paths+=("${path#/}")
done
(umask 077; tar -C / -cpf "${backup}" "${paths[@]}"; printf '%s\n' "${previous_packages}" >"${package_list}")
trap rollback ERR

# nginx and its module come from nginx.org. unattended-upgrades updates them together.
gpg --batch --yes --dearmor --output "${keyring}" nginx-org-signing.key
chmod 0644 "${keyring}"
install -m 0644 nginx-org.sources "${sources}"
install -m 0644 nginx-org.pref "${pin}"
install -m 0644 51unattended-nginx-org "${unattended}"
install -m 0644 52nginx-org-restart "${restart_hook}"
apt-get -o DPkg::Lock::Timeout=600 update -q
# Download first, so that the sites are down only while the packages change
apt-get -o DPkg::Lock::Timeout=600 install -y -q --download-only nginx nginx-module-otel

# tofu owns the sites. It also installs them.
rm -f /etc/nginx/sites-enabled/default
chown -R -h tofu:tofu /etc/nginx/sites-enabled

systemctl stop nginx.service
# The pin makes this replace the nginx of Debian
apt-get -o DPkg::Lock::Timeout=600 install -y -q "${apt_options[@]}" nginx nginx-module-otel
# The package tries to start nginx with the old configuration
systemctl stop nginx.service
# The default site of the package must not answer on port 80
rm -f /etc/nginx/conf.d/default.conf
install -d -m 0755 /var/lib/nginx
install -m 0644 nginx.conf /etc/nginx/nginx.conf
install -m 0644 nginx-logrotate /etc/logrotate.d/nginx
install -D -m 0644 nginx-service.conf "${drop_in}"
systemctl daemon-reload
own nginx
systemctl start nginx.service

after=$(status)
echo "after:  ${after}"
echo "packages after: $(packages | tr '\n' ' ')"
[[ ${after} == "${before}" ]]
# The test must fail if nginx does not run at all
pgrep -u nginx -x nginx >/dev/null
[[ -z $(pgrep -u root -x nginx || true) ]]
systemctl reload nginx.service

echo "nginx from nginx.org runs as the user nginx"
