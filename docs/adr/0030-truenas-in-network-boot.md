# 0030: TrueNAS in the network boot menu

Status: proposed

Extends 0028 and 0029. Their other rules stand: interactive only, the local disk as default (HL-011).

## Context
A TrueNAS VM on a Proxmox node keeps shares, snapshots and disk health in one place. Proxmox can start
the VM from an uploaded ISO, but the boot server already holds the installers for everything else, and a
physical machine should be installable the same way.

## Decision
- The menu can offer the TrueNAS installer, on when `homelab_pxe_truenas_iso_url` is set. Two entries:
  on the screen and on the serial console. The ISO hash is required.
- The installer's initrd fetches the whole ISO over HTTP into memory (`fetch=`, from Debian live-boot).
- A three-line hook, added to the initramfs by iPXE, links `/cdrom` to the fetched ISO.

## Reasons
TrueNAS documents no network boot. Its installer looks for its media only on drives, so with `fetch=`
alone it starts and then fails when copying. The hook uses live-boot's own hook directory; the ISO, kernel and initrd stay as
published.

## Alternatives
- Upload the ISO to Proxmox: works, for VMs only, and stays the fallback.
- Hand the ISO to the kernel as a memory disk: BIOS only.
- Repack the ISO or initrd: a changed copy to maintain for every release.

## Consequences
A TrueNAS release can change its installer and break the hook. CI checks only that the hook and the address of the ISO arrive, with
a stand-in ISO: try each new release in a VM before relying on it. The client holds the ISO in memory.

## Revisit when
TrueNAS documents network boot, or a release no longer finds `/cdrom`.
