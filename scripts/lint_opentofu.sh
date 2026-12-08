#!/usr/bin/env bash
# Lint the OpenTofu files. Needs no secrets and no access to the state.
set -Eeuo pipefail

cd "$(dirname "$(readlink -f "${0}")")/../opentofu"

tofu fmt -check -diff -recursive
tflint --recursive --config="${PWD}/.tflint.hcl"

# Each directory is a root. -backend=false leaves the state alone.
for root in */; do
    echo "validate ${root}"
    tofu -chdir="${root}" init -backend=false -input=false -lockfile=readonly >/dev/null
    tofu -chdir="${root}" validate
done
