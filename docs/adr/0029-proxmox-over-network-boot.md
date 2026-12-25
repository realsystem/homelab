# 0029: Proxmox VE in the network boot menu, and a boot server that is not the homelab server

Status: proposed

Extends 0028. Replaces its sentence "The only installer is Ubuntu Server"; the rest stands.

## Context
The two servers get Proxmox VE (ADR 0025). They are the machines to be installed, so neither can
serve the installer. Another machine that is always on can, but it has its own firewall and services,
and `./deploy` would turn it into a k3s server.

## Decision
- The menu can offer the Proxmox VE installer, on when `homelab_pxe_proxmox_iso_url` is set. Two
  entries: Terminal UI on the screen, and Terminal UI on the serial console.
- **Interactive only.** No answer file, no automated entry. The default stays the local disk (HL-011).
- The ISO hash is required: Proxmox's `SHA256SUMS` lists all ISOs, but ours is pinned in the settings.
- The Ubuntu entry can be turned off (`homelab_pxe_ubuntu_enabled`), which saves its 3 GB.
- `./deploy pxe-server` runs only the settings check, the `pxe` role and its checks. It does not
  touch the firewall, storage or k3s.

## Reasons
Proxmox documents this way of booting (`proxmox-auto-install-assistant prepare-iso --pxe`): kernel,
initrd, and the ISO as a second initrd named `proxmox.iso`. We build the same from the ISO, without
adding Proxmox's repository to the boot server. The serial entry needs no monitor or BMC console.

## Alternatives
- Automated install with an answer file per machine: one wrong boot could erase a disk.
- A USB stick: still documented (docs/proxmox/INSTALL.md) and the fallback.
- A second repository for the boot server: the role and its tests are here.

## Consequences
The client holds the ISO in memory: it needs more than 8 GB of RAM (7 GB failed). Whoever runs `pxe-server` opens the ports in
that machine's firewall.

## Revisit when
Proxmox changes how its installer finds the ISO, or machines are reinstalled often enough to want
answer files.
