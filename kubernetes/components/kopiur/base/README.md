# Kopiur Template

Add `../../../../components/kopiur/hot` to a Flux Kustomization that manages an
application PVC named after `APP`.

Required post-build variables:

- `APP`: application and PVC name
- `NAMESPACE`: application namespace
- `KOPIUR_CAPACITY`: PVC size

The component creates the PVC, a Kopiur `SnapshotPolicy`, an hourly
`SnapshotSchedule`, and a kopia `Repository` for this app only. The
repository lives on the NAS in `/exports/Volsync/kopiur/<NAMESPACE>-<APP>`,
and its password comes from the 1Password item `kopiur-<NAMESPACE>-<APP>`
(field `password`) through the ExternalSecret `<APP>-kopiur`.

Before you add the component to a new app:

1. Create the 1Password item in the vault `Kubernetes`:
   `op item create --vault Kubernetes --category password --title kopiur-<NAMESPACE>-<APP> --generate-password='64,letters,digits'`
2. On the NAS, create the folder and give it to user 2000:
   `sudo install -d -o 2000 -g 2000 -m 0700 /exports/Volsync/kopiur/<NAMESPACE>-<APP>`

The operator initializes the empty folder as a new kopia repository on the
first connect. With the `linstor` component, a new PVC restores from the
latest backup and fails closed (stays Pending) when the repository has no
backup yet.

## Copy the backups offsite

The backups on the NAS get no offsite copy by themselves. Add both parts in
`kubernetes/apps/storage/kopiur`:

1. In `offsite-secrets/externalsecret.yaml`, an ExternalSecret `<APP>-kopiur`
   that reads the same 1Password item.
2. In `offsite/replications.yaml`, a `SnapshotReplication` with a time that no
   other copy uses, between 01:00 and 05:00 UTC.
