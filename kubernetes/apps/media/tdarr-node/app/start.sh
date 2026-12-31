#!/usr/bin/env bash
# Checks the library, empties the work folder and starts the node.
set -euo pipefail

work=/var/lib/tdarr-node/work

# Never start on a local or an empty folder: Tdarr would report the films as gone
for dir in /mnt/Media/Movies /mnt/Media/TV; do
  if [[ $(findmnt -n -o FSTYPE -T "$dir") != nfs4 ]]; then
    echo "$dir is not on the NAS. The node does not start. Kubernetes tries again." >&2
    exit 1
  fi
  if [[ -z $(find "$dir" -mindepth 1 -maxdepth 1 -print -quit) ]]; then
    echo "$dir is empty. The node does not start. Kubernetes tries again." >&2
    exit 1
  fi
done

# An emptyDir stays when only the container restarts. Without this, the files
# of each stopped job stay too, until the pod reaches its size limit.
find "$work" -mindepth 1 -delete

# New films get the same file mode as on the desktop
umask 0002
# Without catatonit, finished processes stay until the pod reaches its process
# limit
exec /usr/bin/catatonit -- /app/Tdarr_Node/Tdarr_Node
