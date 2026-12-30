# Debugging

Use these steps when an app is missing, or when its pod is in a state such as `CrashLoopBackOff` or `Pending`. They help you to find the cause. Run the commands from the root of this repository.

1. Look at the sources of Flux, which are the manifests and the charts. The column `READY` must show `True`.

    ```sh
    flux get sources all -A
    ```

    If the source `flux-system` is not ready, no change reaches the cluster. See "Recreate the key that Flux uses for the manifests" in [Disaster-recovery.md](Disaster-recovery.md#recreate-the-key-that-flux-uses-for-the-manifests), and "Registry" in [opentofu/README.md](opentofu/README.md#registry).

2. Look for a Kustomization or a HelmRelease that is not ready. The message shows the cause, or the name of the resource that it waits for.

    ```sh
    flux get kustomizations -A
    flux get helmreleases -A
    ```

3. Look at the pods of the app, and at the node of each pod:

    ```sh
    kubectl -n <namespace> get pods -o wide
    ```

4. Read the log of the pod. If the pod restarts all the time, add `--previous` to see the log before the last restart.

    ```sh
    kubectl -n <namespace> logs <pod> --all-containers
    ```

5. Read the state and the events of the resource:

    ```sh
    kubectl -n <namespace> describe <resource> <name>
    ```

6. Read all events of the namespace. The newest event is last.

    ```sh
    kubectl -n <namespace> get events --sort-by=.metadata.creationTimestamp
    ```

After you correct the cause, Flux tries again by itself. To start it immediately, run this command:

```sh
flux -n <namespace> reconcile kustomization <name> --with-source
```
