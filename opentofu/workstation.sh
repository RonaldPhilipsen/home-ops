#!/usr/bin/env bash
# Run OpenTofu in one of the directories with the secrets from 1Password.
# Usage: workstation.sh <host|services|pihole|lldap|ovh|netcup> <arguments of tofu>...
set -Eeuo pipefail

directory="${1:?host, services, pihole, lldap, ovh or netcup}"
shift
cd "$(dirname "$(readlink -f "${0}")")/${directory}"

# Items that give admin access are in the vault Kubernetes-admin. Look in the
# vault Kubernetes as well, for the time before they moved.
admin_read() {
    op read "op://Kubernetes-admin/${1}" 2>/dev/null || op read "op://Kubernetes/${1}"
}

# The state is in the cluster, see "The state" in README.md. With an old local
# file in the directory, "tofu init" offers to copy it over that state.
if [[ -e backend_override.tf ]]; then
    echo "note: ${directory} uses the local state, because backend_override.tf exists" >&2
elif [[ -s terraform.tfstate ]]; then
    echo "error: move ${PWD}/terraform.tfstate away, because the state is in the cluster" >&2
    exit 1
fi

case "${directory}" in
    host)
        # The provider reads the sudo password from 1Password itself
        ;;
    services)
        # The key of the user tofu stays in the memory of this agent
        eval "$(ssh-agent -s)" >/dev/null
        trap 'ssh-agent -k >/dev/null' EXIT
        admin_read 'nas-tofu/private key?ssh-format=openssh' | ssh-add -q -
        TF_VAR_desec_api_token=$(admin_read desec-nas/DESEC_API_TOKEN)
        TF_VAR_garage_rpc_secret=$(admin_read garage/GARAGE_RPC_SECRET)
        TF_VAR_garage_admin_token=$(admin_read garage/GARAGE_ADMIN_TOKEN)
        TF_VAR_garage_metrics_token=$(admin_read garage/GARAGE_METRICS_TOKEN)
        export TF_VAR_desec_api_token \
            TF_VAR_garage_rpc_secret TF_VAR_garage_admin_token TF_VAR_garage_metrics_token
        ;;
    pihole)
        PIHOLE_PASSWORD=$(op read op://Kubernetes/pihole/PIHOLE_PASSWORD)
        export PIHOLE_PASSWORD
        ;;
    lldap)
        LLDAP_PASSWORD=$(admin_read lldap/LLDAP_ADMIN_PASSWORD)
        # Needs a port-forward to LLDAP, see "LLDAP groups" in README.md
        TF_VAR_lldap_http_url=${TF_VAR_lldap_http_url:-http://127.0.0.1:17170}
        export LLDAP_PASSWORD TF_VAR_lldap_http_url
        ;;
    ovh)
        OVH_CLIENT_ID=$(admin_read ovh/OVH_CLIENT_ID)
        OVH_CLIENT_SECRET=$(admin_read ovh/OVH_CLIENT_SECRET)
        DESEC_API_TOKEN=$(admin_read desec/DESEC_API_TOKEN)
        export OVH_CLIENT_ID OVH_CLIENT_SECRET DESEC_API_TOKEN
        ;;
    netcup)
        # In the vault Personal, because the cluster must not read this token
        NETCUP_SCP_REFRESH_TOKEN=$(op read op://Personal/netcup-scp/NETCUP_SCP_REFRESH_TOKEN)
        TF_VAR_user_id=$(op read op://Personal/netcup-scp/NETCUP_SCP_USER_ID)
        export NETCUP_SCP_REFRESH_TOKEN TF_VAR_user_id
        ;;
    *)
        echo "unknown directory: ${directory}" >&2
        exit 1
        ;;
esac

tofu "$@"
