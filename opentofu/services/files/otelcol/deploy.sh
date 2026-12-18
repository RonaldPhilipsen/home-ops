#!/usr/bin/env bash
# shellcheck source-path=SCRIPTDIR source=../lib.sh
. "$(dirname "$(readlink -f "${0}")")/../lib.sh"

activate() { sudo -n /usr/bin/systemctl restart otelcol.service; }

# telemetry <regex>: the sum of the internal metrics of the exporter to the
# cluster whose name matches. The sum is 0 while the agent does not listen yet.
# A failed curl must not stop the script, because the ERR trap would go back.
telemetry() {
    { curl -fsS --max-time 5 http://127.0.0.1:8888/metrics 2>/dev/null || true; } \
        | awk -v name="^${1}[{]" '$1 ~ name && $1 ~ /exporter="otlp_http"/ { sum += $NF } END { print sum + 0 }'
}

# tofu cannot read the journal, so the script checks the internal metrics of
# the agent. Restart=on-failure starts a broken agent again after 10 seconds, so
# the unit must stay active for at least 15 seconds. In that time the agent must
# send metrics to the cluster, and no data may fail.
healthy() {
    local i failed
    # Without a configuration the unit does not start. This happens after a
    # failed first deployment went back.
    [[ -e /etc/otelcol/config.yaml ]] || return 0
    for i in {1..45}; do
        sleep 2
        systemctl is-active --quiet otelcol.service || { echo "otelcol.service is not active" >&2; return 1; }
        failed=$(telemetry 'otelcol_exporter_(send|enqueue)_failed_[a-z_]+')
        [[ ${failed} == 0 ]] || { echo "the agent could not send ${failed} items to the cluster" >&2; return 1; }
        if ((i >= 8)) && [[ $(telemetry otelcol_exporter_sent_metric_points) != 0 ]]; then return 0; fi
    done
    echo "the agent sent no metrics to the cluster" >&2
    return 1
}

# opentofu/host makes the user, the directories, the unit and the sudo rule.
# Without them, change nothing.
if [[ $(systemctl show -p LoadState --value otelcol.service) != loaded || ! -w /opt/otelcol/bin || ! -w /etc/otelcol ]]; then
    echo "the host part of the agent is missing. Apply opentofu/host first. Nothing changed." >&2
    exit 1
fi

# A version that keeps failing would write the 410 MB binary to the eMMC at each
# retry, once an hour. So after a failure, wait a day before the same version,
# configuration and secrets get a new try. The script still fails, so the alert
# stays on. A deployment that did not finish always continues. The file is small
# and only tofu uses it.
key="$(setting sha256) $(sha256sum <config.yaml | cut -d ' ' -f 1) $(setting secrets_revision)"
# lib.sh sets state
# shellcheck disable=SC2154
failure="${state}/failed" pending="${state}/pending"
if [[ ! -e ${pending} && -f ${failure} && $(<"${failure}") == "${key}" && -n $(find "${failure}" -mmin -1440) ]]; then
    echo "this version and configuration of otelcol failed less than a day ago. Nothing changed. Change the version, the configuration or secrets_revision to try again now." >&2
    exit 1
fi

version=$(setting version)
curl -fsSL --retry 3 -o otelcol-contrib.tar.gz \
    "https://github.com/open-telemetry/opentelemetry-collector-releases/releases/download/${version}/otelcol-contrib_${version#v}_linux_$(setting arch).tar.gz"
echo "$(setting sha256)  otelcol-contrib.tar.gz" | sha256sum --check --quiet
tar -xzf otelcol-contrib.tar.gz otelcol-contrib
[[ $(./otelcol-contrib --version) == "otelcol-contrib version ${version#v}" ]] \
    || { echo "the archive does not contain otelcol-contrib ${version}" >&2; exit 1; }

# No newline after the tokens. The assignments stop the script if a token is
# missing.
(
    umask 077
    value=$(setting token)
    printf '%s' "${value}" >token
    value=$(setting garage_metrics_token)
    printf '%s' "${value}" >garage-metrics-token
)

# The binary is 410 MB and the root file system is on the eMMC. Keep a copy of
# it and replace it only when it changes. If an earlier deployment did not
# finish, begin can put the old binary back, so then always replace it.
paths=(/etc/otelcol/config.yaml /etc/otelcol/token /etc/otelcol/garage-metrics-token)
binary=/opt/otelcol/bin/otelcol-contrib
if [[ ! -e ${pending} ]] && cmp -s otelcol-contrib "${binary}"; then binary=; else paths+=("${binary}"); fi

begin "${paths[@]}"
# Remember the failure before lib.sh goes back
trap 'printf "%s\n" "${key}" >"${failure}" || true; failed' ERR
[[ -z ${binary} ]] || put 0755 otelcol-contrib "${binary}"
put 0640 token /etc/otelcol/token
put 0640 garage-metrics-token /etc/otelcol/garage-metrics-token
put 0640 config.yaml /etc/otelcol/config.yaml
# The check needs the token files in place
/opt/otelcol/bin/otelcol-contrib validate --config=/etc/otelcol/config.yaml
activate
healthy
rm -f "${failure}"
finish
