#!/bin/sh
# Copy the files to the NAS and run the deployment script of one service there.
# This also runs in the runner image of tofu-controller, which has no bash, jq or
# curl. All other work belongs in the scripts on the NAS.
set -eu

remote() { ssh -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=15 -o UpdateHostKeys=no "${NAS_HOST}" "$@"; }

dir=$(remote mktemp -d)
trap 'remote rm -rf "${dir}"' EXIT

tar -C "${FILES}" -cf - lib.sh "${SERVICE}" | remote tar -xf - -C "${dir}"
# The secrets go through stdin, so they are not in a process list. Only tofu and
# root can read the temporary directory.
printf '%s' "${SETTINGS}" | remote "umask 077; cat > '${dir}/settings.json'"
remote bash "${dir}/${SERVICE}/deploy.sh"
