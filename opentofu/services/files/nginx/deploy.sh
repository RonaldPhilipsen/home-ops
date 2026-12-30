#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source=../lib.sh
. "$(dirname "$(readlink -f "${0}")")/../lib.sh"

sites=/etc/nginx/sites-enabled

# The service tests the sites before it loads them
activate() { sudo -n /usr/bin/systemctl reload nginx.service && sleep 2; }

# Each site must answer, and the service behind it must run. An unknown name
# must get no answer.
healthy() {
    local site status
    for site in "${sites}"/*.rphilipsen.nl; do
        site=$(basename "${site}")
        status=$(http_status --resolve "${site}:443:127.0.0.1" "https://${site}/")
        echo "${site}: ${status}"
        [[ ${status} != 000 && ${status} -lt 500 ]] || return 1
    done
    # The check does not apply after a restore of files without the default server
    [[ ! -e ${sites}/default-server ]] ||
        [[ $(http_status --resolve unknown.invalid:443:127.0.0.1 https://unknown.invalid/) == 000 ]] || return 1
    # The publish workflow
    [[ $(http_status --resolve registry.rphilipsen.nl:8443:127.0.0.1 https://registry.rphilipsen.nl:8443/v2/) == 200 ]]
}

begin "${sites}"
find "${sites}" -mindepth 1 -delete
for site in default-server *.rphilipsen.nl; do
    put 0644 "${site}" "${sites}/${site}"
done
activate
healthy
finish
