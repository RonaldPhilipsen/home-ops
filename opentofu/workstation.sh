#!/usr/bin/env bash
# Run OpenTofu in "services" or "pihole" with the secrets from 1Password.
# Usage: workstation.sh <services|pihole> <arguments of tofu>...
set -Eeuo pipefail

directory="${1:?services or pihole}"
shift
cd "$(dirname "$(readlink -f "${0}")")/${directory}"

case "${directory}" in
    services)
        # The key of the user tofu stays in the memory of this agent
        eval "$(ssh-agent -s)" >/dev/null
        trap 'ssh-agent -k >/dev/null' EXIT
        op read 'op://Kubernetes/nas-tofu/private key?ssh-format=openssh' | ssh-add -q -
        TF_VAR_zot_oidc_client_secret=$(op read op://Kubernetes/zot/password)
        TF_VAR_cloudflare_api_token=$(op read op://Kubernetes/cloudflare/CLOUDFLARE_DNS_TOKEN)
        TF_VAR_garage_rpc_secret=$(op read op://Kubernetes/garage/GARAGE_RPC_SECRET)
        TF_VAR_garage_admin_token=$(op read op://Kubernetes/garage/GARAGE_ADMIN_TOKEN)
        TF_VAR_garage_metrics_token=$(op read op://Kubernetes/garage/GARAGE_METRICS_TOKEN)
        export TF_VAR_zot_oidc_client_secret TF_VAR_cloudflare_api_token \
            TF_VAR_garage_rpc_secret TF_VAR_garage_admin_token TF_VAR_garage_metrics_token
        ;;
    pihole)
        PIHOLE_PASSWORD=$(op read op://Kubernetes/pihole/PIHOLE_PASSWORD)
        export PIHOLE_PASSWORD
        ;;
    *)
        echo "unknown directory: ${directory}" >&2
        exit 1
        ;;
esac

tofu "$@"
