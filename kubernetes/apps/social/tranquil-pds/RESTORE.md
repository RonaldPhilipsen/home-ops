# Restore Tranquil PDS

Tranquil PDS is a personal data server for the AT Protocol, the network behind Bluesky. It holds the account `ron.rphilipsen.nl` and signs all changes of it. This document tells you how to get the account back after a loss of data.

## What you need

| Part | Where it is | Backup |
|---|---|---|
| Account, posts and signing keys | Database `tranquil_pds` in the cluster `database/postgres` | The backups of CloudNativePG, the Postgres operator |
| `JWT_SECRET`, `DPOP_SECRET` and `MASTER_KEY` | 1Password item `tranquil-pds`, vault `Kubernetes` | 1Password |
| Recovery key | 1Password item `tranquil-pds-recovery-key`, vault `Kubernetes-admin` | 1Password |
| Uploaded files, such as pictures | Volume `social/tranquil-pds` | None |
| Login secret for Authelia | Generated in the cluster | Not needed, the cluster makes a new one |

## Never edit the item tranquil-pds

`MASTER_KEY` encrypts the signing keys in the database. If the value changes, the server cannot read the keys, and the account stops working. Do not edit, rotate or delete the item `tranquil-pds` in 1Password.

External Secrets creates the Secret `tranquil-pds` once from the item. An edit of the item thus does not reach the running server. The wrong value appears later, when External Secrets makes the Secret again. This happens if somebody deletes or changes the Secret in the cluster. Do not do that while the server works.

If somebody changed the item, put the old values back from its version history in 1Password. If the Secret already has the wrong values, delete it after that. External Secrets makes it again from the item. Then restart the server:

```fish
kubectl -n social delete secret tranquil-pds
kubectl -n social wait --for=create secret/tranquil-pds --timeout=2m
kubectl -n social rollout restart deployment tranquil-pds
```

## Restore the account

Do the steps in this order. If the server starts with an empty database, it offers a new registration. Do not create an account then. A new account is a different identity.

1. If you restore into a running cluster, stop the server first:

   ```fish
   flux -n social suspend helmrelease tranquil-pds
   kubectl -n social scale deployment tranquil-pds --replicas=0
   ```

2. Restore the database. The method depends on what you lost.

   If you rebuild the cluster, follow "Restore the databases" in [Disaster-recovery.md](../../../../Disaster-recovery.md#restore-the-databases). The cluster `postgres` then restores the databases of all apps from its last backup.

   If the cluster runs and only the database `tranquil_pds` is damaged, do not restore the cluster `postgres`. That changes the databases of the other apps too. Before you replace the database, make sure that step 1 is done. The HelmRelease must be suspended and the PDS must be scaled to zero.

   There are two sources. Use one that is older than the damage.

   - **The backup of CloudNativePG.** It is in the Garage bucket `pg-backup-postgres`, in the folder of the `serverName`, now `postgres-pg19`. It has the whole cluster `postgres`, for any time in the last 17 days. See [Find the correct bucket](../../../../Disaster-recovery.md#find-the-correct-bucket).
   - **The nightly dump of kopiur, the backup operator.** The file `dump.sql` is the output of `pg_dumpall`. It is in the kopiur repository `postgres-dump` in the namespace `database`. On the NAS, that is `/mnt/storage/Volsync/kopiur/database-postgres-dump`. The repository has an offsite copy in the `ClusterRepository` `offsite`.

   To use the backup of CloudNativePG:

   1. Restore it into a second, temporary cluster. Use the `bootstrap` and `externalClusters` parts of `kubernetes/apps/database/cloudnative-pg/cluster/cluster.yaml` as the example. For a time before the damage, set `recoveryTarget.targetTime`.
   2. Do not give the temporary cluster the `plugins` part. With that part, it writes into the backup folder of `postgres`.
   3. Copy the database `tranquil_pds` from the temporary cluster into an empty database in `postgres`.

   This path is not tested. The repository has no manifest for the temporary cluster and no command for the copy.

   To use the dump of kopiur:

   1. Get `dump.sql` into a new, empty volume. Use the `Restore` resource from [Restore the volumes](../../../../Disaster-recovery.md#restore-the-volumes). Set these values: namespace `database`, repository `postgres-dump` and policy `postgres-dump`. Replace `target.pvcRef` with `target.pvc`, which creates a volume. Give it a `name` and a `capacity`. For an older dump, set `asOf`.
   2. Take only the section of the database `tranquil_pds` from the file. The section starts at the line `\connect tranquil_pds`.
   3. Load the section into an empty database `tranquil_pds`. The dump does not remove old data.

   This path is not tested. The repository has no command to read the file from the volume or to load the section.

   Do not run the whole file. If you run it, you change the databases of the other apps too.

3. Make sure that the secrets are back. You do not create them by hand. In a new cluster, External Secrets creates the Secret once from the 1Password item. The status must be `SecretSynced`:

   ```fish
   kubectl -n social get externalsecret tranquil-pds
   ```

4. Start the server. In a new cluster, Flux does this by itself. If you stopped the server in step 1, start it again:

   ```fish
   kubectl -n social scale deployment tranquil-pds --replicas=1
   flux -n social resume helmrelease tranquil-pds
   ```

5. Make sure that the pod is ready. If the server did not start, the search in the log below also shows nothing.

   ```fish
   kubectl -n social rollout status deployment tranquil-pds
   ```

   Then make sure that the server found the account. This command must show nothing. If it shows a line, the database is empty. Stop the server and go back to step 2.

   ```fish
   kubectl -n social logs deployment/tranquil-pds -c app | grep -o 'No users exist'
   ```

6. Make sure that the name still belongs to the account. The answer must start with `did:plc:`:

   ```fish
   curl -s https://ron.rphilipsen.nl/.well-known/atproto-did
   ```

7. If the login through Authelia fails, Authelia has the hash of an old login secret. Delete the Secret with the hashes, and External Secrets makes it again:

   ```fish
   kubectl -n security delete secret authelia-client-hashes
   kubectl -n security wait --for=create secret/authelia-client-hashes --timeout=2m
   ```

   The ExternalSecret `authelia-config` copies the hashes only once each hour. Until then, the login can still fail. Force the copy now, and Reloader restarts Authelia:

   ```fish
   kubectl -n security annotate externalsecret authelia-config "force-sync=$(date +%s)" --overwrite
   ```

Uploaded files have no backup. If the volume is lost, pictures in old posts are lost too. The account and the text of the posts are not affected.

## The recovery key

The public directory `plc.directory` says which server and which keys belong to the account. A change of that entry needs a signature. The server signs with the key in its database.

If the database or `MASTER_KEY` is lost for good, the server cannot sign. The recovery key can then sign a change of the entry. With it, you can move the account to new keys or to another server. The posts do not come back this way.

The item `tranquil-pds-recovery-key` holds the private half. No store in the cluster reads the item. Keep it out of the cluster and out of Git. The public half is `PLC_ROTATION_KEY` in `app/helmrelease.yaml`. The server writes it into the entry when it creates an account. A later change of the setting does not change an existing account.

## After a restore from an older backup

An older backup does not have the newest records. Other servers possibly saw those records already. The effect on relays, the servers that pass on the changes of all accounts, is not tested.
