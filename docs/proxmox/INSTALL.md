# Installing Proxmox VE on the two servers

Not yet run on this hardware. After each step that says **check**, stop if the result differs.

| Server | Proxmox system disk | Boots from | Network |
|---|---|---|---|
| 1U (`pve1`) | one HDD | that HDD | onboard 1GbE (management), SFP+ |
| 4U (`pve2`) | NVMe | **existing rEFInd USB stick** with an NVMe driver (BIOS cannot boot NVMe) | onboard 1GbE (management), SFP+ |

## 0. Before erasing anything

The installer erases its target disk. On **both** servers, under the current OS:

```sh
hostname
lsblk -o NAME,SIZE,TYPE,TRAN,MODEL,SERIAL,MOUNTPOINTS
zpool list 2>/dev/null; sudo k3s kubectl get nodes 2>/dev/null
[ -d /sys/firmware/efi ] && echo UEFI || echo "legacy BIOS"
```

Write down the system disk's **model and serial** and which server runs k3s. If a server
runs k3s or holds data you want, do [MIGRATION](MIGRATION.md) step 1 first. Install the
server without k3s first, so you learn the procedure where nothing is at risk.

Sticks, each labelled:

| Stick | Use |
|---|---|
| Installer | temporary; holds the Proxmox ISO; reused for both servers |
| 4U rEFInd | already made; stays in the 4U |

**Image the rEFInd stick before you start** (on your own computer; `/dev/sdX` = that stick),
so a mistake or a dead stick costs minutes:

```sh
sudo dd if=/dev/sdX of=refind-4u.img bs=4M status=progress
```

## 1. Make the installer stick (on your own computer)

