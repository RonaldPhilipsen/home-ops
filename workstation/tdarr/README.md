# Tdarr node on the desktop

The Tdarr server runs in the cluster. This folder installs the node `odin`,
which converts the films, on the desktop. The node uses the RX 7900 and reads
and replaces the films over the NAS mount `/mnt/Media`.

| Installed | Purpose |
| --- | --- |
| `mesa-va-drivers-freeworld` (RPM Fusion) | GPU driver with an H.265 encoder |
| User and group `tdarr`, ID 2000 | Owner of the films on the NAS |
| `/opt/tdarr-node/<version>`, link `current` | Tdarr, `dovi_tool`, `hdr10plus_tool`, `hdr-meta` |
| `/etc/NetworkManager/conf.d/50-wait-for-ethernet.conf` | Waits for the network cable at boot, so that the NAS mounts work |
| `/etc/tdarr-node.env` | API key, only root can read it |
| `/etc/systemd/system/tdarr-node.service` | The service |
| `/usr/local/bin/tdarr-gpu` | Pause, resume, stop, status |
| `/var/lib/tdarr-node` | Settings, logs and work files. The service creates it |

## Install

1. Make sure that the Tdarr server runs and that 1Password is unlocked.
2. If a system update waits for a restart of the desktop, install that update
   first. The driver install cancels it.
3. Run `./install.sh` as your own user. It checks everything first and asks
   before each change.
4. Restart the desktop. The network setting starts to work then.
5. Run `tdarr-gpu status`. It must show `Service: active` and `Paused: false`.

If you answer no, the script stops. Run it again to continue.

## Update

The server and the node must have the same version. After Renovate opens the pull
request for a new version:

1. In that branch, go to `workstation/tdarr` and get the new checksum. If the
   download fails, the command shows only an error:

   ```sh
   bash -c 'set -o pipefail; source ./versions.env; sum=$(curl -fsSL "$TDARR_URL" | sha256sum) && echo "${sum%% *}"'
   ```

2. Write it to `TDARR_SHA256` in `versions.env`. Push the change and merge.
3. Pull `main` and run `./install.sh`.

Between the merge and step 3, the node does not work. It logs that the versions
do not match and tries again.

The script keeps the old version folder. To go back, revert the pull request and
run `./install.sh` again. Delete folders that you do not need any more by hand.

## Pause and stop

- `tdarr-gpu pause`: the current film continues, no new film starts. The pause
  stays after a restart, until `tdarr-gpu resume`.
- `tdarr-gpu stop`: the GPU is free at once. The current film starts again later.
  The service starts again at the next start of the desktop, or with
  `sudo systemctl start tdarr-node`.

## The NAS

The service only starts when `/mnt/Media/Movies` and `/mnt/Media/TV` are on the
NAS. If they are not, it tries to mount them and to start again every 30 seconds.

If you unmount or mount `/mnt/Media` by hand while the service runs, the service
keeps the old mount. Run `sudo systemctl restart tdarr-node` after that.

## The node does not connect

1. Run `tdarr-gpu status`.
2. Look at the log: `journalctl -u tdarr-node -n 50`.

| Log | Action |
| --- | --- |
| `is not on the NAS` | Run `systemctl status mnt-Media.mount`. Check the network cable and the NAS |
| `Connection refused` or a timeout | Check that the server runs in the cluster |
| `401 Unauthorized` | The key is wrong. Run `./install.sh` again |
| `does not match Server version` | Do the steps in Update |

## Uninstall

```sh
sudo systemctl disable --now tdarr-node
sudo rm /etc/systemd/system/tdarr-node.service /etc/tdarr-node.env /usr/local/bin/tdarr-gpu
sudo rm -r /opt/tdarr-node /var/lib/tdarr-node
sudo systemctl daemon-reload
sudo userdel tdarr
```

Keep the network setting and the driver: the NAS mounts and other programs use
them.
