# Proxmox host preparation

## Install

Follow [INSTALL](INSTALL.md). 1U: ext4/LVM-thin on one HDD. 4U: ext4/LVM-thin on the NVMe, started by the
rEFInd USB stick. Change the BMC's default password and keep IPMI on a management network.
No script here creates or destroys a data pool.

Both nodes have `local-lvm`. On the 1U that is the HDD: do not put the server VM on it.

## Where the server VM goes

It needs, on one node: about 48 GB of RAM (30 GB at the very least), **SSD or NVMe for etcd and
the fast pool** (ADR 0002), and the four bulk disks.

| Option | Needs | Verdict |
|---|---|---|
| 1U with a SATA SSD in a bay | an SSD of 400 GB or more, preferably with power-loss protection; one bay less for HDDs | simplest |
| 1U with an NVMe adapter | a free slot beside the SFP+ card. It holds VM disks only, so it does not matter that the BIOS cannot boot from it | best, if it fits |
| 4U on its NVMe | 64 GB of RAM or more, and the bulk disks in the 4U | good after a RAM upgrade |
| 1U on the HDD | nothing | no: slow etcd, against ADR 0002 |

For the 1U options: create a volume group with a thin pool on the new disk (node, Disks,
LVM-Thin, Create), for example `ssd-lvm`, and set `vm_storage: ssd-lvm` on that node in the
inventory. With fewer than four HDDs left for the bulk pool, set `homelab_bulk_disk_count` in
`instance.yml` (an existing pool is imported whatever its size).

## Prepare each node

Clone this repository on the node, fill `proxmox/.env` (`STORAGE_NIC` and, if wanted,
`STORAGE_HOST_CIDR`), then:

```sh
proxmox/host/10-host-prep.sh --dry-run
proxmox/host/10-host-prep.sh
```

It installs tools, writes `/etc/network/interfaces.d/vmbr10` (VLAN-aware, MTU from
`.env`), optionally forces the Mellanox port to Ethernet, and sets the BMC to power on
after a power cut. It does not touch `vmbr0` or the boot loader. It refuses if the NIC
already has a stanza in `/etc/network/interfaces`.

## Network

| Bridge | Carries | MTU |
|---|---|---|
| `vmbr0` | management, VM primary NIC, cluster traffic | 1500 |
| `vmbr10` | 10GbE storage and migration, optionally VLAN-tagged | 9000 once verified |

Jumbo frames must be set on both NICs, the bridge, any switch port and the VM NIC.

```sh
ip link show vmbr10                        # mtu 9000
ethtool <nic> | grep -E 'Speed|Link'       # 10000Mb/s
ethtool -S <nic> | grep -Ei 'err|drop'     # should stay at 0
ping -M do -s 8972 -c 3 <peer-storage-ip>  # fails if any hop has a smaller MTU
```

If any check fails, set `STORAGE_MTU=1500` and `storage_mtu: 1500` until it is fixed.

### One bond instead of two bridges

If the switch has 1G and 10G ports in the same network, one bond under `vmbr0` lets 1G take over when 10G
fails. It replaces `vmbr10`, so do not run `10-host-prep.sh`, which would take the 10G port; install its packages by
hand (`ipmitool ethtool driverctl python3-yaml`). In `/etc/network/interfaces`, with `nic2` as the 10G port:

```
auto bond0
iface bond0 inet manual
    hwaddress <MAC of the onboard port>   # keeps the host's MAC address, for reservations in the router
    bond-slaves nic2 nic0
    bond-mode active-backup
    bond-primary nic2
    bond-miimon 100
```

and `bridge-ports bond0` in `vmbr0`. Over SSH, first schedule the way back, for example
`systemd-run --on-active=120` with a command that restores the old file and runs `ifreload -a`, and cancel it when the new
setup works. Test with `ip link set nic2 down`: on 24 December 2026 no ping of 160 was lost.

## IOMMU and passing the existing disks to the server VM

VT-d in the BIOS; add `iommu=pt` (and `intel_iommu=on` if the kernel does not enable it)
to `/etc/default/grub` and run `update-grub`, or to `/etc/kernel/cmdline` and run
`proxmox-boot-tool refresh`, depending on how the node boots. Reboot, then:

```sh
proxmox/host/20-passthrough.sh report
```

| Result | Do |
|---|---|
| The controller holding the four HDDs is alone in its group | `20-passthrough.sh bind <pci>`, set `hostpci` in the inventory. SMART works in the guest |
| It shares the group with other devices | Set `disk_passthrough` to the four `/dev/disk/by-id/` paths. No SMART in the guest: monitor on the host |

