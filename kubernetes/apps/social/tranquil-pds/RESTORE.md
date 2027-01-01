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

2. Restore the database. Follow "Restore the databases" in [Disaster-recovery.md](../../../../Disaster-recovery.md#restore-the-databases). The cluster `postgres` holds the databases of many apps, and a restore of it changes all of them.

   If only this database is damaged, use the nightly dump of kopiur, the backup operator. The dump is one file, `dump.sql`, with all databases of the cluster `postgres`. Take only the section of the database `tranquil_pds` from it. If you run the whole file, you change the databases of the other apps too.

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
   ```

Uploaded files have no backup. If the volume is lost, pictures in old posts are lost too. The account and the text of the posts are not affected.

## The recovery key

The public directory `plc.directory` says which server and which keys belong to the account. A change of that entry needs a signature. The server signs with the key in its database.

If the database or `MASTER_KEY` is lost for good, the server cannot sign. The recovery key can then sign a change of the entry. With it, you can move the account to new keys or to another server. The posts do not come back this way.

The item `tranquil-pds-recovery-key` holds the private half. No store in the cluster reads the item. Keep it out of the cluster and out of Git. The public half is `PLC_ROTATION_KEY` in `app/helmrelease.yaml`. The server writes it into the entry when it creates an account. A later change of the setting does not change an existing account.

## After a restore from an older backup

An older backup does not have the newest records. Other servers possibly saw those records already. The effect on relays, the servers that pass on the changes of all accounts, is not tested.
