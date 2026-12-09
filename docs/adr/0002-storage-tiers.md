# 0002: Two storage tiers, NVMe fast and HDD bulk, both ZFS

Status: proposed

## Context
Hardware: 4 x 3.5" bays holding reused 2 TB HDDs, free PCIe slots. Requirement:
the TSDB must never be assumed to live on HDD or NAS.

## Decision
- `fast`: ZFS pool on a partition of an NVMe SSD in a PCIe slot. The OS root is
  ext4 on the same NVMe.
- `bulk`: ZFS pool of two mirrored pairs on the four HDDs.
- Kubernetes sees them as `fast` and `bulk` StorageClasses via OpenEBS ZFS
  LocalPV. Phase 2 adds `bulk-nfs`.

## Reasons
- NVMe in PCIe costs no drive bay and keeps the HDDs available.
- ZFS gives snapshots and `zfs send` from `fast` to `bulk`, which covers the
  non-redundant single NVMe.
- Mirrors over raidz1: old unknown disks, better IOPS, simple upgrades.

## Risks
- X10 BIOS may not boot NVMe (fallback: tiny SATA/USB `/boot`).
- ARC competes with workloads; capped at 8 GiB by default.

## Consequences
A SATA SSD is not required. Upgrading capacity later is `zpool replace` on both
disks of a mirror pair, or a move to the NAS tier.
