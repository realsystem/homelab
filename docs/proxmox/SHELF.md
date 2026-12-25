# Backup shelf: on for a backup, off the rest of the time

A disk shelf behind the TrueNAS VM holds a second copy of the main pool. A timer switches it on
through a PDU, replicates, exports the pool and cuts the power
([ADR 0031](../adr/0031-backup-shelf.md)). Written against the source of TrueNAS 25.10.10.
Tried on 2026-12-24 and 25 on a real TrueNAS 25.10.10 with a DS2246, two SSDs, an AP7930 PDU and 1 GB of test data:
the full cycle, the refusal with an open file, and a restore. **Not yet run:** a full-size backup, the timer, a failure
notification, and the outlets after a power cut. The shelf's disks were ready 51 seconds after the power came on.

```
PDU on -> all disks there -> import -> replicate -> scrub if due -> export -> check -> PDU off
```

The power is cut only after TrueNAS says the pool is gone. If the export fails, a job is still
running, or TrueNAS does not answer, the shelf stays on and you get a notification.

This copy shares the room and the server with the main pool. It does not replace an off-site backup.

## Set up once

On the Proxmox node as root, with `TRUENAS_*` and `SHELF_*` filled in `proxmox/.env` (`chmod 600`). Each script can be repeated and
leaves alone what exists ([ADR 0032](../adr/0032-truenas-by-script.md)). All but `shelf.sh status` accept `--dry-run`.

| Step | Where the change is made | Command |
|---|---|---|
| Packages | Proxmox | `host/10-host-prep.sh` |
| TrueNAS VM, controllers | Proxmox | `truenas/vm.sh create`, install TrueNAS, `truenas/vm.sh attach` |
| Pool | TrueNAS | `truenas/setup.sh disks`, then `truenas/setup.sh pool --yes` |
| Snapshot and replication tasks | TrueNAS | `truenas/setup.sh tasks` |
| Timer | Proxmox | `truenas/install.sh`, after the tests with `--enable` |

### 1. Controller

1. Shut the TrueNAS VM down, then the host. Fit the SAS HBA (IT mode) and connect **one** cable to the shelf. With a second cable
   every disk appears twice, and TrueNAS does not support that.
2. A new card can change PCI addresses. Before the VM starts, compare `20-passthrough.sh report` and
   `driverctl list-overrides` with the VM's `hostpci0`. Correct both if the disk controller moved.
3. The HBA must be alone in its IOMMU group. Add it to `TRUENAS_HOSTPCI` with `rombar=0` (do not run the card's boot ROM):

```sh
qm shutdown <id>; proxmox/truenas/vm.sh attach; qm start <id>
```

### 2. Login to TrueNAS

Add root's public key (`/root/.ssh/*.pub`) to a TrueNAS administrator under Credentials, Users. Connect once by hand to accept
the host key. The user needs no sudo: its role allows `midclt`.

### 3. Disks

Switch the shelf on at the PDU by hand (its power supplies have switches of their own), then `proxmox/truenas/setup.sh disks`.

Disks from NetApp shelves often have 520-byte sectors and show no size. This **erases the disk** and
can take hours. Check the serial first:

```sh
sudo sg_format --format --size=512 /dev/disk/by-id/wwn-<disk>
```

### 4. Pool and tasks

1. Put the serials of the shelf's disks in `SHELF_DISKS` and choose `SHELF_LAYOUT`. RAIDZ2 suits backups.
2. `setup.sh pool --yes` **erases those disks**. It refuses disks that are in use, hold a pool, or appear twice.
   A disk with partitions may hold data and needs `--wipe` as well.
3. `setup.sh tasks` makes a daily snapshot task and a replication task for each dataset in `SHELF_SOURCES`. The replication never
   starts by itself. `shelf.sh` also takes a snapshot just before it replicates.
4. **Snapshots must outlive the longest gap between backups** (`SHELF_SNAPSHOT_WEEKS`, 8 for a weekly run). Without a common
   snapshot the next replication cannot be incremental. An existing snapshot task is not changed: check its lifetime.

The system dataset and apps stay on the main pool. Tasks made in the web interface work too: `shelf.sh` runs every one that writes to
the shelf's pool.

### 5. PDU

Any command works. The shelf has two power supplies: switch **both** outlets, and no others.
Label them, and check the outlet numbers with something harmless plugged in. Example for an APC switched PDU over SNMP
(read on an AP7930), outlets 5 and 6; other brands use other addresses, so check your manual:

```sh
SHELF_PDU_COMMUNITY=<write community>
SHELF_PDU_ON='for o in 5 6; do snmpset -v1 -c "$SHELF_PDU_COMMUNITY" <pdu> 1.3.6.1.4.1.318.1.1.12.3.3.1.1.4.$o i 1 || exit 1; done'
SHELF_PDU_OFF='for o in 5 6; do snmpset -v1 -c "$SHELF_PDU_COMMUNITY" <pdu> 1.3.6.1.4.1.318.1.1.12.3.3.1.1.4.$o i 2 || exit 1; done'
SHELF_PDU_STATE='for o in 5 6; do snmpget -v1 -c "$SHELF_PDU_COMMUNITY" -Oqve <pdu> 1.3.6.1.4.1.318.1.1.12.3.5.1.1.4.$o; done | sed "s/^1$/on/; s/^2$/off/"'
```

Set the outlets to stay off when power returns, so a power cut does not start the shelf.

### 6. Check the settings

```sh
proxmox/truenas/shelf.sh status
proxmox/truenas/shelf.sh --dry-run run
```

### 7. First test, by hand

```sh
proxmox/truenas/shelf.sh off      # exports the new pool, then cuts the power
proxmox/truenas/shelf.sh on       # in TrueNAS: pool ONLINE, tasks enabled again
proxmox/truenas/shelf.sh backup   # the first one copies everything
proxmox/truenas/shelf.sh off
ssh <truenas> /usr/sbin/zpool list    # the shelf's pool is not listed
```

### 8. Timer

```sh
proxmox/truenas/install.sh            # writes the units for this checkout and SHELF_SCHEDULE
proxmox/truenas/install.sh --enable
systemctl start homelab-shelf.service; journalctl -u homelab-shelf -f
```

The node must be on at that time. A missed run starts at the next power-on, after TrueNAS is up.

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
| `did not appear` | the switch on each power supply of the shelf, cable, `lsblk` in TrueNAS. Slow shelf: raise `SHELF_ONLINE_TIMEOUT` |
| `missing disks (DEGRADED)` | reseat or replace the disk. To go on without it: `SHELF_ALLOW_DEGRADED=1` |
| `the export failed` | something uses the pool: a share, a shell in its directory. Close it and run `off` again |
| `replication '...' is disabled` | a failed export leaves tasks and shares disabled. `off`, then `on` enables them again |
| `is SUSPENDED` | the shelf lost power while imported. Restore power and restart the TrueNAS VM, then `on` |
| `UNMANAGED` | someone imported the pool with `zpool`. Run `zpool export` for it, then `on` |
| `TrueNAS does not answer` | VM off, SSH key, or `SHELF_MIDCLT` |
