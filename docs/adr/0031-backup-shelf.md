# 0031: A backup shelf behind the TrueNAS VM, powered only during backups

Status: proposed

Extends 0025.

## Context
The main storage is a pool of four disks owned by a TrueNAS VM on a Proxmox node. A SAS disk shelf is
available for a second copy. It is loud and uses power, and is needed only while a backup runs. A
switched PDU can control it.

## Decision
- The shelf's HBA is passed to the **existing** TrueNAS VM. The shelf holds one pool of its own.
- `proxmox/truenas/shelf.sh`, on the Proxmox node, runs the cycle: power on, import, replicate, scrub when due, export, power off.
- TrueNAS is changed only through its API (`midclt` over SSH). Pools are exported without deleting settings.
- **Power is cut only after the export is confirmed.** Any doubt leaves the shelf on and notifies.
- The PDU is a command in `proxmox/.env`, not a driver in this repository.

## Reasons
Local replication needs both pools in one system. TrueNAS supports pool changes only through its
interface and API, and its import re-enables the shares and tasks that the export disabled. The import list shows the pool as
ONLINE only when all disks answer, which replaces guessing how long a shelf takes to start.

## Alternatives
- udev and systemd import on a plain Linux host: would need the disks outside TrueNAS, and udev rules in the
  appliance do not survive its updates.
- A second TrueNAS VM or machine for the shelf: replication over the network and one more system to update.
- Shelf always on, disks spun down: the shelf's fans and power supplies keep running.
- A Kubernetes StorageClass on the shelf: pods would hang whenever it is off.

## Consequences
The copy is offline most of the time, which limits what ransomware or a mistake can reach. It is not off-site: fire, theft or a
compromised TrueNAS during a backup can take both copies. Source snapshots must outlive the gap between backups.
A TrueNAS release can change the API: run `on`, `backup` and `off` by hand after each upgrade.

## Revisit when
The shelf is needed more than once a day, or TrueNAS can switch and import a shelf by itself.
