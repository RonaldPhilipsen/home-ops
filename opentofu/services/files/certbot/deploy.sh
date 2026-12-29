#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source=../lib.sh
. "$(dirname "$(readlink -f "${0}")")/../lib.sh"

# Waits for certbot, and fails if certbot or the reload of nginx fails
activate() { sudo -n /usr/bin/systemctl start certbot.service; }
healthy() { [[ $(systemctl show --property=Result --value certbot.service) == success ]]; }

# Each set of packages has its own directory, so the previous one stays usable
venv=/opt/certbot/$(sha256sum requirements.lock | cut -c1-12)
if [[ ! -e ${venv}/complete ]]; then
    rm -rf "${venv}"
    # The user certbot must be able to read it
    umask 022
    python3 -m venv "${venv}"
    "${venv}/bin/pip" install --quiet --disable-pip-version-check --no-cache-dir \
        --require-hashes --only-binary :all: --requirement requirements.lock
    touch "${venv}/complete"
fi
echo "${venv}" >venv

sites=$(setting sites)
printf '%s\n' "${sites// /$'\n'}" >sites
(umask 077; printf 'dns_desec_token = %s\n' "$(setting desec_api_token)" >desec.ini)

# certbot does nothing until a certificate is almost expired. So test the version,
# the configuration and the token now, with the staging server of Let's Encrypt.
"${venv}/bin/certbot" certonly --quiet --dry-run --config cli.ini --domain "${sites%% *}" \
    --dns-desec-credentials "${PWD}/desec.ini" \
    --config-dir "${PWD}/test/config" --work-dir "${PWD}/test/work" --logs-dir "${PWD}/test/logs"

begin /etc/certbot/venv /etc/certbot/sites /etc/certbot/cli.ini /etc/certbot/desec.ini
put 0640 venv /etc/certbot/venv
put 0640 desec.ini /etc/certbot/desec.ini
put 0640 sites /etc/certbot/sites
put 0640 cli.ini /etc/certbot/cli.ini
activate
healthy
finish
# The token of the earlier DNS host
rm -f /etc/certbot/cloudflare.ini
find /opt/certbot -mindepth 1 -maxdepth 1 -type d ! -path "${venv}" -exec rm -rf {} +
