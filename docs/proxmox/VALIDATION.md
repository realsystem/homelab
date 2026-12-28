# Validation and troubleshooting

## Run

```sh
proxmox/validate.sh --dry-run                        # list the checks
proxmox/validate.sh                                  # creates short-lived probe pods
proxmox/validate.sh --reboot-test k3s-cp-1 --yes     # reboots the VM and re-checks
proxmox/validate.sh --reboot-test k3s-worker-1 --yes
```

Covers: VM state, guest agent address, cloud-init, unique machine-ids, NIC speed and
errors (when `STORAGE_NIC` is set), nodes, CoreDNS, flannel, stuck pods, DNS from a pod,
`./deploy status` (pools, PVC write on each class, Flux, listeners), `bulk-nfs`, reboot
recovery. Flannel is built into k3s, so there are no CNI pods to check.

## What has been tested

| Tested offline | How |
|---|---|
| Inventory rules, dry runs, create/re-create/destroy guards, rebuild, adding disks, storage bridge stanza | `proxmox/tests/run.sh` with a stub `qm` |
| Backup shelf: order of steps, no power cut unless exported, waiting for disks, failures | `proxmox/tests/shelf.sh` with a stub TrueNAS and PDU |
| Unattended rebuild: erases only a named disk, no secret on the boot server, TrueNAS only on a single empty disk | `proxmox/tests/rebuild.sh` with stubs; CI `pxe`: an armed machine installs once, its next boot is normal |
| TrueNAS VM, pool, tasks and timer: only listed unused disks, nothing existing changed | `proxmox/tests/truenas.sh` with stubs |
| Shell, YAML, Ansible | shellcheck, yamllint, ansible-lint (production), syntax check; CI runs shellcheck and `tests/run.sh` |
| k3s beside TrueNAS: refusals before any change, no disk for two VMs, a failure halfway, a repeated run | `proxmox/tests/k3s.sh` with a stub node |
| Physical worker: only the named disk, only a machine that is off, one offer at a time, emptied before it is switched off | `proxmox/tests/worker.sh` with stubs; CI `pxe`: an armed machine gets the Ubuntu installer with its answers |
| Backup server: only the named disk, only a machine that is off, datastores only on empty disks, the token shown nowhere | `proxmox/tests/pbs.sh` with stubs; CI `pbs-install`: the real installer in a virtual machine, a backup and restore, a second installation that keeps the datastores; by hand (2026-12-28) in a VM on real Proxmox VE: `connect`, a VM backed up and restored before and after a reinstall, a refused delete |
| Firewall for workers | rendered: identical with an empty list; `nft -c` passes with one |

**Tested on hardware (2026-12-24):** controller passthrough to a TrueNAS VM, across a reboot of the host; the backup shelf with test data
and its PDU ([SHELF](SHELF.md)).

**Tested on hardware (2026-12-25):** `rebuild.sh k3s` on Proxmox VE 9.3 beside a running TrueNAS VM: template, one server VM (12 cores,
32 GB, virtual `fast` and `bulk` disks on one NVMe), `./deploy`, and all checks of `validate.sh`, in about 14 minutes.
A second run passed again and left both VMs' settings unchanged. A third run turned on the LAN gateway; a web page on a pool
address outside the LAN's own range answered through a static route to the VM. After a restart of the VM everything came back;
Flux needs 2 to 3 minutes until every layer reads Ready again.

**Physical worker (2026-12-25), real Ubuntu 26.04 installer:** first in a VM with two disks: install, join, `off`, `on`, and a second install and
join under the same name by `worker.sh all` in 12 minutes. The other disk had the same checksum afterwards. With a serial number that no disk has,
the installer stopped before the disk step, with zero writes to both disks. Then on a physical machine (legacy BIOS, IPMI, one hard disk):
install 21 minutes, join, a web page served by a pod on it, `off` and `on` (2.5 minutes until Ready).

**On demand (2026-12-25), on hardware ([ADR 0036](../adr/0036-on-demand.md)):** with `onboot` off no VM started with the node. A worker started without its
server warned and powered itself off after 10 minutes; one that was switched off by its BMC left the cluster after about 3 minutes. From everything off, node,
k3s VM and worker were `Ready` in about 6 minutes, started one after the other by Home Assistant.

**Not tested:** a server that disappears while its worker runs, a physical worker with UEFI, the step right after a node was rebuilt, physical bulk disks in the k3s VM, the storage NIC, NFS and the Flux
`bulk-nfs` layer, worker VMs, migration, restoring k3s data after a node rebuild, LAN names with HTTPS and private exposure in a VM.

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Two VMs get the same DHCP lease, or a node replaces another | cloned machine-id | The template never boots, so this should not happen. If it did: `sudo truncate -s0 /etc/machine-id; sudo systemd-machine-id-setup; sudo reboot` before joining |
| SSH or apt fails right after first boot | cloud-init still configuring network or apt | `cloud-init status --long`; `journalctl -u cloud-init`; re-run `prep` |
| First boot: no answer on the VM's address for about 2.5 minutes, `Unable to rename interfaces` in the log | the 26.04 image brings the network card up before cloud-init can rename it; systemd then waits 2 minutes | nothing: `prep` waits up to 10 minutes. Later boots are fast |
| `qm agent` times out | agent not installed yet (vendor snippet) | `qm config <id> \| grep cicustom`; the snippets content type must be on the storage |
| `REMOTE HOST IDENTIFICATION HAS CHANGED` | VM rebuilt | `ssh-keygen -R <address>` after confirming you rebuilt it |
| kubelet complains about swap or cgroups | swap re-enabled, or an old template | `swapon --show`; `stat -fc %T /sys/fs/cgroup` (expect `cgroup2fs`); re-run `./deploy` |
| `modprobe zfs` fails | reduced cloud kernel | `prep` installs `linux-generic linux-modules-zfs-generic` and reboots; check `uname -r` |
| `inventory invalid: ... bulk pool's disks` | neither `hostpci`, `disk_passthrough` nor a disk with `purpose: bulk` set | see HOST, "IOMMU"; the deploy cannot run without them |
| `prep`: no disk with serial `hl-fast` | disk missing or serial not exposed | `lsblk -o NAME,SIZE,SERIAL`; `qm config <id>` |
| Preflight: no room for the fast pool | partition missing | re-run `prep`; `ls -l /dev/disk/by-partlabel/` |
| `zpool import`: pool was in use by another system | not exported on the old host or VM | confirm nothing else has it, then `zpool import -f bulk` |
| Pods hang on an NFS volume | node 2 down or stale handle | `hard` mounts wait; restore node 2, then delete the pod. Last resort `umount -f -l` |
| `mount.nfs: access denied` | client not in `NAS_NFS_CLIENTS` | `zfs get sharenfs`; `exportfs -v` |
| Worker never Ready | server firewall | the deploy admits the workers of the inventory (`homelab_cluster_allow_v4`); `sudo nft list set inet homelab cluster_v4` |
| LAN address unreachable | Proxmox firewall filtering on the VM NIC | keep `firewall=0` on that NIC |
| Large transfers stall, ping works | MTU mismatch | `ping -M do -s 8972`; lower to 1500 |
| Heartbeat says backup stale after migration | replication failed | `journalctl -u homelab-replicate`; see MIGRATION step 3 |
