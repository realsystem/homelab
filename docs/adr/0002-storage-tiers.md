# 0002: Two storage tiers, NVMe fast and HDD bulk, both ZFS

Status: accepted (revised in design review)

## Context
Hardware: 4 x 3.5" bays holding reused 2 TB HDDs, free PCIe slots. Requirement:
the TSDB must never be assumed to live on HDD or NAS.

## Decision
- `fast`: ZFS pool on a partition of an NVMe SSD in a PCIe slot. The OS root is
  ext4 on the same NVMe. `fast` is the cluster's **default** StorageClass.
- `bulk`: ZFS pool of two mirrored pairs on the four HDDs.
- Kubernetes sees them as `fast` and `bulk` StorageClasses via OpenEBS ZFS
  LocalPV. Volumes are datasets bound to this node's pools.
- The fast pool is replicated hourly to `bulk/replica` (syncoid), because the
  single NVMe has no redundancy.
- Per-namespace quotas (`platform/components/tenant-quota`) cap how much of each
  class an app can claim.

## Reasons
- NVMe in PCIe costs no drive bay and keeps the HDDs available.
- ZFS gives snapshots and replication from `fast` to `bulk`.
- Mirrors over raidz1: old unknown disks, better IOPS, simple upgrades.
- `fast` as default: databases and small app state are the common case; bulk
  data must ask for `bulk` explicitly.

## Phase 2 (NAS) correction
An earlier draft claimed moving `bulk` to a NAS is "a class swap without
touching workloads". That is false: StorageClass parameters cannot be changed in
place, and existing volumes do not move when a class changes. Migration is:
create a new class (e.g. `bulk-nfs`), restore each app's data onto new volumes
from its backup (vmbackup for the TSDB, app tools or a copy job for others), and
switch the app's claims. See RUNBOOKS.md.

## Risks
- X10 BIOS may not boot NVMe (fallback: tiny SATA/USB `/boot`).
- ARC competes with workloads; capped at 8 GiB by default.

## Consequences
A SATA SSD is not required. Capacity upgrades are `zpool replace` on both disks
of a mirror pair.

## Revisit when
Bulk pool above 80 % used, a second NVMe installed (mirror the fast pool), or the Phase 2 NAS arriving.

## Revision history
- 2026-12-08: decision text edited in place during the design review, before the
  supersede-only rule (ADR 0021) existed. From now on, changes come as a new ADR.
