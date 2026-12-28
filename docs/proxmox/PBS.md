# Proxmox Backup Server on its own machine

`proxmox/rebuild/pbs.sh` installs Proxmox Backup Server over the network without questions, sets it up, makes its datastore and
connects your Proxmox VE node ([ADR 0037](../adr/0037-backup-server.md)). It runs on your computer with the settings directory of
[`rebuild.sh`](REBUILD.md), and needs `ssh`, `curl`, `openssl` and `ipmitool`.

## Prepare once

1. **Boot server**, in `/etc/homelab/instance.yml`, then `sudo ./deploy pxe-server` (on the k3s server: `sudo ./deploy`):

   ```
   homelab_pxe_pbs_iso_url: https://enterprise.proxmox.com/iso/proxmox-backup-server_4.2-1.iso
   homelab_pxe_pbs_iso_sha256: 2fb299deac3929253712c9c3dfc9237edbe70af83c8848467616b771a1d5453e
   homelab_pxe_auto_operator: <the user you log in with there>
   ```
2. **Your computer**: copy [`rebuild.env.example`](../../proxmox/rebuild/rebuild.env.example) (if you have no `rebuild.env` yet) and
   [`pbs.env.example`](../../proxmox/rebuild/pbs.env.example) to `~/.homelab/rebuild/`, without `.example`, and fill them in.
   Optional: `pbs.root.hash` (`openssl passwd -6`, for the web interface) and `pbs.keys` (more SSH keys).
3. **The disk's serial number.** On any Linux on that machine:

   ```sh
   for d in /dev/sd?; do echo "$d $(udevadm info -q property -n $d | grep ID_SERIAL_SHORT) $(lsblk -dno SIZE,MODEL $d)"; done
   ```

   Nothing installed yet? Choose Ubuntu in the network boot menu and open a shell from its Help menu; nothing is written until you
   confirm a disk. Behind a RAID controller this is the number of the RAID volume. A volume that is made again has a new number.

## Install

```sh
proxmox/rebuild/pbs.sh check                              # changes nothing
proxmox/rebuild/pbs.sh --dry-run install --erase SERIAL   # the answer file
proxmox/rebuild/pbs.sh install --erase SERIAL             # the machine must be off
proxmox/rebuild/pbs.sh setup
proxmox/rebuild/pbs.sh --dry-run datastore                # which disks, and whether they are empty
proxmox/rebuild/pbs.sh datastore --yes                    # formats PBS_DATASTORE_DISKS
proxmox/rebuild/pbs.sh connect
```

| Step | What it does |
|---|---|
| `install` | offers the installer for one boot, starts the machine, waits for the new system. **Erases the disk with that serial number**, and no other |
| `setup` | turns the enterprise repository off and `pbs-no-subscription` on, updates, sets time servers, root's password and SSH keys, restarts for a new kernel |
| `datastore` | makes the datastore on empty disks; garbage collection, prune and verify jobs from `pbs.env`. Repeat it to change the schedules |
| `connect` | makes the user `pve@pbs` with a token for this node, and adds the storage in Proxmox VE. Then choose the VMs under Datacenter, Backup |

Every step after `install` can be repeated. `disarm` withdraws an offer that was not used; it also expires after 30 minutes.

**Install the machine again** and keep the backups: `install`, `setup`, then `datastore --reuse`. The old token is gone with the old
system: remove the storage in Proxmox VE (`pvesm remove pbs`; this deletes no backup) and run `connect` again.

**To use a disk that is not empty**, look at it first, then erase it yourself on the machine: `wipefs -a /dev/sdX`, for its partitions too.

## Try it in a virtual machine first

Without the machine, a VM on a Proxmox VE node can stand in for it, with your real boot server, LAN and node. It needs
BIOS boot (SeaBIOS, machine `pc`), 8 GB without ballooning, an `e1000` card with a fixed MAC address, and virtual disks
with their own `wwn=0x50014380000000NN` (the serial number is then `50014380000000NN`). Use a second settings directory
(`REBUILD_DIR`), and in its `pbs.env` replace the BMC:

