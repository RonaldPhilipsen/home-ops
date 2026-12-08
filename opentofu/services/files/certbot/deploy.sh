#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source=../lib.sh
. "$(dirname "$(readlink -f "${0}")")/../lib.sh"

# Waits for certbot, and fails if certbot or the reload of nginx fails
activate() { sudo -n /usr/bin/systemctl start certbot.service; }
healthy() { [[ $(systemctl show --property=Result --value certbot.service) == success ]]; }

# certbot uses the token only when it renews, so test it now
printf 'Authorization: Bearer %s' "$(setting cloudflare_api_token)" >token-header
zones=$(curl -sS --max-time 20 --retry 3 -H @token-header 'https://api.cloudflare.com/client/v4/zones?name=rphilipsen.nl')
jq -e '.success and (.result | length == 1)' <<<"${zones}" >/dev/null \
    || { echo "Cloudflare does not accept the token for rphilipsen.nl" >&2; exit 1; }
printf 'dns_cloudflare_api_token = %s\n' "$(setting cloudflare_api_token)" >cloudflare.ini

sites=$(setting sites)
printf '%s\n' "${sites// /$'\n'}" >sites

begin /etc/certbot/sites /etc/certbot/cli.ini /etc/certbot/cloudflare.ini
put 0640 cloudflare.ini /etc/certbot/cloudflare.ini
put 0640 sites /etc/certbot/sites
put 0640 cli.ini /etc/certbot/cli.ini
activate
healthy
finish
