# 0037: Proxmox Backup Server on its own machine, installed like the other Proxmox nodes

Status: proposed

Extends 0029 (menu entry) and 0033 (unattended installs). Both stand.

## Context

Backups of the VMs should be on another machine than the VMs. Proxmox Backup Server has the same installer as Proxmox VE,
with the same answer file. The machine at hand is an old server that boots only the old way (BIOS), behind a RAID controller.

## Decision

- The boot server offers a second Proxmox product. The tasks and boot script of Proxmox VE take the product as a parameter.
  Each product asks for an answer file of its own name, so neither can take the answers of the other.
- `proxmox/rebuild/pbs.sh` runs the steps from the owner's computer, as `worker.sh` does. What runs on the machine is one script,
  `proxmox/pbs/server.sh`, sent over SSH; the machine gets no copy of this repository.
- The disk is named by its exact serial number, never by a device name. Kernel names depend on the controller and its driver.
- Kernel options and the serial console belong to one machine, so they are in its offer, not in the boot server's settings.
- **The datastore is a separate step.** It takes only disks that are named and empty, and needs `--yes`. It never wipes. After a
  new installation, `--reuse` takes over the datastore that is there.
- Proxmox VE gets a token that can back up and restore, with the role `DatastoreBackup`. Pruning is a job of the backup server, so
  a Proxmox VE node that is taken over cannot shorten the history of others.

## Alternatives

- *Debian with a preseed file and the package repository*: a second way to install, with its own partitioning and network setup.
- *Backup Server in a VM*: the backups would be on the machine they are for.
- *The installer's own first-boot script*: runs unseen, and what it needs would have to lie on the boot server.
- *The community's Ansible or Terraform modules*: another dependency for one machine and five commands.

## Consequences

- The boot server needs about 3 GB more disk, the machine enough memory to hold the ISO.
- CI installs the real ISO in a virtual machine (`pbs-install`), when something it uses changes. It downloads about 1.5 GB.
- This machine shares the building with the others. It does not replace an off-site copy.

## Revisit when

- A second backup server is wanted (then: sync jobs, and a list of machines instead of one `pbs.env`).
- The installer's answer format changes.
