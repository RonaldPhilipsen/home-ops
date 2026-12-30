# Set up the cluster

This document tells you how to build the cluster and how to maintain its nodes. After a disaster, start with [Disaster-recovery.md](Disaster-recovery.md). It tells you when to use the steps here.

Nobody tested the full procedure on the real hardware. The build of the Talos configuration passed a test with new secrets and without a cluster.

The commands are for the fish shell. Run them from the root of this repository. mise, the tool manager, selects the tool versions there, and sets `KUBECONFIG` and `TALOSCONFIG`.

## The nodes

All nodes run [Talos](https://talos.dev/), a Linux system without a shell or SSH. You manage it with `talosctl`. The file [talos/talstomize.yaml](talos/talstomize.yaml) has the addresses, disks and network cards of the nodes.

| Node | Address | Role | Processor |
| --- | --- | --- | --- |
| `k8s-neo-alpha` | 172.16.20.6 | Control plane, and also apps | AMD |
| `k8s-neo-beta` | 172.16.20.5 | Worker | Intel |
| `k8s-neo-charlie` | 172.16.20.4 | Worker | Intel |

The Kubernetes API has the extra address 172.16.20.20. The control plane node holds it.

## Prepare the workstation

1. Connect the workstation to the management VLAN (172.16.99.0/24). The firewall of the nodes refuses `talosctl` from other home networks.
2. Clone this repository. Forgejo runs in the cluster, so use the mirror on GitHub when the cluster is down.

    ```fish
    git clone https://git.rphilipsen.nl/ronald245/home-ops.git
    # When Forgejo is down:
    git clone https://github.com/RonaldPhilipsen/home-ops.git
    ```

3. Install [mise](https://mise.jdx.dev/getting-started.html) and activate it in fish.
4. Install the tools of `.mise.toml`:

    ```fish
    cd home-ops
    mise trust
    mise install
    ```

5. Install the [1Password app and the 1Password CLI](https://developer.1password.com/docs/cli/get-started/). `.mise.toml` does not contain them.
6. In the 1Password app, open Settings > Developer and turn on "Integrate with 1Password CLI".
7. Run `op vault list`. The list must show the vaults `Kubernetes` and `Kubernetes-admin`.

## Build the Talos configuration

1. Get the Talos secrets from 1Password. Do not create new ones for an existing cluster, see "Back up the Talos secrets" in [Disaster-recovery.md](Disaster-recovery.md#back-up-the-talos-secrets).

    ```fish
    op document get talsecret --vault Kubernetes --out-file talos/talsecret.yaml
    chmod 600 talos/talsecret.yaml
    ```

2. Build the configuration of each node. Git ignores the result, because it contains secrets.

    ```fish
    talstomize build talos --output talos/clusterconfig
    ```

## Start the nodes in maintenance mode

In maintenance mode, a node runs Talos from memory and waits for its configuration. If the cluster still operates, you can also use the [network boot](#add-a-machine-with-network-boot).

1. Download the Talos image for the processor of the node:

    ```fish
    set talos (yq .talosVersion talos/talstomize.yaml)
    # Intel: beta and charlie
    curl -fLo talos-intel.iso https://factory.talos.dev/image/d31de5ef473fb3af0ac279756aa4b79b05c7aa0e088ed541204c934177451d10/$talos/metal-amd64.iso
    # AMD: alpha
    curl -fLo talos-amd.iso https://factory.talos.dev/image/d2cd3e7ee1bb688fe686922e80556c0c665363c7361fad72e701cfeb7969bd44/$talos/metal-amd64.iso
    ```

2. Write the image to a USB drive. This erases the USB drive.
3. If the old Talos on the node still answers, erase its disk first.

    Do not run this command on a node with data that you need. It deletes Talos and all volumes on the system disk.

    ```fish
    talosctl reset --nodes <address> --reboot --graceful=false
    ```

4. In the firmware of the node, turn off Secure Boot and start from the USB drive.
5. Read the address of the node on its screen. The node gets this address from DHCP, so it can differ from the table above.
6. Look for old partitions on the disk of the node:

    ```fish
    talosctl get discoveredvolumes --insecure --nodes <address>
    ```

If the system disk still has partitions of an older Talos, such as `META`, erase the whole disk before you continue. With an old `META` partition, Talos can skip the installation, and the node then does not start from its disk. The `serial` in `talos/talstomize.yaml` shows which disk is the system disk.

## Install Talos

1. Send the configuration to each node. Talos then installs itself on the disk and restarts the node. A node in maintenance mode needs `--insecure`.

    ```fish
    talosctl apply-config --insecure --nodes <address> --file talos/clusterconfig/<node>.yaml
    ```

    `<address>` is the address on the screen, and `<node>` is the name of the node, for example `k8s-neo-alpha`.

2. Remove the USB drive when the node restarts. The node then uses the address from the table.
3. Start etcd, the database of Kubernetes. Do this one time, and only on `k8s-neo-alpha`. If the command fails, wait until the node is up and try again.

    ```fish
    talosctl bootstrap --nodes 172.16.20.6
    ```

4. Get the login for Kubernetes. This command replaces the file `kubeconfig` in this repository.

    ```fish
    talosctl kubeconfig kubeconfig --force --merge=false --nodes 172.16.20.6
    ```

5. Run `kubectl get nodes`. The list must show the three nodes. They stay `NotReady`, because the cluster has no network yet.

## Install the apps

1. Make sure that the registry on the NAS has the manifests. Flux, which installs all apps, reads them from there. The command must show version numbers:

    ```fish
    curl -s https://manifests.rphilipsen.nl/v2/home-ops/manifests/tags/list | jq -r '.tags[]' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 3
    ```

2. Run the bootstrap script. If it stops, correct the cause and run it again. It skips the parts that are ready.

    ```fish
    bash scripts/bootstrap-apps.sh
    ```

    The script creates the namespaces, the secret for 1Password and the public key for the manifests. Then it installs the resource definitions (CRDs) that Flux needs at the start. Last, it installs Cilium, CoreDNS, cert-manager and Flux.

3. If you restore a cluster, continue in [Disaster-recovery.md](Disaster-recovery.md#restore-the-cluster) now. The databases wait for Garage.
4. Follow the progress. Errors are normal at the start, because many apps wait for other apps.

    ```fish
    flux get kustomizations -A --watch
    ```

## Make sure that the cluster operates

1. Run `cilium status --wait`. The command must end without an error.
2. Run these commands. In each list, the column `READY` must show `True`:

    ```fish
    flux get sources oci -A
    flux get kustomizations -A
    flux get helmreleases -A
    kubectl get certificates -A
    ```

3. Run `kubectl get gateways -A`. The column `PROGRAMMED` must show `True`.
4. Ask Blocky, the DNS server in the cluster, for a local name. The answer must be `172.16.21.31`:

    ```fish
    dig @172.16.21.53 internal.rphilipsen.nl +short
    ```

If something does not work, see [Debugging.md](Debugging.md).

## Maintain the nodes

You need the file `talos/talsecret.yaml` for these steps, see "Build the Talos configuration". Flux does not apply the directory `talos`. A merge changes nothing on the nodes until you apply it.

### Change the configuration

1. Change `talos/talstomize.yaml` or a file in [talos/patches](talos/patches/).
2. Build the configuration, and see what changes on one node. The output can contain secrets.

    ```fish
    talstomize build talos --output talos/clusterconfig
    talstomize apply --file talos/talstomize.yaml --node <node> -- --dry-run
    ```

3. Apply it to one node at a time. Some changes restart the node.

    ```fish
    talstomize apply --file talos/talstomize.yaml --node <node>
    ```

A change of the extensions or the kernel arguments also needs a new installation image. This command drains and restarts the node:

```fish
talosctl upgrade --nodes <address> --image (yq 'select(.machine.install.image) | .machine.install.image' talos/clusterconfig/<node>.yaml)
```

### Update Talos and Kubernetes

tuppr, an operator in the cluster, updates the nodes. Renovate opens a pull request with the new version, and the merge starts the update. The plans are in `kubernetes/apps/system-upgrade/tuppr/plans`.

1. Before you merge, save a copy of etcd. Keep the file outside this repository, because it contains all secrets of the cluster.

    ```fish
    talosctl --nodes 172.16.20.6 etcd snapshot ~/etcd.snapshot
    ```

2. Merge the pull request at a quiet time. An update of Talos drains and restarts each node. The Kubernetes API is down while `k8s-neo-alpha` restarts.
3. Follow the progress with `kubectl get talosupgrades,kubernetesupgrades`.
4. After an update of Talos, make sure that `nbx_talos_version` in `kubernetes/apps/network/netbootxyz/app/menus/custom.ipxe` has the same version. The pull request of Renovate changes it too.

### Add a machine with network boot

The cluster runs [netboot.xyz](https://netboot.xyz) in the `network` namespace on `172.16.21.69`. A new machine can start Talos from the network, without a USB drive. This works only when the cluster is up, so it does not help for the first node. The machine needs internet access, because the Talos kernel comes from the [Talos Linux Image Factory](https://factory.talos.dev).

Do this one time on the gateway:

1. In the Omada controller, open the DHCP configuration of the K8s network (`172.16.20.0/23`).
2. Set the next server to `172.16.21.69`. iPXE reads the server address from this field, not from option 66.
3. Set the TFTP server (option 66) to `172.16.21.69` also, for firmware that reads only that option.
4. Set the boot file (option 67) to exactly `netboot.xyz.efi`. With a different name or without the next server, the machine loads the public netboot.xyz menu, which has no Talos default.

Do this for each new machine:

1. In the firmware, select UEFI boot mode and turn off Secure Boot.
2. Select network boot (PXE) from the one-time boot menu.
3. Wait 10 seconds for `Talos Intel`, or select `Talos AMD`, `Talos generic`, or the netboot.xyz menu. Talos starts in maintenance mode.
4. Add the node to `talos/talstomize.yaml`. If the node needs its own patches, see [talos/patches](talos/patches/README.md).
5. Add the address of every network card of the node to `kubernetes/apps/network/netbootxyz/app/menus/local-vars.ipxe`, and merge the change. A listed node starts from its disk and not from the network.
6. Look for old partitions, see step 6 of "Start the nodes in maintenance mode".
7. Follow "Build the Talos configuration", and then do steps 1 and 2 of "Install Talos" for the new node only.

A listed node gets the netboot.xyz menu and leaves it after 10 seconds. The firmware then continues with the next boot entry, which must be the local disk. The node first prints "Local TFTP failed" and tries the public menu, so the start can take longer. To install a listed node again, select `Custom URL Menu` in that menu.
