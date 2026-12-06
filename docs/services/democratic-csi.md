# democratic-csi

What democratic-csi does **now**, for the operator. Updated with each change that changes it.

## Purpose
democratic-csi makes the Kubernetes volumes of the services on the TrueNAS NAS (172.16.40.64). A
claim in the cluster gets its own dataset on the NAS: a zvol (block device) shared over iSCSI, or
a filesystem dataset shared over NFS. The services keep their data on these volumes, so the data
is outside the cluster nodes.

## Behaviour
- Two driver instances in namespace `democratic-csi`, both from the upstream chart
  `democratic-csi/democratic-csi` (`infrastructure/democratic-csi/democratic-csi/`). Each has its
  own controller (makes and deletes volumes through the TrueNAS API) and a node pod on each node
  (mounts the volumes).

  | Storage class | Driver | Dataset on the NAS | Share |
  |---|---|---|---|
  | `truenas-iscsi` (default) | `org.democratic-csi.iscsi` (`freenas-api-iscsi`) | `datapool/k8s/iscsi/volumes/pvc-<id>` (zvol) | one iSCSI target and one extent per volume, named `csi-pvc-<id>-lab` |
  | `truenas-nfs` | `org.democratic-csi.nfs` (`freenas-api-nfs`) | `datapool/k8s/nfs/volumes/pvc-<id>` | one NFS share per volume, mount path `/mnt/datapool/k8s/nfs/volumes/pvc-<id>` |

- The dataset name is the PV name (`pvc-<id>`), so a dataset on the NAS and its PV in the cluster
  can be matched by name.
- iSCSI volumes are `ReadWriteOnce`: a Deployment that uses one needs `strategy: Recreate`.
- **Both storage classes use the reclaim policy `Retain`.** When a claim is deleted, the PV stays
  (phase `Released`) and so do the dataset, its snapshots and its iSCSI share. Nothing on the NAS
  is deleted by Kubernetes. To delete a volume, follow [Delete a volume](#delete-a-volume).
- Snapshots of `datapool/k8s` are made by TrueNAS, not by the cluster (the cluster has no
  `VolumeSnapshot` API). They are the local part of the backup class `offsite`
  (`docs/decisions/0005-backup-class-per-nas-dataset.md`). Four periodic snapshot tasks
  (TrueNAS **Data Protection > Periodic Snapshot Tasks**), all on `datapool/k8s` with its child
  datasets and the naming schema `auto-%Y-%m-%d_%H-%M`, differ only in how long they keep a
  snapshot:

  | Task id | Keeps snapshots for |
  |---|---|
  | 2 | 1 hour |
  | 3 | 1 day |
  | 4 | 2 weeks |
  | 5 | 8 weeks |

  Data that changes much (Prometheus) uses far more space in snapshots than live. On 2026-12-06
  snapshots used about 75 GB of the 137 GB in `datapool/k8s`.

## Why the driver cannot delete volumes
If the reclaim policy of a PV is set to `Delete`, the controller tries to delete the dataset, and
fails with `filesystem has dependent snapshots` (logged as an error for `DeleteVolume`, and as the
event `VolumeFailedDelete` on the PV). The driver refuses to delete a dataset when one of its
snapshots has the ZFS user property `democratic-csi:managed_resource=true`
(`src/driver/freenas/api.js`, `DeleteVolume`). There is no driver option to change this. The
driver sets this property on each dataset it makes, and a ZFS snapshot inherits the user
properties of its dataset. So the TrueNAS snapshots look like snapshots of the driver
(`zfs get democratic-csi:managed_resource <dataset>@auto-...` gives `true`, source
`inherited from <dataset>`), and each volume with a snapshot is refused. As the snapshot tasks
cover all of `datapool/k8s` (on 2026-12-06 the Prometheus volume had a new snapshot every
15 minutes), every volume has snapshots.

Do not try to delete a volume through the driver. Delete it by hand, as below.

## Delete a volume
Do this only when the data is not needed any more: it cannot be undone. Snapshots of the
dataset are deleted too.

1. Check that no pod uses the claim:
   `kubectl get pods -n <namespace> -o json | jq -r '.items[] | select(any(.spec.volumes[]?; .persistentVolumeClaim.claimName=="<claim>")) | .metadata.name'`
   prints nothing.
2. Note the PV name: `kubectl get pvc <claim> -n <namespace> -o jsonpath='{.spec.volumeName}'`.
3. Delete the claim and then the PV. With `Retain`, this does not touch the NAS:
   `kubectl delete pvc <claim> -n <namespace>` and `kubectl delete pv <pv>`.
4. iSCSI only: in the TrueNAS web UI, **Shares > iSCSI**, delete the extent and then the target
   named `csi-pvc-<id>-lab`. A zvol with an extent is busy and cannot be deleted.
5. Delete the dataset with its snapshots, in the TrueNAS shell:
   `sudo zfs destroy -r datapool/k8s/<iscsi|nfs>/volumes/<pv>`.

A claim made by a StatefulSet (`volumeClaimTemplates`) stays when the StatefulSet is deleted.
When a service is removed, look for its claims too.

## Find leftover volumes
- In the cluster: PVs in phase `Released`, and claims that no pod mounts.
- On the NAS: datasets without a PV. List them with
  `zfs list -r -o name,used,usedbysnapshots,creation datapool/k8s` and compare the `pvc-<id>` names
  with `kubectl get pv`.

## Secrets
- Vault `kv/democratic-csi/iscsi` and `kv/democratic-csi/nfs`, key `driver-config-file.yaml`: the
  full driver configuration of each instance, with the TrueNAS API access. Vals puts it in the
  chart values at sync time (`helmfile.yaml.gotmpl`).

## Recovery steps
- **The controller of a driver is down**: running pods keep their mounted volumes. New volumes are
  not made and volumes are not attached to other nodes. Check the pod log
  (`kubectl -n democratic-csi logs deploy/truenas-iscsi-democratic-csi-controller -c csi-driver`,
  or the `truenas-nfs` one). An error from the TrueNAS API usually means that the API access in the
  driver configuration in Vault is no longer valid.
- **The driver configuration is lost from Vault**: the services keep running, but no sync of this
  app is possible. Make a new TrueNAS API key, write a new `driver-config-file.yaml` for each
  instance (see the democratic-csi examples for `freenas-api-iscsi` and `freenas-api-nfs`, with
  the parent datasets in the table above), store it in Vault, and `just sync democratic-csi`.
- **A volume must come back after its PV was deleted**, while the dataset is still on the NAS:
  make a PV with the same name, driver, volume handle (`pvc-<id>`) and volume attributes as the
  old one (for iSCSI: `iqn`, `lun`, `portal`, `node_attach_driver`, `provisioner_driver`; for NFS:
  `server`, `share`), with `claimRef` set to the new claim. For iSCSI, the extent and target must
  exist on the NAS.
