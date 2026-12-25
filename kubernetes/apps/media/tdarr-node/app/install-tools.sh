#!/usr/bin/env bash
# The init container: puts the tools that the node image does not have in
# /tools. The checksums protect the node from a changed download.
set -euo pipefail

here=$(dirname -- "${BASH_SOURCE[0]}")
tools=${1:-/tools}
# shellcheck source=versions.env
source "$here/versions.env"

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

install_tool() { # NAME URL SHA256
  echo "Download $2"
  curl -fsSL --proto '=https' --retry 3 -o "$work/$1.tar.gz" "$2"
  echo "$3  $work/$1.tar.gz" | sha256sum --check --status || {
    echo "Wrong checksum for $2" >&2
    exit 1
  }
  tar -xzf "$work/$1.tar.gz" -C "$work" --no-same-owner "./$1"
  install -m 755 "$work/$1" "$tools/$1"
}

install_tool dovi_tool "$DOVI_TOOL_URL" "$DOVI_TOOL_SHA256"
install_tool hdr10plus_tool "$HDR10PLUS_TOOL_URL" "$HDR10PLUS_TOOL_SHA256"
install -m 755 "$here/hdr-meta" "$tools/hdr-meta"
