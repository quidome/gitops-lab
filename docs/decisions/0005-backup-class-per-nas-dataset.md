# 0005 – A backup class for each NAS dataset

**Status**: valid
**Date**: 2026-11-29

## Context
All data of the platform and the household is on the TrueNAS NAS, in the pools `datapool` and
`bigdata`. There is no copy outside the house yet (task "Store backups outside the house"). Before
a place and a tool for that copy are chosen, it must be clear which data goes there. That must
stay clear when datasets, services and volumes are added later, without a list that the operator
has to keep up to date.

The off-site cost depends mostly on the media (about 9 TB in `bigdata/media`). The media can be
downloaded again, so it does not go off-site. Without it, the data to copy is about 1 TB.

The Kubernetes volumes are made by democratic-csi under one parent dataset per protocol
(`datapool/k8s/iscsi/volumes`, `datapool/k8s/nfs/volumes`). The iSCSI volumes are block devices
(zvols): file tools that copy to object storage cannot read them, ZFS replication can.

## Decision
- Each dataset has a backup class in the ZFS user property `me.quido:backup`:

  | Class | Meaning |
  |---|---|
  | `offsite` | Snapshots on the NAS and a copy outside the house |
  | `local` | Snapshots on the NAS only |
  | `none` | No snapshots and no copy |

- The class is set on a parent dataset, and the child datasets inherit it. A different class for a
  part of the data means a child dataset of its own, never a list of exceptions.
- The class follows from the place in the dataset tree:

  | Dataset | Class |
  |---|---|
  | `datapool/users`, `datapool/files`, `datapool/backup` | `offsite` |
  | `datapool/k8s` (the default storage classes `truenas-iscsi`, `truenas-nfs`) | `offsite` |
  | `datapool/k8s-nobackup` (storage classes `truenas-iscsi-nobackup`, `truenas-nfs-nobackup`) | `none` |
  | `datapool/virtualization/proxmox/backup` (Proxmox VM backups) | `offsite` |
  | `datapool/virtualization/proxmox/images`, `.../iso` | `none` |
  | `datapool/volatile` | `none` |
  | `bigdata` (media, collections) | `none` |

- A Kubernetes volume gets its class from its storage class. The default storage class is backed
  up, so a new service is safe when nobody chooses. Only volumes whose data can be made again
  (metrics, caches, media metadata) use a `-nobackup` storage class.
- The off-site copy selects datasets by the property `offsite`, not by a list of names.
- A check reports each dataset that has no class.
- The TrueNAS configuration export also goes off-site: it is not in a dataset, and without it a
  restore of the NAS takes much longer.
- For databases, the encrypted dumps of decision 0001 stay the backup. A snapshot of a running
  database volume is only a second line.

## Consequences
- The place for the off-site copy must support ZFS replication, or the iSCSI volumes need a dump
  to a file dataset first.
- Each `-nobackup` storage class needs its own democratic-csi driver instance, because one
  instance has one parent dataset.
- Volumes that move to a `-nobackup` class are made again empty or copied by hand, one time.
- The Proxmox storage `nas` is split into one Proxmox storage per content type, each on its own
  child dataset.
- Data from before Kubernetes (`datapool/data`, `datapool/docker`, `datapool/syncthing`) and the
  datasets of deleted Kubernetes volumes are deleted before the classes are set, so that they do
  not go off-site.