Never use the ACS override patch to split a group: it hides real DMA paths between devices.
The script refuses to bind a controller whose disks the host is using.

**Never import a guest's pool on the host** while the VM can run. Two importers destroy a pool.

## Storage node layout

Set `NAS_POOL`, `NAS_NFS_CLIENTS` (the server VM's address and any workers) and
`NAS_BACKUP_CLIENTS` (node 1's address), then run `host/30-storage-node.sh --dry-run`
and again without the flag.

| Dataset | Use | Notes |
|---|---|---|
| `<pool>/iso` | ISOs and images | `recordsize=1M` |
| `<pool>/vmdata` | zvols for VMs on node 2 | add as Proxmox `zfspool` storage |
| `<pool>/backups/vzdump` | backups of node 1's VMs | NFS export |
| `<pool>/k8s-nfs` | `bulk-nfs` volumes | NFS export, `no_root_squash` to listed clients only |

Pool shape: mirrors for VM disks; RAIDZ2 is reasonable for backups and bulk files.
The export trusts client addresses, so keep it on the storage network.
iSCSI (for example with democratic-csi) is not implemented here.

## TrueNAS in a VM instead

TrueNAS can own the disks instead of `30-storage-node.sh`. It needs their whole controller, alone in its IOMMU group. Single disks give it no SMART
data. Tried on 24 December 2026 with 25.10.10 and an existing pool of four disks:

```sh
qm create <id> --name truenas --ostype l26 --machine q35 --bios ovmf \
  --efidisk0 local-lvm:1,efitype=4m,pre-enrolled-keys=0 --cpu host --cores 4 \
  --memory 16384 --balloon 0 --scsihw virtio-scsi-single \
  --scsi0 local-lvm:32,discard=on,iothread=1,ssd=1,serial=truenas-boot \
  --net0 virtio,bridge=vmbr0 --serial0 socket --agent 1 --boot 'order=scsi0;net0'
```

1. Start it: the empty disk falls through to the network boot menu (RUNBOOKS, "Install TrueNAS"). The serial console is `qm terminal <id>`.
2. `qm set <id> --onboot 1 --startup order=1,up=120,down=180`, then test `qm shutdown <id>`.
3. Moving from a physical TrueNAS: its settings backup still names the old network ports. Before the upload, change them in a copy of
   the backup (tables `network_interfaces`, `network_lagginterface`, `network_lagginterfacemembers` in `freenas-v1.db`), or fix the network at the VM's
   console afterwards.
4. **SSH keys are in the backup only if they were entered in the user's settings**, not if they were added to `authorized_keys` by hand.
5. Take a new backup from the VM.
6. Shut the VM down, `20-passthrough.sh bind <pci>`, `qm set <id> --hostpci0 <pci>,pcie=1`, start it. The pool came back by itself.

On Intel C610 boards (X10) the 6-port SATA controller shares its group with chipset functions the host needs, but the 4-port **sSATA** controller is alone:
put the data disks on the S-SATA ports. "Cannot reset device" at each start of the VM did no harm there.

A soft shutdown of the host (`ipmitool chassis power soft`) stops the guests first, each within its `down=` time. TrueNAS ignores the
request while it is still booting, and is then forced off when that time is over.

## One cluster or two standalone hosts

**Two standalone hosts are recommended.** The server VM has local disks and passed-through
hardware, so it cannot migrate, and there is one k3s server either way.

If you want one Proxmox cluster for a single UI:

```sh
pvecm create homelab                 # node 1
pvecm add <node1-address>            # node 2, BEFORE it has any VM
apt install corosync-qnetd           # on a third, always-on machine
apt install corosync-qdevice         # on both nodes
pvecm qdevice setup <qnetd-address>  # once, from a node; needs root SSH to the qnetd host
pvecm status                         # expect 3 votes
```

| Node 1 off (IPMI/PDU) | Node 2 | k3s |
|---|---|---|
| Standalone hosts | unaffected | down |
| Cluster with qdevice | quorate (2 of 3) | down |
| Cluster without qdevice | `/etc/pve` read-only; no VM start or config change. Emergency: `pvecm expected 1` | down |

A qdevice keeps node 2 manageable. It does not give k3s any availability.

## Pinning the server VM

Proxmox has no per-VM "no migration" switch. What keeps the VM in place: local disks,
`hostpci`, and **not** adding it as an HA resource. `vm.sh` also sets `protection=1` so it
cannot be removed by accident. Do not add it to HA.
