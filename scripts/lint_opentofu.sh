#!/usr/bin/env bash
# Lint the OpenTofu files. Needs no secrets and no access to the state.
set -Eeuo pipefail

cd "$(dirname "$(readlink -f "${0}")")/../opentofu"

tofu fmt -check -diff -recursive
tflint --recursive --config="${PWD}/.tflint.hcl"

# Each directory is a separate configuration. -backend=false leaves the state alone.
for directory in */; do
    echo "validate ${directory}"
    tofu -chdir="${directory}" init -backend=false -input=false -lockfile=readonly >/dev/null
    # The provider of lldap refuses to validate without a password
    LLDAP_PASSWORD=unused tofu -chdir="${directory}" validate
done
