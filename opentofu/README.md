# OpenTofu

This directory holds the OpenTofu configuration for the NAS, 172.16.20.7, for the groups in LLDAP, for the domains at OVH, and for the firewall of the VPS at netcup. Each subdirectory is a separate configuration with its own state:

| Directory | Content | Access |
| --- | --- | --- |
| `host` | Users, sudo rules, systemd units, `nginx.conf`, directories, log2ram, the place of the Pi-hole databases and of the apt cache, the SSH server, the mount options of the shares, the NFS exports, the firewall, the IPv6 router | Your SSH user and your sudo password |
| `services` | Zot and Garage with their configuration, the certificates, the nginx sites, updates of Pi-hole | SSH user `tofu` |
| `pihole` | The Pi-hole settings | The Pi-hole API |
| `lldap` | The LLDAP groups and their members | The LLDAP API, as the user `admin` |
| `ovh` | The name servers and DS records of the domains at OVH, the zones at deSEC | The OVH API, as a service account, and the deSEC API |
| `netcup` | The firewall policy `public` of the VPS | The SCP API of netcup, with your own login |

## Runs in the cluster

tofu-controller runs OpenTofu in the cluster. Each stack has its own namespace with its own controller: `tofu-services`, `tofu-pihole`, `tofu-lldap` and `tofu-ovh`. The manifests are in `kubernetes/apps/tofu`, and the shared parts are in `kubernetes/components/tofu-stack`. The controllers read `services`, `pihole`, `lldap` and `ovh` from the same signed artifact as Flux. They never run `host`, because the cluster must not have your sudo password. They never run `netcup`, because the token for it has full access to the VPS.

After a merge to `main`, the controller makes a plan and applies it without approval. If a run fails, the Flux Kustomization with the name of the namespace fails and sends an alert. To see the status of all stacks and the last plan of one stack, run these commands:

```sh
kubectl get terraforms -A
kubectl -n tofu-services get configmap tfplan-default-services -o jsonpath='{.data.tfplan}'
```

The runner of a stack can read every secret in its namespace, but no secret of another stack. So keep other secrets out of these namespaces.

### Run a stack from your workstation

Your workstation uses the same state and the same lock as the controller, so both can run the same stack. If one of them runs, the other stops with `Error acquiring the state lock` and changes nothing. The controller tries again by itself.

First pull `main`. With an older copy, your run puts older settings back.

```sh
cd opentofu
./workstation.sh services init
./workstation.sh services plan
```

`workstation.sh` does not stop the controller. For a run with the content of `main`, the lock is enough. If you apply a change that is not merged, the controller reverts it within an hour. So suspend the stack before such a change, and continue after the merge. Also suspend a stack during work on the NAS. Suspend both levels, because Flux otherwise removes the suspension from the `Terraform` resource.

```sh
flux -n tofu-services suspend kustomization tofu-services
kubectl -n tofu-services patch terraform services --type=merge -p '{"spec":{"suspend":true}}'
```

To continue, set `suspend` to `false` in the second command, and then run `flux -n tofu-services resume kustomization tofu-services`. For another stack, use its name in both commands.

If a run was killed, its lock stays. Make sure that nothing runs, and then use the ID from the error message:

```sh
./workstation.sh services force-unlock <ID>
```

## The state

Each state is a secret in the cluster, and the lock is a Lease with the name `lock-` and the name of the secret:

| Directory | Namespace | Secret | Who runs it |
| --- | --- | --- | --- |
| `host` | `tofu-workstation` | `tfstate-default-host` | Only you |
| `netcup` | `tofu-workstation` | `tfstate-default-netcup` | Only you |
| `services` | `tofu-services` | `tfstate-default-services` | The controller and you |
| `pihole` | `tofu-pihole` | `tfstate-default-pihole` | The controller and you |
| `lldap` | `tofu-lldap` | `tfstate-default-lldap` | The controller and you |
| `ovh` | `tofu-ovh` | `tfstate-default-ovh` | The controller and you |

The file `backend.tf` in each directory names the secret. OpenTofu on your workstation logs in to the cluster with `kubeconfig` in the root of this repository. If that file is missing, `init` shows an error about `http://localhost`. In a new Git worktree, make a link to the file first.

Nothing runs in `tofu-workstation`, and no runner can read it. Keep other secrets and controllers out of it.

If the secret of a stack does not exist, the runner pod does not start, and the run fails after five minutes. Without this check, the run would make an empty state and apply the plan without approval. The controller tries again by itself after you create the secret.

### The copies of the state

- 1Password has the newest state of each stack. External Secrets looks for a change every five minutes. The copy is in the vault `tofu-state`, in the item with the name of the secret. The field `tfstate` holds the state as gzip data in base64.
- The NAS has the states of the last night in `/mnt/storage/config/tofu-state`. kopiur copies that folder offsite and keeps older versions.

Nothing deletes the copy in 1Password, also not when the secret is gone. A state without resources does not replace it. The alert `PushSecretFailed` then starts. But a state that lost only some of its resources does replace the copy. For an older version, use the history of the item on 1password.com or the offsite copies.

To copy a new state to 1Password at once, run this command:

```sh
kubectl -n tofu-workstation annotate pushsecret tofu-state-host "force-sync=$(date +%s)" --overwrite
```

### Restore a state

These commands put the copy from 1Password into the cluster. They create the secret if it does not exist. For another stack, change `ovh` in both lines. For `services`, `pihole`, `lldap` and `ovh`, suspend the stack first.

```sh
cd opentofu
./workstation.sh ovh init
op read --no-newline op://tofu-state/tfstate-default-ovh/tfstate | base64 -d | gunzip | ./workstation.sh ovh state push -
```

To use the copy from the NAS, replace `op read` and its argument with `jq -r .data.tfstate tfstate-default-ovh.json`.

Then make a plan and read it. OpenTofu refuses a state that is older than the state in the cluster, or that has another history. If you are sure, add `-force` after `push`.

To start with an empty state, create an empty secret. For `pihole`, first read about `import_pihole` in `kubernetes/apps/tofu/tofu-pihole/stack/terraform.yaml`. `host` and `netcup` need no secret, because OpenTofu creates it.

```sh
kubectl -n tofu-ovh create secret generic tfstate-default-ovh
```

### Work without the cluster

`host` and `services` build the NAS, and the cluster needs the NAS. So you can also run each directory with a local state file. Use this only when the cluster is down or does not exist yet. There is no shared lock then.

1. Switch the directory to a local state. Git ignores both files. The example uses `host`:

    ```sh
    cd opentofu
    umask 077
    printf '%s\n' 'terraform {' '  backend "local" {}' '}' > host/backend_override.tf
    ```

2. Get the state from 1Password. Skip this step for a new NAS, because the old state makes OpenTofu think that everything is installed.

    ```sh
    op read --no-newline op://tofu-state/tfstate-default-host/tfstate | base64 -d | gunzip > host/terraform.tfstate
    ```

3. Run OpenTofu. The script says that it uses the local state.

    ```sh
    ./workstation.sh host init -reconfigure
    ./workstation.sh host plan
    ./workstation.sh host apply
    ```

When the cluster operates again, put the state back:

