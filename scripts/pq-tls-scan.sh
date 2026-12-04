#!/usr/bin/env bash
# Report the TLS key-exchange group that each cluster service negotiates when
# the client offers X25519MLKEM768 first, then X25519 and P-256.
#
# Usage: scripts/pq-tls-scan.sh [namespace]
#
# The scan runs from a temporary host-network pod in kube-system. The ingress
# policies allow the host and remote-node entities, so the pod reaches every
# service. Output: one tab-separated line per TLS port:
#   <namespace>/<service>  <ip>:<port>  <group>
set -Eeuo pipefail

readonly NAMESPACE_FILTER="${1:-}"
readonly POD="pq-tls-scan"
readonly POD_NAMESPACE="kube-system"
readonly IMAGE="docker.io/library/alpine:3.23"

cleanup() {
    kubectl --namespace "${POD_NAMESPACE}" delete pod "${POD}" \
        --ignore-not-found --wait=false >/dev/null
}
trap cleanup EXIT

targets=$(
    kubectl get services --all-namespaces --output json |
        jq --raw-output --arg ns "${NAMESPACE_FILTER}" '
            .items[]
            | select($ns == "" or .metadata.namespace == $ns)
            | select(.spec.clusterIP != null and .spec.clusterIP != "None")
            | . as $svc
            | .spec.ports[]
            | select(.protocol == "TCP")
            | "\($svc.metadata.namespace)/\($svc.metadata.name) \($svc.spec.clusterIP):\(.port)"'
)
if [[ -z "${targets}" ]]; then
    echo "No services found" >&2
    exit 1
fi

kubectl --namespace "${POD_NAMESPACE}" run "${POD}" \
    --image="${IMAGE}" --restart=Never \
    --overrides='{"spec":{"hostNetwork":true,"dnsPolicy":"ClusterFirstWithHostNet","tolerations":[{"operator":"Exists"}]}}' \
    --command -- sleep 1800 >/dev/null
kubectl --namespace "${POD_NAMESPACE}" wait pod "${POD}" \
    --for=condition=Ready --timeout=120s >/dev/null

# The probe loop runs inside the pod, so it is POSIX sh.
# shellcheck disable=SC2016
probe='
apk add --quiet openssl >/dev/null
while read -r name addr; do
    starttls=""
    [ "${addr##*:}" = 5432 ] && starttls="-starttls postgres"
    # shellcheck disable=SC2086
    out=$(timeout 5 openssl s_client -connect "${addr}" ${starttls} \
        -groups X25519MLKEM768:X25519:P-256 </dev/null 2>&1) || true
    group=$(printf "%s\n" "${out}" |
        sed -n "s/^Negotiated TLS1.3 group: //p; s/^Peer Temp Key: \(ECDH, \)\{0,1\}\([^,]*\).*/\2/p" | head -n 1)
    [ -n "${group}" ] && printf "%s\t%s\t%s\n" "${name}" "${addr}" "${group}"
done
exit 0
'

kubectl --namespace "${POD_NAMESPACE}" exec --stdin "${POD}" -- sh -c "${probe}" <<<"${targets}"
