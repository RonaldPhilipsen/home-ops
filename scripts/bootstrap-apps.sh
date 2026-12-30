#!/usr/bin/env bash
set -Eeuo pipefail

source "$(dirname "${0}")/lib/common.sh"

export LOG_LEVEL="debug"
export ROOT_DIR="$(git rev-parse --show-toplevel)"

# Talos requires the nodes to be 'Ready=False' before applying resources
function wait_for_nodes() {
    log debug "Waiting for nodes to be available"

    # Skip waiting if all nodes are 'Ready=True'
    if kubectl wait nodes --for=condition=Ready=True --all --timeout=10s &>/dev/null; then
        log info "Nodes are available and ready, skipping wait for nodes"
        return
    fi

    # Wait for all nodes to be 'Ready=False'
    until kubectl wait nodes --for=condition=Ready=False --all --timeout=10s &>/dev/null; do
        log info "Nodes are not available, waiting for nodes to be available. Retrying in 10 seconds..."
        sleep 10
    done
}

# Namespaces to be applied before the 1Password Connect secret is installed
function apply_namespaces() {
    log debug "Applying namespaces"

    local -r apps_dir="${ROOT_DIR}/kubernetes/apps"

    if [[ ! -d "${apps_dir}" ]]; then
        log error "Directory does not exist" "directory=${apps_dir}"
    fi

    for app in "${apps_dir}"/*/; do
        namespace=$(basename "${app}")

        # Check if the namespace resources are up-to-date
        if kubectl get namespace "${namespace}" &>/dev/null; then
            log info "Namespace resource is up-to-date" "resource=${namespace}"
            continue
        fi

        # Apply the namespace resources
        if kubectl create namespace "${namespace}" --dry-run=client --output=yaml \
            | kubectl apply --server-side --filename - &>/dev/null;
        then
            log info "Namespace resource applied" "resource=${namespace}"
        else
            log error "Failed to apply namespace resource" "resource=${namespace}"
        fi
    done
}

# 1Password Connect secret to be applied before the helmfile charts are installed.
# External Secrets creates every other secret from 1Password through Connect.
# The item 1pwconnect is in the vault Kubernetes-admin. The script also looks
# in the vault Kubernetes, for the time before the item moved.
function apply_onepassword_secret() {
    log debug "Applying 1Password Connect secret"

    local -r namespace="external-secrets"
    local -r name="onepassword-connect-secret"
    local item=""

    if kubectl --namespace "${namespace}" get secret "${name}" &>/dev/null; then
        log info "Secret resource exists, skipping" "resource=${name}"
        return
    fi

    for vault in Kubernetes-admin Kubernetes; do
        if op item get 1pwconnect --vault "${vault}" --format json &>/dev/null; then
            item="op://${vault}/1pwconnect"
            break
        fi
    done
    if [[ -z "${item}" ]]; then
        log error "Failed to find the 1Password Connect item" "item=1pwconnect"
    fi

    for field in credentials token admin_token; do
        if ! op read --no-newline "${item}/${field}" >/dev/null; then
            log error "Failed to read 1Password Connect field" "item=${item}" "field=${field}"
        fi
    done

    # The values go from op to kubectl through file descriptors, so they do
    # not appear in the process list or the shell history. Disaster-recovery.md
    # uses the same commands to recreate the Secret by hand.
    if kubectl --namespace "${namespace}" create secret generic "${name}" \
        --from-file=1pw_credentials_json=<(op read --no-newline "${item}/credentials") \
        --from-file=token=<(op read --no-newline "${item}/token") \
        --from-file=admin_token=<(op read --no-newline "${item}/admin_token") \
        --dry-run=client --output=yaml \
        | kubectl apply --server-side --filename - &>/dev/null;
    then
        log info "Secret resource applied successfully" "resource=${name}"
    else
        log error "Failed to apply secret resource" "resource=${name}"
    fi
}

# Flux checks the signature of its manifests with this key. The manifests also
# contain the Secret, but Flux cannot read them before the Secret exists.
function apply_manifests_signing_key() {
    log debug "Applying the key that signs the manifests"

    local -r namespace="flux-system"
    local -r name="manifests-signing-key"
    local -r key_file="${ROOT_DIR}/kubernetes/components/manifests-signing-key/cosign.pub"

    if [[ ! -f "${key_file}" ]]; then
        log error "File does not exist" "file=${key_file}"
    fi

    if kubectl --namespace "${namespace}" create secret generic "${name}" \
        --from-file=cosign.pub="${key_file}" \
        --dry-run=client --output=yaml \
        | kubectl apply --server-side --force-conflicts --filename - &>/dev/null;
    then
        log info "Secret resource applied successfully" "resource=${name}"
    else
        log error "Failed to apply secret resource" "resource=${name}"
    fi
}

# CRDs to be applied before the helmfile charts are installed. The script reads the
# chart and its digest from the HelmRelease that Flux uses, so the versions are always
# the same and only one place needs an update.
#
# - Gateway API: Cilium looks for these definitions when it starts.
# - Prometheus Operator: the charts in the helmfile contain ServiceMonitors.
# - VictoriaMetrics Operator: the Kustomization victoria-metrics contains the chart with
#   these definitions, and also resources that need them. Flux applies nothing of a
#   Kustomization with an unknown kind, so it can never install that chart by itself.
#   Most apps wait for it: through snapshot-controller, kopiur and SPIRE.
function apply_crds() {
    log debug "Applying CRDs"

    local -r apps_dir="${ROOT_DIR}/kubernetes/apps"
    local -r releases=(
        kube-system/gateway-api-crds/app/helmrelease.yaml
        observability/prometheus-operator-crds/app/helmrelease.yaml
        observability/victoria/metrics/helmrelease.yaml
    )

    local crds
    crds="$(mktemp)"
    # shellcheck disable=SC2064 # The variable is gone when the trap runs
    trap "rm -f '${crds}'" EXIT

    local release chart
    for release in "${releases[@]}"; do
        # yq fails if the HelmRelease has no address or no digest
        if ! chart="$(yq --exit-status '.spec.chart.spec | select(.url and .ref.digest) | .url + "@" + .ref.digest' "${apps_dir}/${release}")"; then
            log error "Failed to read the chart" "file=${release}"
        fi

        if ! helm template crds "${chart}" --include-crds \
            | yq --exit-status 'select(.kind == "CustomResourceDefinition")' >"${crds}";
        then
            log error "Failed to get CRDs from the chart" "chart=${chart}"
        fi

        if kubectl diff --filename "${crds}" &>/dev/null; then
            log info "CRDs are up-to-date" "chart=${chart}"
            continue
        fi
        if kubectl apply --server-side --filename "${crds}" &>/dev/null; then
            log info "CRDs applied" "chart=${chart}"
        else
            log error "Failed to apply CRDs" "chart=${chart}"
        fi
    done
}

# Sync Helm releases
function sync_helm_releases() {
    log debug "Syncing Helm releases"

    local -r helmfile_file="${ROOT_DIR}/bootstrap/helmfile.d/01-apps.yaml"

    if [[ ! -f "${helmfile_file}" ]]; then
        log error "File does not exist" "file=${helmfile_file}"
    fi

    if ! helmfile --file "${helmfile_file}" sync --hide-notes; then
        log error "Failed to sync Helm releases"
    fi

    log info "Helm releases synced successfully"
}

function main() {
    check_env KUBECONFIG TALOSCONFIG
    check_cli helm helmfile kubectl op yq

    # Apply resources and Helm releases
    wait_for_nodes
    apply_namespaces
    apply_onepassword_secret
    apply_manifests_signing_key
    apply_crds
    sync_helm_releases

    log info "Congrats! The cluster is bootstrapped and Flux is syncing the Git repository"
}

main "$@"