1. For a stack with a controller, suspend it, see "Run a stack from your workstation". On a new cluster, this is not necessary, because the controller waits for the secret.
2. Move the file away, and push it to the cluster:

    ```sh
    mkdir -p ../.private/tofu-state
    rm host/backend_override.tf
    mv host/terraform.tfstate ../.private/tofu-state/host.tfstate
    ./workstation.sh host init -reconfigure
    ./workstation.sh host state push - < ../.private/tofu-state/host.tfstate
    ./workstation.sh host plan
    ```

    If you started without the old state, and the cluster still has it, OpenTofu refuses the push. Add `-force` after `push`.

3. The plan must show no changes. Then continue the stack, and delete the file in `.private`.

Do these steps soon. Until then, the cluster and 1Password have the old state. If you forget them, the script keeps showing that it uses the local state.

## The user tofu

`services` logs in to the NAS as `tofu`. This user owns only the files that `services` installs: the binaries in `/opt/zot/bin` and `/opt/garage/bin`, certbot in `/opt/certbot`, and the files in `/etc/zot`, `/etc/garage`, `/etc/certbot` and `/etc/nginx/sites-enabled`. It can run five commands as root, see `host/files/tofu/sudoers`.

Never run certbot or the binaries of Zot or Garage as root, because `tofu` can replace them. The command `garage` on the NAS always runs as the user `garage`, also with sudo. Also never run `nginx -t` as root, because it opens the files that the sites name.

The deployment scripts run on the NAS and keep the previous files. If a service is not healthy after a change, the script restores them.

## Registry

Zot is the registry. It listens on 127.0.0.1:5000, and nginx serves it as `https://registry.rphilipsen.nl`. Everyone on the LAN can read `home-ops/**`, because the Git repository is public. Only the publish workflows and the administrators can write.

When `kubernetes/` or `opentofu/` changes on `main`, the workflow `publish-manifests.yaml` pushes both directories to `home-ops/manifests` and signs it. The signature comes from our own key, in the 1Password item `home-ops-manifests-signing`. Flux refuses artifacts without that signature. It tags the artifact with the commit hash and then with a version, for example `6.3.0`. The registry keeps all versions and the 100 newest commits.

semVersie calculates the version from the title of the pull request. `feat!:` raises the major number, `feat:` the minor number, and `fix:` the patch number. For titles such as `chore:`, the workflow raises the patch number. The workflow also sets the Git tag, for example `v6.3.0`. A version never moves to a different commit.

Only one run publishes at a time. If a newer run for `main` already waits, a run that starts skips its release, because the newer release contains all its changes. The log of the job `Version` names the newer commit. If the newer run then fails or is cancelled, the cluster stays on the last version. Start the workflow by hand on `main` to publish everything, or wait for the next merge that changes the manifests.

A second Zot runs in the cluster, see `kubernetes/apps/storage/zot`. The workflow pushes to both. If one does not answer, the workflow shows a warning and uses the other one. Each Zot looks for new versions in the other and it copies them with their signatures.

Flux reads the highest version from `manifests.rphilipsen.nl`. This name has the addresses of both registries, so Flux also works when the NAS is down. The names `registry` and `registry-cluster` are not in the public DNS zone. Pi-hole runs on the NAS, so the NAS does not use it. The module `hosts` in `host` gives the NAS the address of `registry-cluster` in `/etc/hosts`.

Zot looks at every version in each copy run. After about 2000 versions, limit the copy to newer ones. First change the pattern in `sync` on both registries. Then change `keepTags` on both, so that they keep all versions in that pattern and the 100 newest others. The other order does not work, because each registry copies the deleted versions back.

The workflow pushes to port 8443 on the NAS and to `registry-cluster.rphilipsen.nl` in the cluster. The workflow runs on Forgejo. GitHub has a copy that you can start by hand if Forgejo is down. The job logs in with a short-lived identity token from Forgejo or GitHub, so there is no password. Zot accepts the token only from `publish-manifests.yaml` on `main`. Zot starts and operates when Forgejo or GitHub does not answer. The runners also execute code from pull requests, so nginx serves only `home-ops/manifests` on that port. The network policy of the runner blocks all other ports on the NAS and the rest of the LAN. In the cluster, it allows Zot and the webhook of Flux. Without a login, Zot shows only the manifests. At the end, the workflow calls this webhook with a second identity token, so that Flux looks for the new version at once. Flux accepts the token only from the same workflow on `main`.

Zot scans container images for known vulnerabilities. nginx does not serve the results. Zot cannot scan the Flux manifests. The vulnerability databases use about 3.5 GB.

The registry stores all its data in `/mnt/storage/zot` on the data disk, because frequent writes wear out the eMMC. Zot does not start without `/mnt/storage`.

## Image cache

Zot also keeps copies of images from `docker.io`, `ghcr.io`, `quay.io` and `registry.k8s.io`. It downloads an image when a client first asks for it. It stores the image under the name of the original registry, for example `ghcr.io/home-operations/prowlarr`. It deletes an image that nobody pulled for 90 days.

Spegel configures the cache on the nodes. containerd, the container runtime on the nodes, adds the name of the original registry to each request, for example `?ns=ghcr.io`. nginx puts that name in the path. If Zot does not have the image and cannot download it, containerd asks the Zot in the cluster through `image-cache.rphilipsen.nl`. After that, it uses the original registry. The two caches do not copy from each other.

Zot has no credentials for the original registries, so the cache holds only public images. Everyone on the LAN can read them.

## nginx

The sites are in `services/files/nginx`. A deployment deletes all other sites. All of nginx runs as the user `nginx`.

The file `default-server` is not a site. On port 443, it refuses the TLS handshake for a name that no site has, and for a client that sends no name. So use a name of a site, not the address of the NAS.

The service tests the sites at each reload, and it keeps the old ones if the test fails.

## Certificates

Each site has its own certificate and its own key from Let's Encrypt. The name of a site file in `services/files/nginx` (`*.rphilipsen.nl`) is also the name in the certificate. If you add a site, `services` requests its certificate before it installs the site. The site must use the files in `/etc/nginx/tls/<name of the site>`.

certbot runs as the user `certbot`. `certbot.timer` starts it twice a day, and it renews a certificate that is almost expired. Then it copies the certificates to `/etc/nginx/tls`, and systemd reloads nginx. If one renewal fails, the other sites still get their certificates, and `certbot.service` fails.

certbot proves the ownership of a name with a DNS record at deSEC. It uses `DESEC_API_TOKEN` from the item `desec-nas` in the `Kubernetes-admin` vault. This token can write only the record `_acme-challenge.<name>` of each site. If you add a site, first add a policy for its record to the token at deSEC.

`services` installs certbot from PyPI in `/opt/certbot`, with the versions and hashes in `services/files/certbot/requirements.lock`. Before it uses a new version, it requests a test certificate from the staging server of Let's Encrypt. If the test fails, the NAS keeps the previous version. Renovate updates `requirements.in` and the lock file together. To update the lock file yourself, run this command in `services/files/certbot`:

```sh
mise exec -- uv pip compile --generate-hashes --universal --python-version=3.13 --output-file=requirements.lock requirements.in
```

If a new Debian release has another Python version, change `--python-version` and make a new lock file.

To see the last run, use `systemctl status certbot` on the NAS.

## Logs