```sh
NODE=root@pve.home.arpa ID=9100
pbs_bmc() { # status | pxe | on | off
  case "$1" in
    status) case "$(ssh -n "$NODE" qm status "$ID")" in *running) echo "Chassis Power is on" ;; *stopped) echo "Chassis Power is off" ;; *) return 1 ;; esac ;;
    pxe) ssh -n "$NODE" "qm set $ID --boot 'order=net0;scsi0'" ;;
    on) ssh -n "$NODE" "qm start $ID" ;;
    off) ssh -n "$NODE" "qm shutdown $ID" ;;
  esac
}
```

- A CPU type with AES, such as `Westmere`, does not start on a node whose processor has AES switched off: use
  `--cpu Westmere,flags=-aes`, and look at the node's BIOS setup.
- The boot order stays, unlike a one-time network boot: the menu must then start the disk by itself.
- QEMU's network card ROM is already iPXE, so `undionly.kpxe` is not loaded. A real card's ROM loads it first.
- Restoring over a VM that was itself restored needs `qmrestore --allow-identity-mismatch 1`.

## HP ProLiant DL380 G7

Not yet run on this hardware. In CI the same steps install the real ISO in a virtual machine with BIOS boot and a processor model from 2010.

| Part | Do |
|---|---|
| **VT-d** | Turn it **off** in the BIOS setup (F9, processor options). Proxmox kernels from 6.8 on use it by default, and owners of G7 servers [report hangs](https://forum.proxmox.com/threads/bug-in-proxmox-kernel-6-8-on-hp-dl-5-g7-servers.154896/) until it is off. A backup server does not need it. Also set `PBS_KERNEL_OPTIONS="intel_iommu=off"`; for one owner that alone was not enough |
| **Boot mode** | `PBS_FIRMWARE=bios`. The firmware loads `undionly.kpxe`, which uses the card's own boot ROM, so iPXE needs no driver for it |
| **RAID controller** (Smart Array P410i) | The kernel's `hpsa` driver shows each RAID volume as `/dev/sdX`; the old `/dev/cciss` names are gone. The controller cannot pass single disks through. Make one small RAID 1 volume for the system and one volume for the datastore, in its setup (F8) |
| **Datastore on it** | `PBS_DATASTORE_LAYOUT=ext4` or `xfs` on the one large volume. For ZFS you need a controller that shows the disks themselves; ZFS on RAID volumes cannot repair, and does not see failing disks |
| **Failing disks** | The controller hides them. `smartctl -a -d cciss,0 /dev/sda` reads disk 0, `cciss,1` the next. Nothing here watches them yet |
| **Network** (Broadcom, `bnx2`) | The driver and its firmware are on the ISO. The ISO itself is already in memory when Linux starts; only the answer file is fetched by that driver. `PBS_MAC` is the port with the cable, the one it boots from |
| **Second network port** | Left unused. A bond in the answer file needs a newer installer than 4.2-1; add one later under Administration, Network |
| **iLO 3** | Allow IPMI over LAN in its access settings. Set `PBS_BMC_CIPHER=3` if `check` gets no answer: new `ipmitool` versions start with 17. The virtual serial port is often `PBS_CONSOLE=ttyS1,115200`; the port and speed are in the BIOS setup |
| **Boot order** | Disk before network. The one-time network boot comes from `pbs.sh` |

First test without erasing anything: put the machine on, press F12, and see the menu. Left alone it must boot its own disk. `b` starts the
interactive installer, which stops and asks before it writes.

## When it fails

| It stops with | Do |
|---|---|
| "no Backup Server at ..." | look at the console (iLO remote console). "no disk matching filter" means a wrong `PBS_DISK_SERIAL`; nothing was erased |
| the boot menu appears, or the old system | the one-time network boot did not work: check `PBS_FIRMWARE`, and network boot on that card in the BIOS |
| "boot server is not ready" | `homelab_pxe_pbs_iso_url` or `homelab_pxe_auto_operator` is not set there, or not deployed |
| the installer runs out of memory | it holds the whole ISO in memory. 8 GB was enough for 4.2-1 |
| `setup` stops with "does not have a Release file" | the package server answered with an error. It passed when repeated; `setup` can be run again |
| the boot server's deploy cannot resolve the ISO's host | a DNS failure there. It passed when repeated; check its resolver if it does not |
| "Could not boot image" before the disk starts | normal after the menu's "Boot from the local disk": it hands over to the next boot device |
| "not empty" | an old datastore: `--reuse`. Anything else: see above |
