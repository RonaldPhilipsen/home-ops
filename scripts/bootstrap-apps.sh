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

# CRDs to be applied before the helmfile charts are installed
function apply_crds() {
    log debug "Applying CRDs"

    # Each entry is "<sha256> <url>". When Renovate bumps a version, the
    # checksum no longer matches and the script fails until it is updated:
    # sha256sum of the new download.
    local -r crds=(
        # renovate: datasource=github-releases depName=kubernetes-sigs/external-dns
        "0dbd14aff7edbd9bffc0bb04068f53c6942c94e55567674844fea22fd5f9af9b https://raw.githubusercontent.com/kubernetes-sigs/external-dns/refs/tags/v0.19.0/config/crd/standard/dnsendpoints.externaldns.k8s.io.yaml"
        # renovate: datasource=github-releases depName=kubernetes-sigs/gateway-api
        "0414b160767377e85fd362855501200c6b83b84758bcd532652e3fe1cc677e49 https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.4.0/experimental-install.yaml"
        # renovate: datasource=github-releases depName=prometheus-operator/prometheus-operator
        "959d2f54b9bc8fe8268e0deec72d6ce7c4f4859a9c7297401c0bd5cc36448482 https://github.com/prometheus-operator/prometheus-operator/releases/download/v0.91.0/stripped-down-crds.yaml"
    )

    local tmp_dir
    tmp_dir="$(mktemp -d)"
    trap 'rm -rf "${tmp_dir}"' EXIT

    local entry crd expected actual file
    for entry in "${crds[@]}"; do
        expected="${entry%% *}"
        crd="${entry#* }"
        file="${tmp_dir}/crd.yaml"

        if ! curl --fail --silent --show-error --location --output "${file}" "${crd}"; then
            log error "Failed to download CRDs" "crd=${crd}"
        fi
        actual="$(sha256sum "${file}" | cut --delimiter=' ' --fields=1)"
        if [[ "${actual}" != "${expected}" ]]; then
            log error "Checksum mismatch for CRDs" "crd=${crd}" "expected=${expected}" "actual=${actual}"
        fi

        if kubectl diff --filename "${file}" &>/dev/null; then
            log info "CRDs are up-to-date" "crd=${crd}"
            continue
        fi
        if kubectl apply --server-side --filename "${file}" &>/dev/null; then
            log info "CRDs applied" "crd=${crd}"
        else
            log error "Failed to apply CRDs" "crd=${crd}"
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
    check_cli helmfile kubectl kustomize op talstomize yq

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
