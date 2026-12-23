# 0026: opt-in network boot for other machines

Status: proposed

## Context
Installing Ubuntu on further machines (k3s agents, spares) needs a USB stick and a monitor each
time. The router owns DHCP on the LAN and should keep doing so.

## Decision
- A host role `pxe`, off by default (`homelab_pxe_enabled`).
- dnsmasq in proxy DHCP mode adds only boot information; the router still hands out addresses.
  It runs from `dnsmasq-base` in its own unit, with DNS off, so it does not touch systemd-resolved.
- Firmware loads iPXE over TFTP; iPXE loads the menu, kernel, initrd and ISO over HTTP (nginx).
- The menu's default is the local disk. The only installer is Ubuntu Server, interactive.
- The firewall opens the ports on one interface, and only while the feature is on.

## Reasons
It works with any router and needs no change there. It runs on the host, not in k3s, because it
needs broadcast traffic on the LAN and should work while the cluster is down.

## Alternatives
- Boot options 66 and 67 on the router: not every router has them, and one file name cannot serve
  both BIOS and UEFI.
- dnsmasq as the full DHCP server: makes the LAN depend on this host.
- Unattended installs (autoinstall): one wrong boot could erase a disk. Needs a per-machine allow list.
- netboot.xyz: many systems, but fetches its menu from the internet (against ADR 0016).
- Diskless clients: every client would depend on this single host.

## Consequences
Anyone on that LAN can load the menu and the installer; no secrets are served. Secure Boot must be
off on the client during the install. About 3 GB on the root disk. Clients must share the server's
network segment.

## Revisit when
Machines are installed often enough to want autoinstall, clients sit on another VLAN, or a client
must keep Secure Boot on.