Or boot the installer from the network and skip the stick: [RUNBOOKS](../RUNBOOKS.md#from-a-machine-that-is-not-the-homelab-server).

Download `proxmox-ve_9.3-1.iso` from https://www.proxmox.com/en/downloads and compare:

```sh
sha256sum proxmox-ve_9.3-1.iso
# cc4fc97b9ac3a5712ad5b665195753571923a18e11f5c2ebb113fdc29a50bd36
sudo dd if=proxmox-ve_9.3-1.iso of=/dev/sdX bs=4M conv=fsync status=progress
```

`/dev/sdX` is the whole stick: check with `lsblk`, a wrong letter destroys that disk.
On Windows use Rufus in **DD mode**; on macOS, balenaEtcher.

## 2. BIOS, both servers (Del at power-on)

- Boot mode **UEFI**.
- Virtualization (VT-x) and **VT-d** enabled.
- 4U: the NVMe card's slot option ROM set to **EFI**.
- For network boot instead of a stick: under Advanced > PCIe/PCI/PnP Configuration set **Network Stack**
  to Enabled and **Onboard LAN Option ROM Type** to EFI; IPv4 PXE support then appears and is on. Leave the
  network below the disks and sticks in the boot order. With the defaults (Disabled, Legacy) the server
  skips the network without a message, also when the BMC asks for it.
- F11 at power-on gives the one-time boot menu: pick the `UEFI:` entry of the stick.

## 3. Installer answers, both servers

Choose **Install Proxmox VE (Terminal UI)**, which works well over IPMI.

| Screen | Answer |
|---|---|
| Country, time zone, keyboard | yours |
| Password, email | a strong root password, kept in your password manager |
| Management interface | an **onboard 1GbE** port with a cable in it, not the SFP+ |
| Hostname (FQDN) | `pve1.home.arpa` (1U), `pve2.home.arpa` (4U). Hard to change later |
| Address, gateway, DNS | static, outside your DHCP range |

The target disk differs per server: sections 4 and 5.

Seen with 9.3 (24 December 2026):
- Proxmox names the network ports `nic0`, `nic1`, ... instead of `eno1` or `ens1`. Choose by MAC address.
- Check the time zone on the summary: a wrong one is easy to miss (`timedatectl set-timezone` fixes it).
- Installed over the serial console, the system keeps that console, also in GRUB. For messages on the
  screen too, put `GRUB_CMDLINE_LINUX="console=tty0 console=ttyS0,115200"` in a file in `/etc/default/grub.d/`
  that sorts after `installer.cfg`, then `update-grub`.

## 4. 1U: system on one HDD

1. Power off. **Pull the other drive trays**, leaving only the current system disk. This is
   the surest way not to erase a data disk.
2. Boot the installer. Target disk: that HDD (**check** size and serial). Filesystem
   **ext4** (the default, with LVM-thin).
3. Finish, remove the installer stick, set that HDD first in the boot order, reboot.
4. Power off, put the trays back.

**An HDD is slow for this role.** If the k3s server VM runs on the 1U, etcd and the fast
pool sit on that spinning disk. etcd waits for each write to reach the disk, so expect
slow API responses and possible leader timeouts. Options: [HOST](HOST.md#where-the-server-vm-goes).

## 5. 4U: system on NVMe, started by rEFInd

The stick loads rEFInd, rEFInd loads an NVMe driver, and the firmware can then read the
NVMe. Proxmox therefore installs normally, its boot files stay on the NVMe, and kernel
upgrades never need the stick to change.

### 5.1 Check the stick's configuration

Mount the stick on your computer and open `refind.conf`, next to `refind*.efi`:

| Look for | Do |
|---|---|
| A driver such as `NvmExpressDxe*.efi` in `drivers_x64/` or `drivers/` | keep it |
| `scanfor` without `internal`, or with only `manual` | add `internal`, or add an entry (5.3) |
| `default_selection` or `menuentry` naming Ubuntu | remove or comment it out |
| `dont_scan_dirs` or `dont_scan_volumes` covering the NVMe | remove that item |

### 5.2 Install

1. Keep the rEFInd stick aside or leave it in; the installer does not need it.
2. Boot the installer. Target disk: the **NVMe** (check model and size, not either stick).
   Filesystem **ext4**, the same as the 1U, so both use `local-lvm`.
3. Remove the installer stick, plug in the rEFInd stick, and put it **first** in the BIOS
   boot order (the installer may have changed the order).
4. In the rEFInd menu pick the Proxmox entry on the NVMe. Check the web UI comes up.

On 24 December 2026, installed over the network with the stick left in, rEFInd started Proxmox by itself and
the boot order needed no change. Section 5.3 was not needed.

### 5.3 If rEFInd does not offer Proxmox, or it does not start

Add to `refind.conf`, then pick it from the menu:

```
menuentry "Proxmox VE" {
    volume <PARTUUID-of-the-NVMe-EFI-partition>
    loader /EFI/proxmox/grubx64.efi
}
```

Get the PARTUUID from the installer's debug shell with `blkid` (the `vfat` partition on the
NVMe). If the NVMe does not appear in rEFInd at all, the driver is not loading: restore
the image of the stick and check it still boots what it did before.

If GRUB starts but cannot find its files, reinstall with filesystem **zfs (RAID0)**, ARC
max about `8192` MiB. Proxmox then uses systemd-boot with the kernel on the EFI partition
(`loader /EFI/systemd/systemd-bootx64.efi`), and `vm_storage` for that node is `local-zfs`.

Once it boots reliably, set `default_selection "Proxmox"` and a short `timeout` so the
server comes back unattended after a power cut. Test that with one cold boot.

## 6. After installing, both servers

Open `https://<address>:8006`, log in as `root`.

1. **Repositories** (node, Updates, Repositories): disable the `enterprise` entries, add
   **No-Subscription**. With a subscription, keep enterprise.
2. Update and reboot: `apt update && apt full-upgrade && reboot`.
3. **check**:

   ```sh
   pveversion
   ip -br link                   # note the SFP+ interface name
   ethtool -i <sfp-interface>    # driver
   ethtool <sfp-interface>       # 10000Mb/s, link detected
   dmesg | grep -e DMAR -e IOMMU
   ```
4. Continue with [HOST](HOST.md): storage bridge, then passthrough. In `proxmox/.env`
   keep `MLX4_FORCE_ETH=0`.

## 7. If the rEFInd stick dies

The system on the NVMe is intact. Write your image to a new stick
(`sudo dd if=refind-4u.img of=/dev/sdX bs=4M`) and boot. Take a new image whenever you
edit `refind.conf`, or keep a prepared second stick.
