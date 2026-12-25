# 0032: The TrueNAS VM and the shelf's settings are made by scripts

Status: proposed

Extends 0031. Its rules stand: TrueNAS is changed only through its API, and power is cut only after the export.

## Context
The VM, its passed-through controllers, the shelf's pool and its tasks were set up by hand from a document. A new
deployment would repeat every step, and TrueNAS keeps nothing that is installed or edited on its system disk.

## Decision
- What belongs to Proxmox is made on the node: `host/10-host-prep.sh` (packages), `truenas/vm.sh` (the VM, its controllers)
  and `truenas/install.sh` (the timer).
- What belongs to TrueNAS is made from the node through the API: `truenas/setup.sh`. Nothing is copied into the appliance.
- Values live in `proxmox/.env`. Each script can be repeated and leaves alone what exists; it does not correct differences.
- Creating the pool needs the serial of every disk and `--yes`. Disks that are in use, hold a pool, or appear twice are refused;
  disks with partitions need `--wipe` as well.

## Reasons
The API is the supported way to change TrueNAS, and the login is needed for `shelf.sh` anyway. TrueNAS stores the results in its own
settings, which its settings backup covers.

## Alternatives
- A Terraform provider or Ansible collection for TrueNAS: community projects that follow the API with a delay, for three objects.
- Restore a TrueNAS settings backup: right for rebuilding the same machine, but it holds secrets and names one machine's disks.
- Scripts inside the TrueNAS VM: lost with its updates.

## Consequences
Installing TrueNAS, its first administrator and the SSH key stay manual steps. A TrueNAS release can change the API: run
`setup.sh --dry-run` and the shelf's hand test after each upgrade.

## Revisit when
TrueNAS offers a supported declarative configuration, or more than these few settings need to be scripted.
