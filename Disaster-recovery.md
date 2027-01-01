# Disaster recovery

This document tells you how to restore the NAS and the cluster. Start with the part that you lost. The commands on the workstation are for the fish shell, and the commands on the NAS are for bash.

- If the NAS does not start, but its data disks are good, follow "Restore the NAS".
- If you lost the cluster, follow "Restore the cluster".
- If you lost both, restore the NAS first. Flux reads its manifests from the registry on the NAS.
- If you lost the data disks, read "If the data disks are lost" first.

Nobody tested a full recovery on the real hardware. The scripts in `opentofu` passed a test on an empty Debian 13 system. The Garage steps passed a test with three local containers.

## Where the data is

The NAS is a FriendlyELEC CM3588 with the address 172.16.20.7. Its operating system is on the eMMC, the memory chip on the board. The data is on four NVMe disks in a RAID 5 array. The array continues to operate after the loss of one disk.

| Data | Location | After a new installation of the NAS |
| --- | --- | --- |
| Media, photos, shared files | `/mnt/storage/Media`, `Photos`, `config`, `data` | Still there |
| Backups of the cluster volumes | `/mnt/storage/Volsync/kopiur` | Still there |
| S3 storage with the database backups | `/mnt/storage/garage` | Still there |
| Registry with the Flux manifests | `/mnt/storage/zot` | Still there |
| Configuration of nginx, Zot, Garage and certbot | eMMC | OpenTofu installs it |
| Certificates | eMMC | certbot requests new ones |
| Pi-hole configuration | eMMC | OpenTofu restores most of it |
| RAID, mounts and NFS configuration | eMMC | You restore it with this document |

