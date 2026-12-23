# Migrating the running server into a VM

**Installing Proxmox erases its target disk.** Find out first which server runs k3s and
which disk holds its OS and fast pool ([INSTALL](INSTALL.md) step 0).

**Where you can, install onto a different disk and put the old one on a shelf.** Refitting
it is then your rollback. The HDD pool moves to the VM, so keep the premigration snapshot
and do not run `zpool upgrade` until you are satisfied. If you install over the old system
disk, there is no such rollback: copy the replica data to another machine first.

Plan for downtime. The steps below have not been rehearsed: rehearse on spare disks if
you can.

## 1. While the old server is still running

```sh
sudo k3s etcd-snapshot save --name premigration
sudo systemctl start homelab-replicate.service homelab-host-backup.service
sudo zfs list -r fast/k8s bulk/k8s          # record volume names and sizes
sudo k3s kubectl get pv -o wide > pv.txt    # which claim owns which volume
```

Copy to another machine: `instance.yml`, the age key, the off-site password, `pv.txt`,
and all of `/etc/homelab` (telemetry tokens, WireGuard key, Tailscale credentials).
Run `./deploy restore-drill` once and confirm it passes.

Then stop k3s, run the replication one last time, and release the pool:

```sh
sudo systemctl stop k3s && sudo /usr/local/bin/k3s-killall.sh
sudo systemctl start homelab-replicate.service
sudo zfs snapshot -r bulk@premigration       # apps are stopped, so this is consistent
sudo systemctl stop zfs-zed smartmontools
sudo zpool export bulk
sudo poweroff
```

## 2. Build the host and VM

1. Install Proxmox ([INSTALL](INSTALL.md)). **Do not import `bulk` on the host.**
2. In `inventory.yml`: `host:` = the old hostname, `import_pools: [bulk]`, and `hostpci`
   or `disk_passthrough`. Size the fast disk to hold the old fast pool.
3. `proxmox/orchestrate.sh template vms prep`. `prep` imports `bulk`.

## 3. Put the old host configuration back BEFORE the first deploy

In the server VM, restore `/etc/homelab/` from your copy (mode 0700, owner root); without it the
deploy makes new site tokens and a new WireGuard key. Do not restore `/var/lib/homelab` or
`/etc/netplan`.

The deploy then sets the old backups aside by itself before anything writes there (ADR 0026):
`bulk/replica/fast-k8s-before-<date>`, `/bulk/backups/host-before-<date>` and
`/bulk/backups/etcd-before-<date>`. **Check that your checkout has it:**
`ls ansible/roles/protect/tasks/previous.yml`. If that file is missing, update first.

## 4. Deploy and restore data

`proxmox/orchestrate.sh deploy kubeconfig`. Never set `HOMELAB_ALLOW_WIPE`.

**All volumes come up empty, on both classes**, under new names. The old data is in
`bulk/replica/fast-k8s-before-<date>/<old>` (fast) and `bulk/k8s/<old>` (bulk). Match
claims with `pv.txt`. For each: scale the app to zero (suspend its Flux Kustomization so
it stays there), then

```sh
sudo zfs list -t snapshot -d 1 bulk/replica/fast-k8s-before-<date>/<old>
sudo zfs send bulk/replica/fast-k8s-before-<date>/<old>@<newest> | sudo zfs receive -F fast/k8s/<new>
sudo zfs send bulk/k8s/<old>@premigration | sudo zfs receive -F bulk/k8s/<new>
```

If `receive -F` refuses because the new volume already has snapshots (sanoid runs hourly),
destroy those first: they are snapshots of an empty volume.

Time-series data: follow [RUNBOOKS](../RUNBOOKS.md) ("The NVMe died").

Restoring the etcd snapshot instead (keeping old volume names) is possible in principle
with `k3s server --cluster-reset` and the old server token, but has not been tried here.

## 5. After

- `proxmox/validate.sh`, `./deploy status`, and check each app's data.
- Tailscale: the VM is a new node with a new address. Update clients and ACLs.
- WireGuard and LAN DNS: move port forwards and records to the VM address.
- Keep the premigration copies and the old NVMe for at least one backup cycle.

## Rollback

Only if you kept the old disk: shut down the VM, power off, refit it (and the old boot
stick if it had one), boot. Old Ubuntu finds its fast pool and
etcd as they were. Then `sudo zpool import -f bulk`. The HDDs now include what the VM wrote;
rename the set-aside replica back over the new one before replication runs.
