# Talos patches

These files change the Talos configuration of the nodes. [talstomize.yaml](../talstomize.yaml) lists each file, and talstomize ignores a file that is not in a list. [Setup.md](../../Setup.md#change-the-configuration) tells you how to apply a change. See also the [Talos documentation about patches](https://docs.siderolabs.com/talos/latest/configure-your-talos-cluster/system-configuration/patching).

| Directory | Nodes | List in `talstomize.yaml` |
| --- | --- | --- |
| `global/` | All nodes | `patches` |
| `controller/` | Control plane nodes | `controlplanePatches` |
| `volumes/` | The nodes that name the file | `patches` of the node |

No patch is only for workers. For such a patch, add a directory and list its files in `workerPatches`.

Small patches for one node are directly in `talstomize.yaml`, below `patches` of that node.
