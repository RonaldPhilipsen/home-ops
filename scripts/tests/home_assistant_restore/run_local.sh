#!/usr/bin/env bash
# Run the restore test on this computer with podman. The network has an
# interface, as in a Kubernetes pod, but it leads nowhere.
# Usage: BACKUP_PASSWORD=... run_local.sh <backup.tar>
# The containers, their order and their user are the same as in the CronJob.
set -euo pipefail

backup=$(realpath "$1")
root=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
app=$root/kubernetes/apps/home-assistant-restore/restore-test/app
image() { grep -ohE "$1:[^ ]+" "$app/cronjob.yaml" | head -1; }
ha_image=${HA_IMAGE:-$(image ghcr.io/home-assistant/home-assistant)}
matter_image=${MATTER_IMAGE:-$(image ghcr.io/matter-js/matterjs-server)}

dir=$(mktemp -d)
pod=ha-restore-$$
cleanup() {
    [[ -n ${KEEP_LOGS:-} ]] && podman logs "$pod-ha" >"$KEEP_LOGS" 2>&1 || true
    podman pod rm --force --time 5 "$pod" >/dev/null 2>&1 || true
    podman network rm "$pod" >/dev/null 2>&1 || true
    podman unshare rm -rf "$dir"
}
trap cleanup EXIT
# As in Kubernetes, root owns the volume and the group of the pod can write.
# In "podman unshare", 1 is the root user of the containers and 0 their user.
podman unshare chown 1:0 "$dir"
podman unshare chmod 2777 "$dir"

podman network create --internal --disable-dns "$pod" >/dev/null
podman pod create --name "$pod" --network "$pod" --userns keep-id:uid=1000,gid=1000 >/dev/null
# Podman adds the user to /etc/passwd, but Kubernetes does not
ha=(podman run --passwd=false --pod "$pod" --user 1000:1000 --cap-drop all
    --security-opt label=disable --security-opt no-new-privileges
    -v "$app/resources:/scripts:ro" -v "$backup:/backup/backup.tar:ro"
)

"${ha[@]}" --rm -v "$dir:/data" -e TMPDIR=/data/work/tmp -e BACKUP_PASSWORD \
    --entrypoint python3 "$ha_image" /scripts/prepare.py
# These folders exist now, and the user of the containers owns them
ha+=(-v "$dir/config:/config" -v "$dir/matter:/matter" -v "$dir/otbr:/otbr"
    -v "$dir/ssl:/ssl" -v "$dir/work:/work" -e TMPDIR=/work/tmp -e HOME=/work/tmp)
"${ha[@]}" --rm --entrypoint sh "$ha_image" -c \
    'python3 -P -m homeassistant --config /config >/work/restore.log 2>&1 || true'
"${ha[@]}" --rm --entrypoint python3 "$ha_image" /scripts/adapt.py
podman run --passwd=false --pod "$pod" --name "$pod-matter" --detach --user 1000:1000 --cap-drop all \
    --security-opt label=disable -e LISTEN_ADDRESS=127.0.0.1 -e FABRIC_ID=2 -e VENDOR_ID=4939 -v "$dir/matter:/data" \
    "$matter_image" >/dev/null
"${ha[@]}" --name "$pod-ha" --detach --entrypoint python3 "$ha_image" \
    -P -m homeassistant --config /config >/dev/null
"${ha[@]}" --rm --entrypoint python3 "$ha_image" /scripts/check.py
