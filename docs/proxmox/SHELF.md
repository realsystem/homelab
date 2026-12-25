# Backup shelf: on for a backup, off the rest of the time

A disk shelf behind the TrueNAS VM holds a second copy of the main pool. A timer switches it on
through a PDU, replicates, exports the pool and cuts the power
([ADR 0031](../adr/0031-backup-shelf.md)). Written against the source of TrueNAS 25.10.10.
**Not yet run against a real TrueNAS, PDU or shelf.**

```
PDU on -> all disks there -> import -> replicate -> scrub if due -> export -> check -> PDU off
```

The power is cut only after TrueNAS says the pool is gone. If the export fails, a job is still
running, or TrueNAS does not answer, the shelf stays on and you get a notification.

This copy shares the room and the server with the main pool. It does not replace an off-site backup.

## Set up once

### 1. Controller

1. Shut the TrueNAS VM down, then the host. Fit the SAS HBA (IT mode) and connect one cable to the shelf.
2. A new card can change PCI addresses. Before the VM starts, compare `20-passthrough.sh report` and
   `driverctl list-overrides` with the VM's `hostpci0`. Correct both if the disk controller moved.
3. The HBA must be alone in its IOMMU group. Then, with the VM off:

```sh
proxmox/host/20-passthrough.sh bind <hba-pci-address>
qm set <id> --hostpci1 <hba-pci-address>,pcie=1,rombar=0   # rombar=0: do not run the card's boot ROM
```

### 2. Disks

Switch the shelf on at the PDU by hand. In the TrueNAS shell:

```sh
lsblk -d -o NAME,SIZE,LOG-SEC,SERIAL,WWN
ls -l /dev/disk/by-id/ | grep wwn-
```

Disks from NetApp shelves often have 520-byte sectors and show no size. This **erases the disk** and
can take hours. Check the serial first:

```sh
sudo sg_format --format --size=512 /dev/disk/by-id/wwn-<disk>
```

### 3. Pool and replication, in the TrueNAS web interface

1. Create a pool **only from shelf disks**. RAIDZ2 suits backups. Never add a shelf disk to another pool.
2. Keep the system dataset and apps on the main pool.
3. Create a replication task: source on this system, destination on this system, target `<shelf pool>/<name>`.
   Untick **Run Automatically**. Several tasks are fine; the script runs every one that writes to the shelf's pool.
4. **Keep the source's snapshots longer than the longest gap between backups**, for example 8 weeks for
   a weekly run. Without a common snapshot the next replication cannot be incremental. "Save Pending
   Snapshots" is not a substitute: the task is disabled while the shelf is off.

### 4. PDU

Any command works. The shelf has two power supplies: switch **both** outlets, and no others.
Label them, and check the outlet numbers with something harmless plugged in. Example for an APC switched PDU over SNMP
(`apt install snmp`), outlets 5 and 6; other brands use other addresses, so check your manual:

```sh
SHELF_PDU_ON='for o in 5 6; do snmpset -v1 -c "<community>" <pdu> 1.3.6.1.4.1.318.1.1.12.3.3.1.1.4.$o i 1 || exit 1; done'
SHELF_PDU_OFF='for o in 5 6; do snmpset -v1 -c "<community>" <pdu> 1.3.6.1.4.1.318.1.1.12.3.3.1.1.4.$o i 2 || exit 1; done'
SHELF_PDU_STATE='for o in 5 6; do snmpget -v1 -c "<community>" -Oqve <pdu> 1.3.6.1.4.1.318.1.1.12.3.5.1.1.4.$o; done | sed "s/^1$/on/; s/^2$/off/"'
```

Set the outlets to stay off when power returns, so a power cut does not start the shelf.

### 5. Script

On the Proxmox node, as root: `apt install jq`, give root's SSH key to a TrueNAS administrator, connect
once to accept the host key, and fill in the `SHELF_*` lines of `proxmox/.env`. Then:

```sh
proxmox/truenas/shelf.sh status
proxmox/truenas/shelf.sh --dry-run run
```

### 6. First test, by hand

```sh
proxmox/truenas/shelf.sh off      # exports the new pool, then cuts the power
proxmox/truenas/shelf.sh on       # in TrueNAS: pool ONLINE, tasks enabled again
proxmox/truenas/shelf.sh backup   # the first one copies everything
proxmox/truenas/shelf.sh off
ssh <truenas> /usr/sbin/zpool list    # the shelf's pool is not listed
```

### 7. Timer

Set the day in `homelab-shelf.timer`, or with `systemctl edit homelab-shelf.timer`:

```sh
systemctl link /root/homelab/proxmox/truenas/homelab-shelf.service
systemctl enable --now /root/homelab/proxmox/truenas/homelab-shelf.timer
systemctl start homelab-shelf.service; journalctl -u homelab-shelf -f
```

Set `SHELF_NTFY_URL` for failures. Set `SHELF_HEARTBEAT_URL` too: only a missed heartbeat tells you that the timer
itself stopped. Its interval must be longer than the time between backups.

## Restore a file

```sh
proxmox/truenas/shelf.sh on     # then copy from the dataset or its .zfs/snapshot directory
proxmox/truenas/shelf.sh off
```

If the timer fires meanwhile, it backs up and leaves the shelf on.

## Troubleshooting

| Message | Do |
|---|---|
| `did not appear` | power, cable, `lsblk` in TrueNAS. Slow shelf: raise `SHELF_ONLINE_TIMEOUT` |
| `missing disks (DEGRADED)` | reseat or replace the disk. To go on without it: `SHELF_ALLOW_DEGRADED=1` |
| `the export failed` | something uses the pool: a share, a shell in its directory. Close it and run `off` again |
| `replication '...' is disabled` | a failed export leaves tasks and shares disabled. `off`, then `on` enables them again |
| `is SUSPENDED` | the shelf lost power while imported. Restore power and restart the TrueNAS VM, then `on` |
| `UNMANAGED` | someone imported the pool with `zpool`. Run `zpool export` for it, then `on` |
| `TrueNAS does not answer` | VM off, SSH key, or `SHELF_MIDCLT` |