The secrets are in 1Password. That includes the document `talsecret` with the root keys of the Talos cluster, see "Back up the Talos secrets". The OpenTofu states are in the cluster, and 1Password has a copy of each one in the vault `tofu-state`. The NAS and the offsite backup have the copies of the last night. See "The state" in [opentofu/README.md](opentofu/README.md#the-state).

## Restore the NAS

You need a workstation with this repository, `mise` and access to 1Password. Prepare it as described in "Secrets and state" in [opentofu/README.md](opentofu/README.md).

While the NAS is down, the cluster cannot get new manifests, NFS files or S3 objects. Pi-hole is also down. Set the DNS server of your workstation to `1.1.1.1` until Pi-hole operates again.

### Install the operating system

1. Install the Debian 13 image of FriendlyELEC for the CM3588 on the eMMC. Do not write to the NVMe disks, because they hold the data.
2. Log in to the NAS and turn off the overlay file system. With the overlay, changes to the system are not on the normal partition.

    ```sh
    echo "overlayfs=disable" | sudo tee /.init_wipedata
    sudo reboot
    ```

3. Make sure that your own user exists and can use `sudo` with a password.
4. If the password is new, change it in the item `nas` in the `Personal` vault of 1Password.
5. Install the packages:

    ```sh
    sudo apt update
    sudo apt full-upgrade
    sudo apt install nfs-kernel-server mdadm btrfs-progs rsyslog nginx curl jq sudo dnsutils unattended-upgrades
    ```

6. The image starts the old kernel of FriendlyELEC. The NAS used the kernel of Debian and another bootloader. The files and the steps for this are only on your workstation, in `~/Documents/cm3588-migration`. Its script expects the old partition ID, so read it first. Until the hooks of that step are in `/etc/kernel/postinst.d`, the module `kernel` of `host` stops with an error. The kernel hook and the board file overlay come from `overlay/install-overlay.sh`.

If you have a copy of the whole eMMC, write that to the eMMC instead. Then you can skip all of this.

### Set the address

The NAS gets its address from DHCP. The address must be 172.16.20.7, because the cluster nodes use it for DNS, NFS and the registry.

1. On the NAS, run `ip address show eth0` and read the hardware address after `link/ether`.
2. In the Omada controller, reserve 172.16.20.7 in the K8s network for that hardware address.
3. Restart the NAS.
4. On your workstation, remove the old host key with `ssh-keygen -R 172.16.20.7`.
5. Install your SSH key with `ssh-copy-id 172.16.20.7`. The OpenTofu configuration `host` turns off the password login later. Your workstation must then be in the management VLAN.

### Mount the data disks

Do not create a new array or a new file system. Both commands destroy the data.

1. On the NAS, start the existing array and read its state. The state must show four active disks, or three if one disk failed.

    ```sh
    sudo mdadm --assemble --scan
    cat /proc/mdstat
    ```

2. Save the array in the configuration, so that it starts at boot. The UUID of the array is `311bbc25:596fb8e2:cf7da5ca:ffacb569`.

    ```sh
    sudo mdadm --detail --scan | sudo tee -a /etc/mdadm/mdadm.conf
    sudo update-initramfs -u
    ```

3. Add the file system and the NFS directories to `/etc/fstab`, and mount them.

    ```sh
    sudo mkdir -p /mnt/storage /exports/{config,Media,Photos,data,Volsync}
    sudo tee -a /etc/fstab <<'EOF'
    UUID=0f534007-59d8-42ee-b10e-c142cb46611a /mnt/storage btrfs defaults,nosuid,nodev 0 0
    /mnt/storage/config  /exports/config  none defaults,bind,nosuid,nodev 0 0
    /mnt/storage/Media   /exports/Media   none defaults,bind,nosuid,nodev 0 0
    /mnt/storage/Photos  /exports/Photos  none defaults,bind,nosuid,nodev 0 0
    /mnt/storage/data    /exports/data    none defaults,bind,nosuid,nodev 0 0
    /mnt/storage/Volsync /exports/Volsync none defaults,bind,nosuid,nodev 0 0
    EOF
    sudo systemctl daemon-reload
    sudo mount -a
    ```

4. Make sure that `ls /exports/*` shows your files.

### Share the files with NFS

1. On your workstation, in this repository, copy the list of shares to the NAS. OpenTofu installs the same file later.

    ```sh
    scp opentofu/host/files/nfs/exports 172.16.20.7:/tmp/exports
    ```

    Then install it on the NAS. You load it in step 6.

    ```sh
    sudo install -m 0644 -o root -g root /tmp/exports /etc/exports
    ```

    The clients are the three Kubernetes nodes and the management VLAN (Mgmt, VLAN 99, 172.16.99.0/24), where the admin workstation is. Home Assistant (172.16.10.24) gets only its backups and read-only Media. Do not add the default LAN, `*` or a wider range, because NFS trusts the client address and the user number that the client sends. Only the admin workstation 172.16.99.10 has `no_root_squash`, so only root there has root access to the files. If the workstation gets another address, change it in `opentofu/host/files/nfs/exports`. The Garage data is in `/mnt/storage/garage`, outside the exports, so no share shows it. A client with root can still reach it through an export of the array that has `no_subtree_check`, because it can take the user number of Garage.

2. Close the folders below the bind mounts of `data`, `config`, `Photos` and `Volsync`. Home Assistant mounts the NFSv4 root `/exports`. Without `crossmnt`, the NFS server shows Home Assistant the folders below these mounts, not the mounts. With mode 000 and no content, those folders show nothing. A bind mount of `/` shows the folders below the mounts:

    ```sh
    sudo mkdir -p /mnt/root-view && sudo mount --bind / /mnt/root-view
    ls -A /mnt/root-view/exports/{data,config,Photos,Volsync}
    sudo chmod 000 /mnt/root-view/exports/{data,config,Photos,Volsync}
    sudo umount /mnt/root-view
    ```

    If `ls` shows a file, move it to the array before the `chmod`. Never add `crossmnt` or `nohide` to the line of 172.16.10.24, because then Home Assistant can enter the four shares.

3. Create the user and the folder for the Home Assistant backups. The backups are in an image with its own file system, because an NFS export is no boundary inside a file system. The number 989 is in the list of shares. If another user or group has it, take a free number, and change `anonuid` and `anongid` in `opentofu/host/files/nfs/exports` and in `/etc/exports`.

    ```sh
    sudo groupadd --system --gid 989 ha-backup
    sudo useradd --system --uid 989 --gid 989 --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin ha-backup
    sudo install -d -m 0700 /mnt/storage/home-assistant
    sudo mkdir -p /exports/home-assistant
    ```

4. If `/mnt/storage/home-assistant/backups.img` does not exist, create an empty image. These commands destroy an image that exists.

    ```sh
    sudo truncate -s 1T /mnt/storage/home-assistant/backups.img
    sudo mkfs.ext4 -m 0 -T largefile -L ha-backups /mnt/storage/home-assistant/backups.img
    ```

5. Mount the image.

    ```sh
    echo "/mnt/storage/home-assistant/backups.img /exports/home-assistant ext4 loop,nofail,nosuid,nodev,noexec,noatime,discard,x-systemd.requires-mounts-for=/mnt/storage,x-systemd.before=nfs-server.service 0 0" | sudo tee -a /etc/fstab
    sudo systemctl daemon-reload
    sudo mount /exports/home-assistant
    sudo chown -R ha-backup:ha-backup /exports/home-assistant
    sudo chmod 0700 /exports/home-assistant
    ```

6. Create and mount the image for the Git repositories of Arbinel, and load the shares. If `/mnt/storage/git/repositories.img` exists, skip the commands `truncate` and `mkfs.ext4`, because they destroy it.

    ```sh
    sudo install -d -m 0700 /mnt/storage/git
    sudo install -d -m 0000 /exports/git
    sudo truncate -s 100G /mnt/storage/git/repositories.img
    sudo mkfs.ext4 -m 0 -L git /mnt/storage/git/repositories.img
    echo "/mnt/storage/git/repositories.img /exports/git ext4 loop,nofail,nosuid,nodev,noatime,discard,x-systemd.requires-mounts-for=/mnt/storage,x-systemd.before=nfs-server.service 0 0" | sudo tee -a /etc/fstab
    sudo systemctl daemon-reload
    sudo mount /exports/git
    sudo chown 2000:2000 /exports/git
    sudo chmod 0700 /exports/git
    sudo exportfs -ra
    ```

7. On the NAS, run `sudo exportfs -s`. The list must show `/exports`, the five shares, `/exports/home-assistant` and `/exports/git`.
8. On your workstation, mount the NFSv4 root and look at it. The list must show the names of the shares. `showmount` does not work, because the NAS offers only NFSv4 after the next steps.

    ```sh
    sudo mount -t nfs4 -o ro 172.16.20.7:/ /mnt
    ls /mnt
    sudo umount /mnt
    ```

### Install Pi-hole

OpenTofu changes and updates Pi-hole, but it does not install it.

1. Install Pi-hole with the [official instructions](https://docs.pi-hole.net/main/basic-install/). Select `eth0` and any upstream server, because OpenTofu replaces the upstream servers later.
2. On the NAS, set the web port and the domain. nginx uses ports 80 and 443 and passes the requests to port 81 on localhost. OpenTofu sets the same values later.

    ```sh
    sudo pihole-FTL --config webserver.port '127.0.0.1:81o'
    sudo pihole-FTL --config webserver.domain pihole.rphilipsen.nl
    ```

3. Run `sudo pihole setpassword`. Enter the value of `PIHOLE_PASSWORD` from the item `pihole` in the `Kubernetes` vault.
4. Add the names of the registry. The cluster adds the other local names later, but it needs these names to start. Flux reads its manifests from `manifests.rphilipsen.nl`.

    ```sh
    sudo pihole-FTL --config dns.hosts '["172.16.20.7 registry.rphilipsen.nl", "172.16.20.7 manifests.rphilipsen.nl"]'
    ```

The groups and clients of Pi-hole are not in this repository. If you use them, create them again on the web page.

### Install the services

1. If the cluster operates, stop OpenTofu in the cluster first, so that it does not run at the same time:

    ```sh
    flux -n tofu-services suspend kustomization tofu-services
    flux -n tofu-pihole suspend kustomization tofu-pihole
    kubectl -n tofu-services patch terraform services --type=merge -p '{"spec":{"suspend":true}}'
    kubectl -n tofu-pihole patch terraform pihole --type=merge -p '{"spec":{"suspend":true}}'
    ```

2. On your workstation, go to the directory `opentofu` in this repository.
3. Start `host` and `services` with an empty state. With the old state, OpenTofu reports no changes and installs nothing. The copies in 1Password stay until the new state replaces them.

    If the cluster operates, save the old states and delete them in the cluster:

    ```sh
    umask 077
    mkdir -p ../.private/tofu-state
    ./workstation.sh host init
    ./workstation.sh services init
    ./workstation.sh host state pull > ../.private/tofu-state/host-old.tfstate
    ./workstation.sh services state pull > ../.private/tofu-state/services-old.tfstate
    kubectl -n tofu-workstation delete secret tfstate-default-host
    kubectl -n tofu-services delete secret tfstate-default-services
    ```

    If the cluster does not operate, use local states. Follow "Work without the cluster" in [opentofu/README.md](opentofu/README.md#work-without-the-cluster) for `host`, `services` and `pihole`. Do its step 1 for all three. Do step 2, which gets the old state from 1Password, only for `pihole`.

4. Keep the state of `pihole`. OpenTofu compares it with the new Pi-hole and creates what is missing.
5. Apply the three directories in this order. If the cluster operates, leave out the two `pihole` commands, because the cluster restores Pi-hole in the next step. If you use local states, add `-reconfigure` after each `init`.

    ```sh
    ./workstation.sh host init
    ./workstation.sh host apply
    ./workstation.sh services init
    ./workstation.sh services apply
    ./workstation.sh pihole init
    ./workstation.sh pihole apply
    ```

6. If the cluster operates, start OpenTofu in the cluster again:

    ```sh
    kubectl -n tofu-services patch terraform services --type=merge -p '{"spec":{"suspend":false}}'
    kubectl -n tofu-pihole patch terraform pihole --type=merge -p '{"spec":{"suspend":false}}'
    flux -n tofu-services resume kustomization tofu-services
    flux -n tofu-pihole resume kustomization tofu-pihole
    ```

`host` also turns off NFSv3, but only from the next start of the NFS server. Reboot the NAS after you apply all directories. Then do the checks in "Only NFSv4" in `opentofu/README.md`.

`host` creates the users and the systemd units. `services` installs Zot and Garage, requests a certificate for each site, and installs the nginx sites. The certificates take about six minutes. The existing data of Zot and Garage stays.

If you also lost the state of `pihole`, apply it to the new Pi-hole without the variable `import_pihole`. That variable is only for a Pi-hole that still has its lists.

After the installation, run `sudo pihole -g` on the NAS to download the block lists.

### Make sure that the NAS operates

1. On the NAS, run `systemctl --failed`. The list must be empty, except for `lightdm`. The NAS does not need this graphical login screen.
2. On your workstation, run `dig @172.16.20.7 registry.rphilipsen.nl +short`. The answer must be `172.16.20.7`.
3. Run `curl -s -o /dev/null -w '%{http_code}\n' https://registry.rphilipsen.nl/v2/`. The answer must be `200`.
4. On the NAS, run `garage status`. If the cluster operates, the list must show three healthy nodes.
5. If the cluster operates, run `flux get sources oci -A` on your workstation. The source `flux-system` must be ready.

The host key of the NAS is new. Read it with `ssh-keyscan -t ed25519 172.16.20.7` and replace the old key in `kubernetes/apps/tofu/tofu-services/stack/externalsecret.yaml`. Until then, OpenTofu in the cluster cannot log in to the NAS.

## Restore the cluster

The NAS must operate first. Flux needs the registry on the NAS, and the apps need NFS and Garage.

1. Read this section to the end before you start Flux. Two parts need attention before that, see "Change the manifests before Flux starts".
2. Follow [Setup.md](Setup.md) from "Prepare the workstation" to the end of "Install Talos". Use the Talos secrets from 1Password and do not create new ones.
3. Do steps 1 and 2 of "Install the apps" in `Setup.md`. The script `scripts/bootstrap-apps.sh` starts Flux.
4. Wait until the pods `garage-0` and `garage-1` run:

    ```fish
    kubectl -n storage get pods --watch
    ```

5. Follow "Restore Garage" immediately. The databases cannot start without it.
6. Follow "Restore the databases" and "Restore the volumes".
7. Follow "Make sure that the cluster operates" in `Setup.md`.

### Change the manifests before Flux starts

Flux reads the signed manifests from the registry, and not your local files. While the cluster is down, Forgejo and the runners are down too. To publish a change, commit it on your local `main` and follow "Publish from a workstation" in [opentofu/README.md](opentofu/README.md#publish-from-a-workstation).

Read these two points before you run `scripts/bootstrap-apps.sh`:

- The OpenTofu states in the cluster are lost. No stack runs until its state exists. When Flux has created the namespaces `tofu-*`, put the states back. If you used local states for the NAS, those are the newest, so follow the second part of "Work without the cluster" in [opentofu/README.md](opentofu/README.md#work-without-the-cluster). For all others, follow "Restore a state" in [opentofu/README.md](opentofu/README.md#restore-a-state). This needs no change of the manifests. Only if a state and all its copies are lost, create an empty one. An empty state is safe for `services`, `lldap` and `ovh`: `services` applies everything again, which changes no data, and the other two adopt what exists. If you want to start `pihole` with an empty state, set `import_pihole` to `true` in `kubernetes/apps/tofu/tofu-pihole/stack/terraform.yaml`. After the first run, set it to `false` again.
- The database `pg-memini` starts empty, because its manifest uses `initdb`. To restore it, change `bootstrap` in `kubernetes/apps/ai/cnpg/app/cluster.yaml`. Use the `recovery` and `externalClusters` parts of `kubernetes/apps/database/cloudnative-pg/cluster/cluster.yaml` as the example.

### Back up the Talos secrets

The file `talos/talsecret.yaml` holds the root keys of the cluster in plain text, and Git ignores it. Without it, you cannot build the configuration of the nodes for the existing cluster. Keep one copy in the 1Password document `talsecret` in the `Kubernetes` vault. Do not keep other copies, for example in cloud storage or in a chat.

Make sure that the copy exists. The command must show `present`:

```fish
op document get talsecret --vault Kubernetes --out-file /dev/null; and echo present
```

Do not run `talosctl gen secrets` again, because new secrets do not match the running cluster. If the copy is missing, create it from the file:

```fish
op document create talos/talsecret.yaml --vault Kubernetes --title talsecret
```

If the file changes, replace the document and do not create a second one:

```fish
op document edit talsecret talos/talsecret.yaml --vault Kubernetes
```

Restore the file on a new workstation:

```fish
op document get talsecret --vault Kubernetes --out-file talos/talsecret.yaml
chmod 600 talos/talsecret.yaml
```

### Recreate the key that Flux uses for the manifests

Flux accepts our manifests only with a signature of our key. It reads the public key from the Secret `manifests-signing-key` in the namespace `flux-system`. The manifests contain this Secret, and `scripts/bootstrap-apps.sh` creates it on a new cluster. If the Secret is lost or wrong on a running cluster, the source `flux-system` reports `failed to verify the signature`. Flux cannot repair this, because it cannot read new manifests. Create the Secret by hand, from the root of this repository:

```sh
kubectl --namespace flux-system create secret generic manifests-signing-key \
    --from-file=cosign.pub=kubernetes/components/manifests-signing-key/cosign.pub \
    --dry-run=client --output=yaml \
    | kubectl apply --server-side --force-conflicts --filename -
flux reconcile source oci flux-system
```

The private key is in the 1Password item `home-ops-manifests-signing` in the vault `Kubernetes-admin`.

### Recreate the 1Password Connect secret

External Secrets reads every other secret from 1Password through 1Password Connect. Connect needs the Secret `onepassword-connect-secret` in the namespace `external-secrets`, and Flux does not create that Secret. `scripts/bootstrap-apps.sh` creates it from the 1Password item `1pwconnect` in the vault `Kubernetes-admin`. If the Secret is lost on a running cluster, create it by hand.

The item has three fields. `credentials` is the `1password-credentials.json` of the Connect server. `token` is the access token for the vault `Kubernetes` only, for the store `onepassword-connect`. `admin_token` is the access token for the vaults `Kubernetes-admin` and `Kubernetes`, for the store `onepassword-connect-admin`. A third store, `onepassword-tofu-state`, writes the copies of the OpenTofu states. Its token is the field `token` of the item `tofu-state-connect` in the vault `Kubernetes-admin`. It can read and write only the vault `tofu-state`. External Secrets reads that token itself, so this Secret does not contain it. The stores accept only the namespaces in their `spec.conditions` list. A new namespace that reads from 1Password must be added to the list of the right store in `kubernetes/apps/external-secrets/onepassword-connect/app/clustersecretstore.yaml`.

Do not keep a copy of this Secret in a file on disk. 1Password is the only copy.

1. Sign in to the 1Password CLI on your workstation, and make sure that you can read the item:

    ```sh
    op item get 1pwconnect --vault Kubernetes-admin --fields label=credentials,label=token,label=admin_token --format json >/dev/null && echo ok
    ```

2. Create the Secret. Keep `--no-newline`, because with a newline at the end, Connect rejects the token. Keep `--fifo`, because without it, fish writes the values to a file on disk. The values do not appear in the shell history or in the process list.

    ```fish
    kubectl --namespace external-secrets create secret generic onepassword-connect-secret \
        --from-file=1pw_credentials_json=(op read --no-newline op://Kubernetes-admin/1pwconnect/credentials | psub --fifo) \
        --from-file=token=(op read --no-newline op://Kubernetes-admin/1pwconnect/token | psub --fifo) \
        --from-file=admin_token=(op read --no-newline op://Kubernetes-admin/1pwconnect/admin_token | psub --fifo) \
        --dry-run=client --output=yaml \
        | kubectl apply --server-side --filename -
    ```

3. Restart Connect so that it reads the new Secret:

    ```sh
    kubectl --namespace external-secrets rollout restart deployment onepassword-connect
    ```

4. Make sure that the stores are ready. The `READY` column must show `True` for both:

    ```sh
    kubectl get clustersecretstore onepassword-connect onepassword-connect-admin
    ```

If you replace the Connect server in 1Password, put the new `1password-credentials.json` content in the field `credentials` of the item `1pwconnect`. Give the new server access to these two vaults and to the vault `tofu-state`, and make three new tokens: one with read and write access for the vault `tofu-state` in the field `token` of the item `tofu-state-connect`, one for the vault `Kubernetes` in the field `token`, and one for the vaults `Kubernetes-admin` and `Kubernetes` in the field `admin_token`. Then do steps 2 to 4.

### Restore Garage

Garage is the S3 storage. It keeps three copies of all data: one on the NAS, one in the pod `garage-0` and one in the pod `garage-1`. The pods use local disks, so a new cluster starts with two empty nodes. One node cannot answer requests alone, because Garage needs two of the three.

These steps are for the loss of both pods. If only one pod lost its data, replace only that node, and leave out `--allow-missing-data` in step 6. Do not use that flag if an old node can still come back, because you can lose the newest data.

1. On your workstation, read the IDs of the new nodes:

    ```fish
    for pod in garage-0 garage-1
        kubectl -n storage exec $pod -c app -- /garage -c /etc/garage/garage.toml node id -q
    end
    ```

2. On the NAS, connect to both nodes. Replace `<id-0>` and `<id-1>` with the part of each ID before the `@`.

    ```sh
    garage node connect <id-0>@172.16.21.90:3901
    garage node connect <id-1>@172.16.21.91:3901
    ```

3. Run `garage status`. The new nodes show `NO ROLE ASSIGNED`. Write down the IDs of the two old nodes in the zones `alpha` and `beta`.
4. Give the new nodes the place of the old nodes:

    ```sh
    garage layout assign <id-0> --replace <old-id-alpha> -z alpha -c 100G
    garage layout assign <id-1> --replace <old-id-beta> -z beta -c 100G
    garage layout show
    ```

5. Make sure that the new layout shows the zones `nas`, `alpha` and `beta`. Then run the `garage layout apply --version <number>` command that `garage layout show` printed.
6. Tell Garage not to wait for the two old nodes. Use the same version number.

    ```sh
    garage layout skip-dead-nodes --version <number> --allow-missing-data
    ```

7. Copy the keys and buckets, and then the objects. The first command can take five minutes. An error for the ID of an old node is normal.

    ```sh
    garage repair -a --yes tables
    garage repair -a --yes blocks
    ```

8. Wait at least 15 minutes, and then run `garage stats -a`. Garage starts to copy the objects about ten minutes after step 7. The copy is complete when the `resync queue length` of each node is 0 or close to 0. Do not stop Garage on the NAS before that, because it has the only complete copy.

The [Garage documentation](https://garagehq.deuxfleurs.fr/documentation/operations/recovering/) describes the replacement of one node. It does not describe step 6.

### Restore the databases

CloudNativePG, the Postgres operator, makes backups in Garage.

- `postgres` and `immich-postgres` restore themselves from the last backup when Flux creates them. If they started before Garage operated, they try again.
- `pg-memini` starts empty, unless you changed its manifest first. See "Change the manifests before Flux starts".

To see the state, run `kubectl get clusters.postgresql.cnpg.io -A`.

#### Find the correct bucket

Each cluster has its own bucket and its own key: `pg-backup-memini`, `pg-backup-postgres` and `pg-backup-immich`. The `destinationPath` of the `ObjectStore` of a cluster shows its bucket. The folder in the bucket is the `serverName` of the cluster. A bucket keeps the backups and the WAL files (the log of all changes) of the last 17 days.

The old shared bucket `pg-backup` is gone. A restore to a time before 2026-12-17 is not possible from Garage. The daily dumps of kopiur do not use Garage, so they are a second source.

#### Restore Tranquil PDS

After a rebuild, create no new PDS account, because `ron.rphilipsen.nl` lives in the restored database and the 1Password items `tranquil-pds` and `tranquil-pds-recovery-key`. Follow [RESTORE.md of Tranquil PDS](kubernetes/apps/social/tranquil-pds/RESTORE.md).

### Restore the volumes

kopiur, the backup operator, makes a backup of the application volumes each hour. It writes them to the NAS with NFS, so it does not need Garage. Each application has its own repository and its own password. The cluster gets the passwords from 1Password.

Volumes with a `Restore` resource get the last backup when Flux creates them. If there is no backup, the volume stays in the state `Pending`, so an application never starts with an empty volume. Run `kubectl get restores.kopiur.home-operations.com -A` to see them.

These volumes have a backup, but no automatic restore:

- Grafana: `observability/grafana-pvc`
- SPIRE: `spiffe/spire-data-spire-server-0`
- The two kiosks: `grayjay-desktop/config-grayjay-desktop-0` and `config-grayjay-desktop-1`

This example restores Grafana:

1. Stop the Grafana pod. Suspend its Flux resources first, because Flux starts the pod again.
2. Apply this resource:

    ```yaml
    apiVersion: kopiur.home-operations.com/v1alpha1
    kind: Restore
    metadata:
      name: grafana-manual
      namespace: observability
    spec:
      repository:
        kind: Repository
        name: grafana
      source:
        fromPolicy:
          name: grafana
      target:
        pvcRef:
          name: grafana-pvc
      policy:
        onMissingSnapshot: Fail
    ```

3. Wait until `kubectl -n observability get restores.kopiur.home-operations.com grafana-manual` shows `Completed`.
4. Delete the resource, and resume the Flux resources.

A backup runs each hour. If the new empty volume already has a backup, add `asOf` below `name: grafana`, with a time before the failure, for example `asOf: "2026-12-01T00:00:00Z"`.

The other local volumes have no backup in kopiur. Examples are the logs, the traces and the workspace of Turnstone.

#### Restore the Git repositories

The Git repositories of Arbinel are on the NFS share `/git` and not in a local volume. The volume `forgejo/forgejo-git` is this share. The issues, pull requests and accounts are in the database `forgejo`.

If the share is empty but the database is not, Arbinel does not become ready. Restore the share:

1. Suspend the Flux Kustomization and the HelmRelease `forgejo` in the namespace `forgejo`, and scale the Deployment `forgejo` to 0.
2. Apply the resource from the example above, with these values: the namespace `forgejo`, the repository `forgejo`, the policy `forgejo-git` and the volume `forgejo-git`.
3. Wait until the restore shows `Completed`, and delete the resource.
4. If the Garage bucket `arbinel` is empty, copy the content of `/exports/git/bucket` on the NAS to this bucket. This folder holds the attachments, the avatars and the LFS files. The logs and artifacts of Actions have no backup.
5. Resume the Flux resources.

## If the data disks are lost

One failed disk does not stop the array. Replace the disk, and add the new one with `sudo mdadm --manage /dev/md0 --add /dev/<new-disk>`. Make sure that you use the correct device, because the command overwrites it. `/proc/mdstat` shows the progress.

If two or more disks fail, the data on the array is lost. Each night, kopiur copies the newest backup of each cluster volume that has one, the database dumps, the photos and the OpenTofu states to a Hetzner Storage Box. The copy is the `ClusterRepository` `offsite`. The media and the other shared files have no copy outside the NAS.

If the cluster still operates, do not delete its volumes. Their application data is newer than the copy on the Storage Box. The two Garage pods also still have all S3 objects, with the database backups.

1. Create a new array and a btrfs file system, and write down the new UUID.
2. Follow "Restore the NAS" with the new UUID. Create the five directories in `/mnt/storage` before you mount the NFS directories.
3. Garage on the NAS now has a new ID. Follow "Restore Garage" for the zone `nas` with the address 172.16.20.7, but run the commands in the pod `garage-0`. Use `kubectl -n storage exec garage-0 -c app -- /garage -c /etc/garage/garage.toml` in place of `garage`. Leave out `--allow-missing-data` in step 6.
4. The registry is empty. To fill it, run the workflow `publish-manifests.yaml` on `main` in Forgejo. If Forgejo is down, run the workflow on GitHub and approve it there. Both workflows need the runners in the cluster. If the cluster is down too, use "Publish from a workstation" in [opentofu/README.md](opentofu/README.md#publish-from-a-workstation).
5. Update the UUIDs in this document.

## Test the Home Assistant backup

Home Assistant runs on a Home Assistant Yellow and not in the cluster. Each night, it writes an encrypted backup to the NAS and to the Hetzner Storage Box. Each Sunday, the cluster downloads the newest backup from the Storage Box, restores it into containers and deletes them again. The containers can reach only the Storage Box. The test removes the login of Home Assistant for the Storage Box from the restored copy. The files are in `kubernetes/apps/home-assistant-restore`.

The test proves that the encryption key in 1Password is correct, and that the configuration, the history, the Matter network and the Thread network data are in the backup. It does not test these parts:

- the restore function of Home Assistant OS on a new Yellow
- the Zigbee and Thread radio
- the other apps
- the copy of the backup on the NAS

The item `home-assistant-restore` in the `Kubernetes` vault has the login of a read-only account of the Storage Box and the encryption key (`backup-password`). If you change the key in Home Assistant, change it there also.

To run the test now:

1. Start the test. In the log of the container `check`, each line is one check.

    ```sh
    kubectl -n home-assistant-restore create job --from=cronjob/restore-test restore-test-manual
    kubectl -n home-assistant-restore logs --follow --all-containers --pod-running-timeout=10m job/restore-test-manual
    ```

2. The cluster deletes the job 40 minutes after its end. After that, look for the namespace `home-assistant-restore` in the log store.

If the test says that the image is too old, merge the Renovate pull request that updates `ghcr.io/home-assistant/home-assistant` first.
