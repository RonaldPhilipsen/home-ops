#!/usr/bin/env bash
# Run nginx as its own user. OpenTofu runs this as root. Safe to run again.
# If a step fails, the script restores the previous setup.
set -Eeuo pipefail

# stdin can still hold the sudo password
exec </dev/null

[[ ${EUID} -eq 0 ]] || { echo "run this script as root" >&2; exit 1; }
cd "$(dirname "$(readlink -f "${0}")")"

drop_in=/etc/systemd/system/nginx.service.d/user.conf
backup=/var/backups/nas-base-nginx.tar

# The HTTP status of each site, 000 without an answer. The sites must answer the same before and after.
status() {
    local name port
    for name in garage pihole registry s3 s3web; do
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
    find /var/lib/nginx -mindepth 1 -maxdepth 1 -type d -exec chown -R "${1}" {} +
    find /var/log/nginx -maxdepth 1 -name '*.log' -exec chown "${1}:adm" {} +
}

previous_user=$(systemctl show --property=User --value nginx.service)
previous_user=${previous_user:-www-data}
before=$(status)
echo "before: ${before}"

rollback() {
    trap - ERR
    set +e
    echo "failed, restoring the previous setup" >&2
    journalctl -u nginx.service -n 20 --no-pager >&2
    systemctl stop nginx.service
    rm -f "${drop_in}"
    tar -C / -xpf "${backup}"
    own "${previous_user}"
    systemctl daemon-reload
    systemctl reset-failed nginx.service
    systemctl start nginx.service
    echo "restored: $(status)" >&2
    exit 1
}

id nginx &>/dev/null \
    || useradd --system --user-group --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin nginx

# Everyone could replace the certificates
chmod go-w /etc/letsencrypt/live /etc/letsencrypt/live/*/

paths=(etc/nginx/nginx.conf etc/nginx/sites-available etc/nginx/sites-enabled etc/logrotate.d/nginx)
[[ ! -f ${drop_in} ]] || paths+=("${drop_in#/}")
(umask 077; tar -C / -cpf "${backup}" "${paths[@]}")
trap rollback ERR

install -m 0755 certbot-deploy-nginx /etc/letsencrypt/renewal-hooks/deploy/nginx
/etc/letsencrypt/renewal-hooks/deploy/nginx

# tofu owns the sites. OpenTofu in nas-services installs them. Replace the links to
# sites-available with the files.
rm -f /etc/nginx/sites-enabled/default
for site in /etc/nginx/sites-enabled/*; do
    [[ ! -L ${site} ]] || cp --remove-destination "$(readlink -f "${site}")" "${site}"
done
chown -R -h tofu:tofu /etc/nginx/sites-enabled

systemctl stop nginx.service
install -m 0644 nginx.conf /etc/nginx/nginx.conf
install -m 0644 nginx-logrotate /etc/logrotate.d/nginx
install -D -m 0644 nginx-service.conf "${drop_in}"
systemctl daemon-reload
own nginx
systemctl start nginx.service

after=$(status)
echo "after:  ${after}"
[[ ${after} == "${before}" ]]
# The test must fail if nginx does not run at all
pgrep -u nginx -x nginx >/dev/null
[[ -z $(pgrep -u root -x nginx || true) ]]
systemctl reload nginx.service
rm -f /etc/nginx/sites-available/*.rphilipsen.nl

echo "nginx runs as the user nginx"
