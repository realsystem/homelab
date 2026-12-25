# 0033: Unattended rebuild of a Proxmox node, armed for one boot

Status: proposed

Replaces the "Interactive only" rule of 0029; the rest of 0029 and 0030 stands.

## Context

ADR 0029 forbade an automated installer in network boot, because a machine that boots from the network by
accident would be erased. Rebuilding a node by hand takes an evening, and steps that exist only in someone's
memory get lost. The owner wants to wipe a node and get the same system back, keeping only the data disks.

## Decision

- The menu stays as it is: its default is the machine's own disk, and it has no unattended entry (HL-011).
- A machine installs without questions only while it is **armed**: a file with its MAC address lies on the
  boot server. The file and the answers disappear after one download, or after 30 minutes. A later network
  boot finds the menu again, so there is no reinstall loop.
- The answer file names the boot disk by its exact serial number. If that disk is not there, nothing is installed.
- One script, `proxmox/rebuild/rebuild.sh`, runs all steps from the owner's computer. Settings and secrets stay
  there. The boot server sees public SSH keys and the hash of a random password that is replaced later.
- TrueNAS is installed through the installer's own API, in a VM that has only its empty boot disk. The disk
  controllers are attached afterwards. The main pool is then found and imported through TrueNAS's API;
  no step can create or change one. The backup shelf stays a separate, attended step.

## Alternatives

- *Proxmox's DHCP option 250 or a DNS record*: applies to every machine on the network, not to one.
- *A fixed per-machine entry*: reinstalls at every network boot.
- *Restoring a TrueNAS settings file*: needs a file from the same release and carries every old setting along.
  It stays useful after a rebuild when there are many shares and users.
- *Terraform or a configuration management server*: another system to keep running for one node.

## Consequences

- Whoever controls `homelab_pxe_auto_operator` on the boot server, or can answer DHCP on that network segment,
  can erase a machine that boots from the network. Boot files travel over plain HTTP, as before.
- The TrueNAS installer's API is not documented for this use. A new release can change it: try it in a VM first.

## Revisit when

- TrueNAS documents an answer file or a stable installer API.
- More than two machines are rebuilt this way.