log2ram keeps `/var/log` in memory, because frequent writes wear out the eMMC. It copies the logs to the eMMC at shutdown, and reads that copy at the next start. Each night, `log2ram-daily.timer` copies them to `/mnt/storage/log-copy` on the RAID.

After a power failure, `/var/log` is as old as the last shutdown, and the logs since the last night are lost. The newer logs are in `/mnt/storage/log-copy`. The next night overwrites them, so save them first if you need them.

The limit is 512 MB. If `/var/log` is larger, log2ram does not start at the next boot, and the logs go directly to the eMMC. Compressed copies of old logs are in `/mnt/storage/old-logs`.

logrotate runs each hour. It rotates a log on its normal schedule, or earlier if the log is larger than 50 MB. If `/var/log` is full, logrotate cannot compress the previous log, so it does not rotate. Find the largest log and empty it with `truncate`. Do not delete it, because a deleted file keeps its space while a service has it open:

```sh
sudo du -ah /var/log | sort -h | tail
sudo truncate -s 0 /var/log/syslog
```

logrotate notes a failed log as rotated, so it waits for the next day or week. To rotate the logs of one service immediately, name its file, for example `sudo logrotate -f /etc/logrotate.d/nginx`.

## Package cache

apt keeps its package lists, its cache and the downloaded packages in `/mnt/storage/apt` on the RAID, because it writes them again each day and frequent writes wear out the eMMC. The module `apt` in `host` installs the configuration `/etc/apt/apt.conf.d/54storage-cache`. The installed programs and the database of dpkg stay on the eMMC.

If the RAID is not mounted and you need apt for the repair, go back to the folders on the eMMC:

```sh
sudo rm /etc/apt/apt.conf.d/54storage-cache
sudo apt update
```

After the repair, run `./workstation.sh host apply -replace=module.apt.terraform_data.install` on your workstation.

To test the module without the NAS, run `opentofu/host/tests/apt.sh`. It needs podman, but not root.

## Garage

The NAS is one of three Garage nodes, and the other two are pods in the cluster. The scripts stop before any change if a node is not healthy.

Garage listens for the other nodes on port 3901. Only the three Kubernetes nodes, 172.16.20.4 to 172.16.20.6, and the management VLAN, 172.16.99.0/24, can reach it. The pods connect from the address of their node. The firewall of the NAS has this rule, see "Firewall".

`services` takes the binary from the container image of Garage. If a patch update fails, the script restores the previous version. After a failed minor update, it does not go back, because the metadata format can differ. It refuses a major update. For that, follow the migration guide of Garage.

## Firewall

The module `firewall` in `host` lets only the ports in use into the NAS. It uses its own nftables table, `inet nas_firewall`, in `/etc/nftables.d/nas-firewall.nft`. The unit `nas-firewall.service` loads it at boot, before the network starts. Outgoing traffic stays open, and other tables, for example `inet home_ipv6`, stay as they are. The table replaces the older table `inet garage_rpc` and its unit `garage-rpc-firewall.service`, and the script removes them.

| Port | Service | From |
| --- | --- | --- |
| 22/tcp | SSH | The nodes and the management VLAN |
| 53/tcp+udp | Pi-hole | All private networks, and the devices on `Default` over IPv6 |
| 80/tcp, 443/tcp | nginx | All private networks |
| 123/udp | ntpsec | All private networks |
| 3901/tcp | Garage RPC | The nodes and the management VLAN |
| 8443/tcp | Registry pushes | The nodes and the management VLAN |
| 2049/tcp | NFSv4 | The clients in `/etc/exports` |

