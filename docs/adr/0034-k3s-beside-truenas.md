# 0034: k3s beside TrueNAS on one node, with the bulk pool on a virtual disk

Status: proposed

Changes one point of 0025: "the bulk disks are passed through" becomes one of two choices. It makes the exception
to 0002 that is described below. The rest of both stands.

## Context

TrueNAS owns the data disks: their controller is passed through to its VM (0032, 0033). The k3s design expects those
disks for its own `bulk` pool. A disk that two systems write to is lost. `bulk` must still be a ZFS pool inside the
k3s VM: the storage class (OpenEBS ZFS), `syncoid` replication from `fast`, etcd snapshots, host backup, git mirrors
and the restore drill all use it, and `verify` and `status` require it.

## Decision

- TrueNAS keeps every data disk and controller. k3s gets virtual disks only: system, `fast` and `bulk`.
- In the inventory, the server has physical bulk disks **or** one extra disk with `purpose: bulk`, never both.
  `guest-prep.yml` makes the pool on it; the storage role finds a pool that exists and is unchanged.
- `vm.sh` looks in every other VM of the node before it attaches a disk or controller, and refuses one that is in use.
- `rebuild.sh k3s` runs the existing scripts after its own checks. It is not part of `rebuild.sh all`.

## Alternatives

- *`bulk` on NFS from TrueNAS*: no ZFS in the VM, so replication, the restore drill and the `bulk` class would have to
  be rewritten. `bulk-nfs` stays available as an extra class.
- *`bulk` as a virtual disk that lies on the NAS*: survives the loss of the node's disk, but k3s then hangs whenever
  the NAS is away, and it writes to the main pool. Possible later without a change here: it is a storage name.
- *k3s on another node with its own disks*: a second machine that must always run.

## Consequences

- `fast` and `bulk` may lie on one physical disk. Replication then protects against a mistake, **not against a dead
  disk or a rebuild of the node**. ADR 0002's second copy on other disks does not exist in this setup. Data worth
  keeping needs the off-site backup or a copy elsewhere.
- Virtual disks grow until they reach their size. The step refuses when all disks together could outgrow the
  storage, because a full storage stops every VM on it, TrueNAS included.
- No SMART data in the VM; watch the disk on the node.

## Revisit when

- k3s holds data that matters, or the node gets a second SSD.
- `bulk` needs more room than the node's disk can give.
