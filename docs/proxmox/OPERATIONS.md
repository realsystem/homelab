# Storage, backup, upgrade and power

## Storage classes

| Class | Backed by | Use for |
|---|---|---|
| `fast` (default) | ZFS on the server VM's second virtual disk | databases, TSDB |
| `bulk` | ZFS on the passed-through HDDs | large local data |
| `bulk-nfs` | node 2 over NFS 4.1, `Retain` | files that workers must reach, or that should outlive node 1 |

`bulk-nfs` is applied when `nfs_server` is set in the inventory. It uses `hard` mounts:
if node 2 is down, I/O blocks instead of corrupting. Do not put etcd or databases on it.

## Dedicated disks and snapshots

- Data lives on separate virtual disks or passed-through disks, never on the OS disk, so
  the OS disk can be rolled back or rebuilt on its own.
- `qm snapshot` and `vzdump` cover virtual disks only. Passed-through disks are excluded
  (`backup=0`); their protection stays sanoid, replication and restic.
- Raw-path `disk_passthrough` is expected to block `qm snapshot`; use `vzdump`.
- The guest agent freezes the ext4 root during a backup. **ZFS is not frozen**: the fast
  disk in a backup is crash-consistent, not application-consistent.
- Rolling back a VM snapshot rewinds OS and fast disk, **not** `bulk`. The replica then has
  snapshots newer than the source: rename it aside before replication runs again.

```sh
# on node 1
pvesm add nfs nas-backup --server <node2> --export /<pool>/backups/vzdump --content backup
vzdump 110 --storage nas-backup --mode snapshot --compress zstd
```

Schedule it under Datacenter, Backup. Keep restic off-site as well: node 2 shares the
building and the power with node 1.

## Upgrades

### k3s

1. `proxmox/validate.sh` is clean.
2. `vzdump 110 --storage nas-backup --mode snapshot`.
3. Bump `k3s_version` in Git. In the server VM: `git pull && sudo ./deploy upgrade`. It
   takes an etcd snapshot and ZFS snapshots, verifies, and puts the old binary back on failure.
4. Workers: pull the same commit on your operator machine, then `proxmox/orchestrate.sh agents` drains, upgrades and uncordons one at a time. A physical one: `proxmox/rebuild/worker.sh join NAME`.
5. `proxmox/validate.sh`.

Rollback: [RUNBOOKS](../RUNBOOKS.md) ("An upgrade went wrong"). Last resort:
`qmrestore` the backup from step 2, mindful of the `bulk` note above.

### Guest OS

The repository's unattended upgrades still apply, with a reboot window.

### Proxmox host

Not automatic. Back up the VM, `qm shutdown 110`, `apt update && apt full-upgrade`,
reboot, `proxmox/validate.sh`. Read the release notes before a major version.

## Rebuild from scratch

```sh
# in the server VM first, so the next VM can import the pool cleanly
sudo systemctl stop k3s && sudo /usr/local/bin/k3s-killall.sh
sudo zpool export bulk
# then
proxmox/vm/vm.sh rebuild k3s-cp-1 --yes --unprotect   # destroys OS and fast disks
ssh-keygen -R <vm-address>
proxmox/orchestrate.sh prep
```

Then follow [MIGRATION](MIGRATION.md) steps 3 and 4. The old host configuration is in
`/bulk/backups/host/etc/homelab/`. Rebuild the template alone with
`proxmox/template/build-template.sh --force k3s-cp-1`.

## Change the server VM's address

k3s keeps its address in etcd and in its node record, so changing the VM alone leaves k3s broken. One server, no
workers; done on real hardware on 2026-12-25. On the VM, with `OLD` and `NEW` as addresses:

```sh
sudo k3s etcd-snapshot save --name before-address-change
sudo systemctl disable --now k3s
sudo sed -i 's/OLD/NEW/g' /etc/rancher/k3s/config.yaml /etc/hosts /etc/cloud/templates/hosts.debian.tmpl  # write the dots in OLD as \.
```

On the node: `qm shutdown <id>`, `qm snapshot <id> before-address-change`, `qm set <id> --ipconfig0 ip=NEW/24,gw=<gateway>`,
`qm start <id>`. Set the same address in `inventory.yml`. cloud-init sees a new instance and makes new SSH host keys. On the VM again:

```sh
sudo k3s server --cluster-reset      # keeps the data, renews etcd's own address; ends by itself
sudo mkdir -p /etc/rancher/k3s/config.yaml.d
echo 'disable-network-policy: true' | sudo tee /etc/rancher/k3s/config.yaml.d/99-temporary.yaml
sudo systemctl enable --now k3s
sudo k3s kubectl get nodes -o wide   # repeat until INTERNAL-IP is NEW
sudo rm /etc/rancher/k3s/config.yaml.d/99-temporary.yaml && sudo systemctl restart k3s
```

Without the temporary file k3s stops after two seconds with `failed to find interface with specified node ip`: the
network policy controller reads the old node record before the kubelet has renewed it.

Finish with `rebuild.sh k3s` (or `orchestrate.sh` and `validate.sh`), change static routes that point at the old address,
and delete the snapshot: `qm delsnapshot <id> before-address-change`.

## Power

`vm.sh` sets `onboot` (default on) and the `startup` order from the inventory. With `onboot: false`, and `TRUENAS_ONBOOT=0` for
TrueNAS, VMs start on demand: `qm start <id>`, or Home Assistant ([ADR 0036](../adr/0036-on-demand.md)). The backup shelf needs TrueNAS running. Node 2 should be up
before node 1 if volumes live on NFS; Proxmox orders only VMs on one node, so power node 2
first.

### Shut down node 1

```sh
# optional: stop workloads first (single node: evicted pods stay Pending until uncordon)
kubectl drain k3s-cp-1 --ignore-daemonsets --delete-emptydir-data --timeout=300s
ssh root@<node1> 'qm shutdown 110 --timeout 240 && shutdown -h now'
```

The kubelet's 60 s shutdown grace applies, within the 180 s `down` timeout.

### Cold boot with IPMI

```sh
export IPMI_PASSWORD   # from your password manager; never on the command line
ipmitool -I lanplus -H "$BMC_HOST" -U "$BMC_USER" -E chassis power on
ipmitool -I lanplus -H "$BMC_HOST" -U "$BMC_USER" -E chassis power status
until ssh root@<node1> qm status 110 2>/dev/null | grep -q running; do sleep 15; done
until kubectl wait node --all --for=condition=Ready --timeout=30s; do sleep 15; done
kubectl uncordon k3s-cp-1     # if you drained
proxmox/validate.sh           # CNI, DNS, volumes
```

`kubectl` from your machine needs the tunnel: `ssh -L 6443:127.0.0.1:6443 <user>@<vm>`,
with `KUBECONFIG=proxmox/out/kubeconfig`.

A hard power-off through IPMI or a PDU is crash-equivalent. ZFS and etcd are built to
recover, but use `chassis power soft` when you can.

### UPS

Run NUT on the Proxmox host that has the USB cable (`apt install nut`), with
`SHUTDOWNCMD "/sbin/shutdown -h +0"`; Proxmox then stops VMs in order. The repository's
UPS alerts to ntfy do not apply on the host: configure notifications there.