The rules also accept ping, IPv6 neighbor discovery, DHCP answers, the loopback interface and the answers to connections that the NAS opened. All private networks means 10.0.0.0/8, 172.16.0.0/12 and 192.168.0.0/16, because devices on several VLANs use DNS and the time server of the NAS. Of IPv6, only DNS from `Default` can reach a service on the NAS. The IPv6 traffic of the home devices has its own table, see [IPv6](#ipv6).

The NFS server offers only NFSv4, which needs no other port, see [Only NFSv4](#only-nfsv4). To add an NFS client, see [NFS exports and mounts](#nfs-exports-and-mounts).

Before it changes anything, the script checks each open connection to the NAS. It stops and names a client that the rules drop. After the change, it checks that Garage is still healthy. If Garage is not healthy, the script restores the previous rules.

### Apply the firewall for the first time

A mistake in the rules can stop your SSH login, so a timer opens all ports again after 10 minutes.

1. Start the timer on the NAS:

    ```sh
    sudo systemd-run --on-active=10min --unit=nas-firewall-undo systemctl stop nas-firewall.service
    ```

2. Apply `host` from your workstation.
3. Open a new SSH session to the NAS and check the services.
4. Stop the timer:

    ```sh
    sudo systemctl stop nas-firewall-undo.timer
    ```

If you cannot log in, wait for the timer. The unit stays enabled, so the rules return at the next boot. Correct the rules before then.

### See what the rules drop

```sh
sudo nft list table inet nas_firewall
sudo journalctl -k -g 'nas-firewall drop' --since -1h
```

The table shows a counter for each kind of dropped packet. The kernel log has at most 10 lines per minute. Broadcasts and multicasts get no log line.

### The redirect of Google DNS

Some devices always ask the DNS servers of Google, 8.8.8.8 and 8.8.4.4. The gateway sends these queries to the NAS, and the table `inet nas_firewall` redirects them to Pi-hole. The NAS itself gets no answer from these two addresses.

This rule replaces the older one in `/etc/iptables/rules.v4`. The script changes from the old rule to the new one in one step. Then it moves the old file to `/var/backups/opentofu-nas-firewall.rules.v4` and removes the packages `iptables-persistent` and `netfilter-persistent`. If it finds any other iptables rule there, it stops and changes nothing.

To test the redirect, the change and `/etc/resolv.conf` without the NAS, run `opentofu/host/tests/dns.sh`. It needs podman, but not root.

### Open all ports again

```sh
sudo systemctl stop nas-firewall.service
```

Stop deletes only the table, and all ports are open. The redirect of Google DNS stops too. At the next boot, or with `sudo systemctl start nas-firewall.service`, the rules return. To remove the firewall, also run `sudo systemctl disable nas-firewall.service`.

To go back to the older rule for only the Garage port, first stop and disable `nas-firewall.service`. Then revert the commit and apply `host` again.

## NFS exports and mounts

The module `nfs` in `host` installs `/etc/exports` from `host/files/nfs/exports` and loads it with `exportfs -ra`. This does not restart the NFS server. If the file does not load, the script restores the previous one.

To add or remove an NFS client, change these three places together:

- `host/files/nfs/exports`
- the set `nfs_clients` in `host/files/firewall/nas-firewall.nft`
- the pattern `nfs_clients` in `host/files/firewall/install.sh`

Root on a client becomes the user `nobody` (`root_squash`). Only the workstation 172.16.99.10 keeps root (`no_root_squash`). Everything in the cluster writes as the user 2000, so a pod that runs as root cannot write to a share. To make a folder that belongs to root, use the workstation or the NAS.

The module `mounts` gives `/mnt/storage` and the five shares the options `nosuid` and `nodev`. Programs on the NAS then ignore setuid bits and device files there. NFS clients see no difference. The script adds the options to the six lines in `/etc/fstab` and leaves the rest of the file alone, because an error in this file can stop the boot. It then changes the mounts in place, without an unmount or a restart. If a step fails, it restores the file and the options. The previous file stays in `/var/backups/opentofu-fstab`.

A service with its own view of the file system, such as Garage or Pi-hole, gets the new options at its next start.

The module `mounts` also protects the shares against a swapped folder. Root on an NFS client can possibly replace a folder in `/mnt/storage` with a symbolic link, for example to `/etc`. Without protection, the NAS mounts and exports that target at the next start. Each of the five mounts has the condition `ConditionPathIsSymbolicLink`, so systemd skips a folder that is a link. The NAS then starts without that share. The option `mountpoint` in `/etc/exports` makes sure that the clients do not get the empty folder below the mount, which is on the system disk.

If a share is missing after a start, look for a link:

```sh
find /mnt/storage -maxdepth 1 -type l
```

A link there is a sign of an attack, because nothing on the NAS makes one. Find out where it came from before you restore the folder. Then run `sudo systemctl start exports-<share>.mount`.

To see the options, run this command on the NAS. Each line must show `nosuid,nodev`:

```sh
findmnt -rno TARGET,OPTIONS | grep -E '^/(mnt/storage|exports/)'
```

To test the modules `mounts` and `nfs` without the NAS, run `opentofu/host/tests/nfs.sh`. It needs podman, but not root.

To go back, revert the commit and apply `host`. This does not remove the mount options and the conditions. To remove the options, restore `/var/backups/opentofu-fstab` to `/etc/fstab` and reboot. To remove the conditions, delete the files `10-home-ops-no-link.conf` in `/etc/systemd/system/exports-*.mount.d` and run `sudo systemctl daemon-reload`.

### Only NFSv4

The NFS server offers only NFSv4. NFSv3 is an older version that needs more services and more open ports. The module `nfs` makes these changes:

- `/etc/nfs.conf.d/10-home-ops-nfsv4-only.conf` turns off NFSv3.
- A mask stops `rpcbind.service`, `rpcbind.socket` and `rpc-statd.service` from starting. The NFS server starts without them. `rpc.mountd` still runs, because NFSv4 uses it to check the exports, but it opens no port.

The script does not restart the NFS server, because all clients then wait for up to about 90 seconds. NFSv3 and its services stop at the next reboot. The firewall closes their ports immediately, when you apply `host`.

After the reboot, run these commands on the NAS. The first one must show `-3` and `+4`. The second one must show only port 2049. The third one must show `inactive` three times.

```sh
sudo cat /proc/fs/nfsd/versions
ss -tuln | grep -E ':(111|2049|4045|20048|32765) '
systemctl is-active rpcbind.service rpcbind.socket rpc-statd.service
```

A client must use the path below `/exports`, for example `172.16.20.7:/Media`. A path such as `172.16.20.7:/exports/Media` works only with NFSv3. The command `showmount` does not work, because it also needs NFSv3. To see the exports, run `sudo exportfs -s` on the NAS.

To turn NFSv3 on again:

1. On the NAS, remove the setting and the masks, and start rpcbind:

    ```sh
    sudo rm /etc/nfs.conf.d/10-home-ops-nfsv4-only.conf
    sudo systemctl unmask rpcbind.service rpcbind.socket rpc-statd.service
    sudo systemctl start rpcbind.socket rpcbind.service
    ```

2. Revert the commit and apply `host`. The module `nfs` sets the fixed ports again. The module `firewall` can stop, because services still use other ports.
3. At a quiet time, run `sudo systemctl restart rpc-statd.service nfs-server.service` on the NAS. If the module `firewall` stopped, apply `host` again.

## IPv6

The internet provider gives no IPv6, so the block `2a03:4000:20:367::/64` comes from the VPS at netcup. A WireGuard tunnel takes it to the NAS, and the NAS is the IPv6 router of the network `Default` (VLAN 1). The module `ipv6` in `host` installs these parts:

| Part | Task |
| --- | --- |
| `wg-quick@wg-vps.service` | The tunnel to the VPS |
| `home6` | The VLAN interface for `Default` on `eth0`, in NetworkManager. The switch port of the NAS must have `Default` as a tagged network. It has the addresses `2a03:4000:20:367::1` and `fddb:f9d5:b4a7:1::1`. |
| `home-ipv6-firewall.service` | Loads the table `inet home_ipv6`, which also translates the addresses, and then turns IPv6 forwarding on |
| `radvd.service` | Tells the devices that the NAS is their router |
| `home-ipv6-watch.service` | Starts radvd when the tunnel works, and stops it after three failed checks |

Devices get private addresses from `fddb:f9d5:b4a7:1::/64`. With a private address, most devices prefer IPv4 for a site that has both, and use IPv6 only for a site that has nothing else. IPv4 is faster, because IPv6 takes the way through the VPS.

The NAS translates each private address to the public address with the same last 64 bits. For example, `fddb:f9d5:b4a7:1::a` becomes `2a03:4000:20:367::a` on the internet. So each device keeps its own public address, and no ports change. A device does not see its public address in its own settings. A web site that shows your address shows the public one. Between devices, the private addresses stay.

The rules accept only private addresses from the devices. They refuse the private address of the NAS, `fddb:f9d5:b4a7:1::1`, as the source of a device. They also refuse the private range `fddb:f9d5:b4a7:1::20:0/112`, because it would become `2a03:4000:20:367::20:0/112`, which is reserved for the cluster. The translation applies only to private addresses, so the cluster can use its public addresses directly. The NAS refuses packets from home to other public addresses of the block. To reach a device from another device, use its private address.

Devices can open connections to the internet and to each other. The internet and the other home networks cannot open a connection to a device. The table also drops all IPv4 that enters on `home6`, because the NAS has no IPv4 there. From the tunnel, the NAS itself accepts only answers, ping and ICMPv6 errors. The table does not depend on `nas-firewall.service`. If the table does not load, forwarding stays off, and the tunnel and radvd do not start. If another program removes the table or turns forwarding off, the watch turns all parts off within about 30 seconds.

The NAS itself keeps using IPv4. Only traffic from `home6` and from its address uses the routing table 367, which has the default route to the tunnel. The main table has none.

When the tunnel fails, radvd stops after about 80 seconds and tells the devices that the router is gone. They then use IPv4. When the tunnel works again, the watch starts radvd. Never start or enable radvd by hand.

Devices also get their DNS from Pi-hole over IPv6. radvd announces `fddb:f9d5:b4a7:1::1`, and DHCP still gives the IPv4 addresses of Pi-hole and Blocky. If a device asks another DNS server over IPv6 on port 53, the NAS sends the question to Pi-hole. The NAS refuses encrypted DNS on port 853 (DoT and DoQ) over IPv6. The rules cannot see DNS over HTTPS, because it looks like normal web traffic. Pi-hole asks its own upstream servers over IPv4, so these rules do not touch it.

When radvd stops, it withdraws the DNS server. If the NAS fails without a goodbye, devices keep the address for up to 5 minutes. They then use the servers from DHCP, and Blocky answers.

Pi-hole sees the MAC address of a device over IPv6, but over IPv4 only its IP address, because the gateway is in between. So a client in Pi-hole with a MAC address applies only to IPv6.

To change the private prefix, change it in `home6.nmconnection`, `home-ipv6.nft`, `radvd.conf`, and `nas-firewall.nft` and `install.sh` of the module `firewall`. Devices keep an old address for up to a day, but the rules refuse it. Reconnect the devices to remove it.

To move the router to another VLAN, change `id` in `host/files/ipv6/home6.nmconnection` and apply `host`. The script withdraws the router on the old network first. It does not touch the connection of `eth0`. If a step fails, the script restores the previous state.

To test the rules, the translation, the watch and radvd without the NAS, run `opentofu/host/tests/ipv6.sh`. It needs podman and python3, but not root.

### SSH to the VPS

The tunnel also carries SSH to the VPS. For this, its ends have IPv4 addresses of their own: 10.255.255.1 is the VPS, and 10.255.255.2 is the NAS. The range `10.255.255.0/30` is not used elsewhere, and it exists only in the tunnel. The NAS does not forward IPv4, so no device can use these addresses. The VPS accepts SSH only from the address of the NAS.

Your workstation logs in to the VPS with the NAS as the jump host. The NAS forwards the encrypted connection and never has the key of the VPS. The settings for `~/.ssh/config` are in the README of the repository `containers`.

On the NAS, only the user `ronald245` can open this connection. The rules refuse it for the user `tofu`, for root and for the services. The key of `tofu` also cannot forward ports.

If the tunnel is down, this way is closed too. The README of `containers` describes how to open a root shell on the VPS without SSH.

### See the state of IPv6

```sh
sudo wg show wg-vps
systemctl status home-ipv6-watch radvd
ip -6 rule
ip -6 route show table 367
sudo nft list table inet home_ipv6
ping -6 -c 3 -I 2a03:4000:20:367::1 2620:fe::fe
```

A tunnel that works has a handshake of less than three minutes ago.

Do not reload `wg-quick@wg-vps`, because a reload removes the private key from the tunnel. Restart it instead.

### Stop IPv6

```sh
sudo systemctl stop home-ipv6-watch radvd
```

The devices lose the router at once and use IPv4. IPv6 starts again at the next boot, when you apply a change of this module, or with `sudo systemctl start home-ipv6-watch`. To keep it off after a boot, also run `sudo systemctl disable home-ipv6-watch`.

If you stop `home-ipv6-firewall`, all other parts stop too. To start all of them again, run `sudo systemctl start wg-quick@wg-vps home-ipv6-watch`.

### Replace a key

IPv6 stops until both ends have the new key. The devices use IPv4 in that time.

For a new key on the NAS:

1. Delete the old key on the NAS with `sudo rm /etc/wireguard/wg-vps.key`.
2. Make the new key from your workstation:

    ```sh
    tofu -chdir=host apply -replace=module.ipv6.terraform_data.install
    ```

3. Read the public key on the NAS with `cat /var/lib/home-ipv6/nas.pub`.
4. Put it into `wg-home.conf` of the image `vps-edge` in the repository `containers`, and update the VPS.

For a new key on the VPS, put its public key into `host/files/ipv6/wg-vps.conf` and apply `host`.

## Kernel

The NAS runs Debian 13, but its kernel comes from the next release, forky (Debian testing). The module `kernel` in `host` installs these parts:

| Part | Task |
| --- | --- |
| `testing-kernel.sources`, `testing-kernel.pref` | The package source, and the pins. Only the kernel packages have the normal priority of 500. All others from forky have 50, so apt does not prefer them. |
| `53unattended-kernel` | Lets unattended-upgrades install new kernels. It never reboots the NAS. |
| `kernel-metrics.timer` | Sends each hour if a reboot is needed or a kernel waits. The alerts are `NasRebootRequired` and `NasKernelUpdateWaiting`. |
| `nas-reboot` | Checks the next start, and then reboots |

When a kernel is installed, three hooks in `/etc/kernel/postinst.d` make it ready to start. `initramfs-tools` makes the initrd, `z-cm3588-dtbo` writes the board file to `/boot/dtbs`, and `zz-u-boot-menu` writes the boot menu `/boot/extlinux/extlinux.conf`. The newest kernel is the default. `z-cm3588-dtbo`, `/usr/local/share/cm3588` and `/etc/default/u-boot` are not in OpenTofu.

### Reboot the NAS

```sh
sudo nas-reboot --check
sudo nas-reboot
```

The script does not reboot if the files of the new kernel are not complete, the boot menu is wrong, dpkg has unfinished packages, the RAID is degraded, or `/etc/fstab` has an error. An error in `/etc/fstab` can stop the boot before SSH starts. The script also checks that no source of a bind mount is a symbolic link, because `mount` follows links at the boot.

To reboot once at a fixed time, make a timer. It is only in memory, so it cannot run again after the reboot. If a check fails, the unit `nas-reboot-once.service` fails, and the alert `NodeSystemdServiceFailed` fires.

```sh
sudo systemd-run --unit=nas-reboot-once --on-calendar='2027-01-03 00:00:00' --timer-property=AccuracySec=1s /usr/local/sbin/nas-reboot
systemctl list-timers nas-reboot-once.timer
sudo systemctl stop nas-reboot-once.timer
```

The second command shows the timer, and the third one cancels it.

### Start an older kernel

unattended-upgrades does not remove old kernels. When the newest one works, remove them with `sudo apt autoremove`, and read the list before you agree.

With the serial console (`ttyS2`, 1500000 baud), choose another entry in the first three seconds. Without it, start the NAS from the microSD card and mount the root partition of the eMMC. Then change `default l0` in `boot/extlinux/extlinux.conf` to the label of the older kernel, for example `default l1`. If the NAS starts, but the new kernel has a problem, make the same change on the NAS and run `sudo reboot`. The next kernel update writes the file again.

To test `nas-reboot` without the NAS, run `opentofu/host/tests/reboot.sh`. It needs podman, but not root.

## The DNS servers of the NAS

The module `hosts` in `host` installs `/etc/resolv.conf` with public DNS servers. The NAS does not use its own Pi-hole, so it also resolves names while Pi-hole is down. Keep `/etc/resolv.conf` a normal file. If you make it a link to `/run/resolvconf/resolv.conf`, the NAS uses the servers from DHCP, and the first one is its own Pi-hole.

## Disk health

The module `disks` in `host` installs two timers:

- `disk-metrics.timer` sends the health of the disks to the cluster each hour: the SMART values of the four NVMe disks, the wear of the eMMC, file system errors on the eMMC, and the result of the last RAID check and the last scrub.
- `btrfs-scrub.timer` reads all data on `/mnt/storage` on the third Saturday of the month at 07:30 and compares it with the btrfs checksums. It uses at most 500 MiB/s, so a run takes about 5 to 6 hours. It does not start while the RAID is busy.

Debian checks the RAID itself, from the first Sunday of the month. That check compares only the parity. It can find an error, but not the damaged file. The scrub finds the file, but it does not read the parity. So both are needed. btrfs repairs damaged metadata, because it has two copies. It cannot repair a damaged file, so restore that from a backup.

Both this timer and `kernel-metrics.timer` push their values with `push-metrics` to the OpenTelemetry agent of the NAS, which sends them to the cluster. If a timer sends nothing for 3 hours, the alert `NasCheckSilent` fires. If the NAS sends nothing at all, `NasNoData` fires after 10 minutes.

The alerts are next to the other alerts for the NAS, in `kubernetes/apps/observability/victoria/metrics/nas-rules.yaml`.

```sh
sudo smartctl -a /dev/nvme0
sudo btrfs device stats /mnt/storage
sudo systemctl start --no-block btrfs-scrub.service
sudo btrfs scrub cancel /mnt/storage
```

The last two commands start a scrub now, and stop it.

The eMMC holds the operating system. In December 2026 it reported 90% to 100% of its estimated life as used, with a normal reserve. It has no regular backup. To rebuild it, see [Disaster-recovery.md](../Disaster-recovery.md).

## Pi-hole

`pihole/main.tf` holds the upstream servers, the block and allow lists, the single domains, the main DNS settings and the web server settings. These parts stay outside OpenTofu:

- The local DNS and CNAME records, because external-dns writes them. It also deletes every `rphilipsen.nl` record that is not in the cluster. To add a name, add a DNSEndpoint.
- The groups and clients.
- The conditional forwarding. It stays off, because the gateway serves no DNS.
- The passwords and the TLS settings of the web server.

Pi-hole downloads a new list at the next weekly update. To use it immediately, run `sudo pihole -g` on the NAS. Blocky mirrors the lists, so also change `kubernetes/apps/network/blocky/app/resources/config.yml`.

The provider writes its own default for each DNS setting that `pihole_config_dns` does not name. For this reason, the resource names all settings. The same applies to `pihole_config_webserver`.

The web server of Pi-hole listens on `127.0.0.1:81` only. nginx serves it at `https://pihole.rphilipsen.nl` with the Let's Encrypt certificate. A change to the port, domain or threads restarts pihole-FTL, so DNS on the NAS stops for a few seconds.

The query database `pihole-FTL.db`, the block list database `gravity.db` and the folder `listsCache` are in `/mnt/storage/pihole`. Pi-hole writes the queries all the time and the lists each week, and the eMMC wears out. `host` moves them there and makes Pi-hole start after the RAID is mounted. If the RAID is not mounted, Pi-hole does not start, so DNS on the NAS stops.

To test the move without the NAS, run `opentofu/host/tests/pihole.sh`. It needs podman, but not root.

`services` holds the versions of Pi-hole. If an installed version is older, the script runs `pihole -up`. This command always installs the newest release, and there is no way back.

## LLDAP groups

`lldap/groups.tf` lists the groups and their members. Authelia and the apps check these groups. An app has its own group if it can have different users than the other apps. The others share a group.

To give a person access, add the username to the group and merge the change. If the person is new, first create the user in LLDAP. OpenTofu does not manage users, passwords or email addresses. If a username does not exist, the run fails.

Each run removes members that are not in the file. It does not delete groups that are not in the file, but the plan shows a warning.

Each run adopts the groups that exist. If the state and its copies are lost, you can start with an empty state, see [Restore a state](#restore-a-state).

The runner calls LLDAP at its service in the cluster, `http://lldap.security.svc.cluster.local:17170`. It cannot use `https://ldap.rphilipsen.nl`, because that page needs an Authelia login. LLDAP has no HTTPS of its own.

Your workstation cannot reach the service directly. Open a port-forward, and keep it open:

```sh
kubectl -n security port-forward service/lldap 17170:17170
```

Then run OpenTofu in a second terminal:

```sh
cd opentofu
./workstation.sh lldap init
./workstation.sh lldap plan
```

The script uses `http://127.0.0.1:17170`. For another address, set `TF_VAR_lldap_http_url`.

## Domains at OVH

`ovh/domains.tf` lists the domains. OVH holds the registration. deSEC serves the DNS records. At OVH, OpenTofu manages only the name servers and the DS records. A DS record is the fingerprint of the DNSSEC key in the parent zone. You manage the transfer, the renewal and the contacts in the OVH control panel.

Each run adopts the values that exist at OVH. If the state and its copies are lost, you can start with an empty state, see [Restore a state](#restore-a-state).

### Create the credentials

The runner logs in to OVH as a service account. Do this once, before you merge the configuration:

1. Create a service account with the OAuth2 flow `CLIENT_CREDENTIALS`, see the [OVH guide](https://help.ovhcloud.com/csm/en-manage-service-account?id=kb_article_view&sysparm_article=KB0059343).
2. Save the ID and the secret in the 1Password item `ovh` in the vault `Kubernetes-admin`. Name the fields `OVH_CLIENT_ID` and `OVH_CLIENT_SECRET`.
3. After the first transfer, create an IAM policy for the service account. Select the domain as the resource, and allow only these actions:

    ```text
    domain:apiovh:nameServer/get
    domain:apiovh:nameServer/edit
    domain:apiovh:dsRecord/get
    domain:apiovh:dsRecord/create
    domain:apiovh:task/get
    ```

### Transfer a domain

1. Keep the zone at Cloudflare. If the transfer form asks for name servers, enter the two of Cloudflare in `domains.tf`.
2. Transfer the domain in the OVH control panel, and wait until the transfer is complete.
3. Add the domain to the resources of the IAM policy.
4. Add the domain to `domains.tf`. If the zone has DNSSEC, copy the key from the DNSSEC page of the zone at Cloudflare to `ds_records`. The transfer can remove the DS record, and OpenTofu then restores it.
5. Run a plan on your workstation:

    ```sh
    ./workstation.sh ovh init
    ./workstation.sh ovh plan
    ```

6. Read the plan. It must import the domain and must not destroy anything. Then merge the change.

If you turn DNSSEC off, first remove the DS record at OVH. Wait for at least one day, and then turn DNSSEC off at Cloudflare. The other order makes the domain unreachable.

### Move a domain to deSEC

deSEC is a DNS host without a proxy or tunnels. `ovh/desec.tf` makes the zones there. The app [external-dns-desec](../kubernetes/apps/network/external-dns-desec/) writes the fixed records from `app/dnsendpoint.yaml`. A second instance, `app/helmrelease-routes.yaml`, writes the names of the apps from their routes on the gateway `public`. The first instance deletes a record that you remove from this file. It ignores records without its ownership record, a TXT record that starts with `k8s-`.

The runner uses an API token of deSEC with the permission to create domains. external-dns uses the same token. The token is in the 1Password item `desec` in the vault `Kubernetes-admin`, in the field `DESEC_API_TOKEN`. Without it, all of `ovh` fails.

The value `desec` in `domains.tf` is the stage of the domain. Merge one stage at a time:

1. Set the stage to `zone`.
2. Export the zone from Cloudflare, and add all its records to `app/dnsendpoint.yaml`. Add the domain to `DESEC_DOMAIN_FILTER` and `domainFilters` in `app/helmrelease.yaml`. Then make sure that deSEC gives the correct answers:

    ```sh
    dig @ns1.desec.io philipsen.dev MX
    dig @ns1.desec.io philipsen.dev TXT
    ```

3. Make sure that the domain has no DS record: `dig philipsen.dev DS +short` shows nothing. If it has one, first turn DNSSEC off as described above.
4. Set the stage to `delegated`. OVH then uses the name servers of deSEC.
5. Wait for two days, until no resolver has the old name servers. Keep the zone at Cloudflare during this time.
6. Set the stage to `signed`. OVH then gets the DS record with the key from deSEC.
7. Make sure that `dig philipsen.dev MX +dnssec` shows the flag `ad`. Then delete the zone at Cloudflare.

To go back from `signed`, set the stage to `delegated` and wait for two days before you change the name servers.

## Firewall of the VPS

`netcup` manages the firewall policy `public` of the VPS at netcup. netcup applies the policy in front of the VPS, and drops all incoming traffic that no rule accepts. The rules and their purposes are in `netcup/main.tf`.

The policy has no rule for SSH, because SSH uses the WireGuard tunnel, see [SSH to the VPS](#ssh-to-the-vps).

The list of policies on the network interface of the VPS stays in the Server Control Panel (SCP) of netcup. Do not add it to OpenTofu. In an emergency, you assign a second policy there that accepts SSH from your current address, and an apply would remove it while you need it.

Only you apply `netcup`, from your workstation. The cluster must never run it or read its token. The token gives full access to the SCP, so it can also delete the disks and images of the VPS. We know no way to limit the token to the firewall. For the same reason, never add a `Terraform` resource for this directory.

The provider `rixlhq/netcup` is a small community project, and it gets this token. Read the changes in its source code before you merge an update.

### Create the token

You need a refresh token of the SCP. These commands follow the [guide of the provider](https://github.com/rixlhq/terraform-provider-netcup/blob/v3.0.0/docs/guides/scp-authentication.md) and the [API description of netcup](https://www.servercontrolpanel.de/scp-core/api/v1/openapi). They are for fish, and they do not show the token.

1. Ask for a login, and open the address that the second command shows. Log in and approve the request within 10 minutes.

    ```fish
    set oidc https://www.servercontrolpanel.de/realms/scp/protocol/openid-connect
    set device (curl -sS -d client_id=scp -d 'scope=offline_access openid' $oidc/auth/device | string collect)
    echo $device | jq -r .verification_uri_complete
    ```

2. Get the token. The second command must show `ok`.

    ```fish
    set login (curl -sS -d client_id=scp -d grant_type=urn:ietf:params:oauth:grant-type:device_code -d device_code=(echo $device | jq -r .device_code) $oidc/token | string collect)
    echo $login | jq -r 'if .refresh_token then "ok" else .error end'
    ```

3. Find the number of your SCP user. This command shows the user of the last task in the SCP. The `username` must be your customer number. The `id` is the number that you need. If the command shows `null`, look for the number in the address or the account settings of the SCP.

    ```fish
    echo $login | jq -r '"Authorization: Bearer " + .access_token' | curl -sS -H @- 'https://www.servercontrolpanel.de/scp-core/api/v1/tasks?limit=1' | jq '.[0].executingUser | {id, username}'
    ```

4. Save both values in 1Password. Replace `12345` with the `id`. The item is `netcup-scp` in the vault `Personal`, because the cluster cannot read that vault. Its fields are `NETCUP_SCP_REFRESH_TOKEN` and `NETCUP_SCP_USER_ID`.

    ```fish
    set user_id 12345
    echo $login | jq --arg user_id $user_id '{title: "netcup-scp", category: "API_CREDENTIAL", fields: [{id: "NETCUP_SCP_REFRESH_TOKEN", label: "NETCUP_SCP_REFRESH_TOKEN", type: "CONCEALED", value: .refresh_token}, {id: "NETCUP_SCP_USER_ID", label: "NETCUP_SCP_USER_ID", type: "STRING", value: $user_id}]}' | op item create --vault Personal - >/dev/null
    set -e device login user_id
    ```

The token expires if you do not use it for 30 days. OpenTofu then stops with `invalid_grant`. Archive the item in 1Password and do these steps again.

To revoke the token, run this command. Then make sure that the session is gone in the [account console](https://www.servercontrolpanel.de/realms/scp/account), and archive the item.

```fish
op read --no-newline op://Personal/netcup-scp/NETCUP_SCP_REFRESH_TOKEN | curl -sS -d client_id=scp -d token_type_hint=refresh_token --data-urlencode token@- https://www.servercontrolpanel.de/realms/scp/protocol/openid-connect/revoke
```

### Adopt the policy for the first time

The first run finds the policy by its name and adopts it. It does not send any rule to netcup.

1. In the SCP, save all rules of the policy `public`.
2. Make a plan:

    ```sh
    cd opentofu
    ./workstation.sh netcup init
    ./workstation.sh netcup plan
    ```

3. The plan must end with this line:

    ```text
    Plan: 1 to import, 0 to add, 0 to change, 0 to destroy.
    ```

4. If it does, run `./workstation.sh netcup apply` and answer `yes`. The next plan then shows `No changes`.

If the plan shows anything else, do not apply it:

- `1 to change`: a rule in the SCP is different from `main.tf`. Compare the rules and their order. Correct the side that is wrong, and make a new plan.
- `1 to add`: OpenTofu did not find the policy and wants to create a second one. Do not continue. Check `NETCUP_SCP_USER_ID` and the import block in `main.tf`.
- An error about the number of policies: the SCP has no policy `public`, or more than one.
- An error about a port: a rule in the SCP has a port that is not in `main.tf`.

If you lose the state and its copies, do these steps again.

### Change a rule

1. Change the list `rules` in `netcup/main.tf`, and merge the change. A merge changes nothing at netcup.
2. Pull `main`, and run `./workstation.sh netcup plan`. The plan must show `0 to add, 1 to change, 0 to destroy`. It also shows `(known after apply)` for the ID and for the empty fields of all rules. This is normal. Look for the values that you changed.
3. Run `./workstation.sh netcup apply`. netcup uses the new rules immediately.
4. Check the services of the VPS.

If the apply fails, make a new plan before you do anything else, because netcup can have the new rules already.

A plan also shows changes that somebody made in the SCP, and an apply reverts them. There are two exceptions. The plan does not show a rule description that is only in the SCP, and the next change deletes it. For a port that is only in the SCP, the plan stops with an error. So, to remove only a port from a rule, remove it in the SCP and in `main.tf`.

### Go back

Revert the commit, pull `main`, and apply `netcup` again. If this does not work, correct the policy in the SCP. The SCP also works when the firewall blocks all traffic to the VPS.

To stop using OpenTofu for the policy, run this command. The policy stays at netcup. Then delete the directory `netcup` and revoke the token.

```sh
./workstation.sh netcup state rm netcup_scp_user_firewall_policy.public
```

## Secrets and state

The secrets come from 1Password, and they are not in the plan or the state. Prepare your workstation once:

1. In the 1Password app, open Settings > Developer. Turn on "Integrate with 1Password SDKs" and "Integrate with 1Password CLI".
2. Set `OP_ACCOUNT` to the ID of your account. In fish, run `set -Ux OP_ACCOUNT (op account list --format json | jq -r '.[0].account_uuid')`.

The SSH server of the NAS accepts only keys. `ronald245` can log in only from the management VLAN (172.16.99.0/24), and `tofu` only from the cluster nodes. To add a node or a network, change `host/files/sshd/sshd.conf`. If you cannot log in, use a keyboard and a screen on the NAS.

`host` reads your sudo password from the `password` field of the login item `nas` in the `Personal` vault. Do not put it in the `Kubernetes` vault, because the cluster can read that vault. The SSH key of `tofu` is the item `nas-tofu` in the `Kubernetes` vault.

The states are in the cluster, see [The state](#the-state). If you lose the state of `host` or `services` and all its copies, apply again. The services keep their data. If you lose the state of `pihole`, follow "Install or update".

## Install or update

For a new NAS, first follow [Disaster-recovery.md](../Disaster-recovery.md). It prepares the disks, NFS and Pi-hole. Then apply the directories in this order. For a later change to `host`, apply only `host`. The cluster applies later changes to the other directories, except `netcup`, see "Firewall of the VPS". The script `workstation.sh` gets the secrets. `host` reads its secret itself, so `tofu -chdir=host` works too.

If the cluster does not operate, first switch each directory to a local state, see [Work without the cluster](#work-without-the-cluster).

```sh
cd opentofu
./workstation.sh host init
./workstation.sh host apply
./workstation.sh services init
./workstation.sh services apply
./workstation.sh pihole init
./workstation.sh pihole apply
```

If you lost the state of `pihole`, but Pi-hole still has its lists, add `-var import_pihole=true` to the first `apply`. Make sure that the plan shows only imports. Do not use the import for a new Pi-hole, because it fails for a list that Pi-hole does not have.

Renovate opens pull requests for new versions of Zot, Garage, Pi-hole, certbot and the OpenTofu providers. After you merge one, the cluster applies it. If the pull request changes `host` or `netcup`, pull `main` and apply that directory yourself. Run `init` first.

The name `registry.rphilipsen.nl` comes from `dnsendpoint-nas.yaml` in the cluster. If you build a new Pi-hole and a new cluster at the same time, add the record to Pi-hole by hand first.

Never run `destroy` for `pihole`. It deletes the lists, domains and upstream servers from Pi-hole, so DNS stops working.

## The Home Assistant backups

Home Assistant writes its backups to the NFS export `/exports/home-assistant`. The export is an ext4 image of 1 TiB in `/mnt/storage/home-assistant/backups.img`. The image grows with its files, and shrinks when Home Assistant deletes backups. All files belong to the user `ha-backup`.

The image is there for security. A client with root can ask the NFS server for any file on the file system behind its export. A folder or a btrfs subvolume of the array does not stop this, but a separate file system does.

OpenTofu manages the export, but not the image and its line in `/etc/fstab`. You set these up by hand, see "Share the files with NFS" in [Disaster-recovery.md](../Disaster-recovery.md). All writes of Home Assistant get the user `ha-backup`. On `/exports` and `/exports/Media`, the option `subtree_check` limits Home Assistant to the exported folders.

If the image is not mounted, the NFS server still starts. Home Assistant then sees an empty folder that it cannot write to. After you mount another file system there, reload the storage in Home Assistant under Settings > System > Storage.

Keep the option `mountpoint` in `host/files/nfs/exports`. Without it, the NFS server depends on the mount, and `systemctl stop` of the mount stops NFS for the cluster.

To make the image larger, run these commands on the NAS. Home Assistant can stay connected.

```sh
sudo truncate -s 1500G /mnt/storage/home-assistant/backups.img
sudo losetup -c "$(findmnt -no SOURCE /exports/home-assistant)"
sudo resize2fs "$(findmnt -no SOURCE /exports/home-assistant)"
```

## The Git repositories

Arbinel keeps its Git repositories on the NFS export `/exports/git`, because its replicas must share them. The export is an ext4 image of 100 GiB in `/mnt/storage/git/repositories.img`, for the same reason as the Home Assistant backups. Only the three Kubernetes nodes can mount it. If the NAS is down, Git is down too.

OpenTofu manages the export, but not the image and its line in `/etc/fstab`. Create these by hand before you apply `host`, see "Share the files with NFS" in [Disaster-recovery.md](../Disaster-recovery.md). If `/exports/git` does not exist, `host` stops and keeps the previous exports.

## Repair manual changes

OpenTofu does not detect manual changes to the files on the NAS. To install the files of a service again, replace its resource. This example installs Zot:

```sh
./workstation.sh services apply -replace=module.zot.terraform_data.deploy
```

OpenTofu does not detect a new secret either. If you change a secret, raise `secrets_revision` in `services/main.tf`.

## Log in to the registry

Reading needs no login. Zot has no login through Authelia and no API keys. nginx serves only the registry API, so the web page of Zot is not available.

For full access, use the local user `admin`. This login also works when the cluster is down. The password is in the 1Password item `nas-zot-admin` in the vault `Kubernetes-admin`:

```sh
docker login registry.rphilipsen.nl --username admin
```

On a new NAS, create the user with that password and restart Zot. Zot can need more than 30 seconds to start:

```sh
sudo htpasswd -B /etc/zot/htpasswd admin
sudo systemctl restart zot
```

## Maintenance of the NAS

If the workflow publishes while the NAS is off, the NAS returns with an older version. Until it copies the new version, Flux can apply the old one and delete apps that you added. Before you turn the NAS on, stop Flux from reading new versions:

```sh
kubectl -n flux-system annotate fluxinstance flux fluxcd.controlplane.io/reconcile=disabled --overwrite
flux suspend source oci flux-system
flux -n tofu-services suspend source oci home-ops
flux -n tofu-pihole suspend source oci home-ops
flux -n tofu-lldap suspend source oci home-ops
flux -n tofu-ovh suspend source oci home-ops
```

Each OpenTofu stack has its own copy of the source, `home-ops` in the namespace of the stack. The last four commands suspend them. Without them, a controller can apply an old version to the NAS.

Turn the NAS on. Wait until this command shows the newest version:

```sh
curl -s https://registry.rphilipsen.nl/v2/home-ops/manifests/tags/list | jq -r '.tags[]' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 1
```

Then continue:

```sh
flux resume source oci flux-system
flux -n tofu-services resume source oci home-ops
flux -n tofu-pihole resume source oci home-ops
flux -n tofu-lldap resume source oci home-ops
flux -n tofu-ovh resume source oci home-ops
kubectl -n flux-system annotate fluxinstance flux fluxcd.controlplane.io/reconcile=enabled --overwrite
```

## Publish from a workstation

Use this when no workflow can publish. The runners are in the cluster, so this is also the way to repair a broken cluster. The script needs the NAS, 1Password and the tools from `.mise.toml`. It does not use the cluster.

1. Commit the change on your local `main`. Make sure that your copy has the newest commits and tags that you can get.
2. Run the script in that checkout:

    ```sh
    scripts/publish_rescue.sh
    ```

The script shows the commit and the version, and asks you to continue. It raises the patch number of the last version. It refuses an old commit and a version that exists with other content. It sets the Git tag on your copy and signs the artifact with our key, so the signature check of Flux stays on.

Flux finds the version in a few minutes. Zot in the cluster copies it from the NAS within 15 minutes. Until then, Flux can still see the old version when it asks that registry. If the NAS is off, the script cannot publish.

When Git is available again, push the commit and the tag, without a squash or a rebase. The script prints the command. If the next workflow runs before you push the tag, it stops, because the version already has other content.

## Roll back

Revert the commit on `main`. The workflow publishes the old content as a new version. If no workflow can run, revert the commit on your local `main` and follow "Publish from a workstation".
