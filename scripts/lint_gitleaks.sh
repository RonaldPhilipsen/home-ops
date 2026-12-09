#!/usr/bin/env bash
# Scan the new commits for secrets with gitleaks.
#
# Only the commits of the change are scanned. The history holds one Talos
# configuration that leaked and was rotated afterwards. A scan of the full
# history would fail on that commit for ever.
#
# Input, from the environment:
#   GITLEAKS_BASE  first commit that is already known (exclusive)
#   GITLEAKS_HEAD  last commit to scan (default: HEAD)
set -euo pipefail

head="${GITLEAKS_HEAD:-HEAD}"
base="${GITLEAKS_BASE:-}"

# A push that creates a branch has an all-zero base: scan only the last commit.
if [[ -z "${base}" || "${base}" =~ ^0+$ ]]; then
  base="${head}~1"
fi

gitleaks git --no-banner --redact --verbose --log-opts="${base}..${head}"
