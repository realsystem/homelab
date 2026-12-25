# Rebuild a node from nothing

`proxmox/rebuild/rebuild.sh` wipes a Proxmox node and brings it back with its TrueNAS VM and the existing data
pool, without questions ([ADR 0033](../adr/0033-unattended-rebuild.md)). It runs on your computer. The node
installs over the network from a boot server that stays on ([RUNBOOKS](../RUNBOOKS.md#network-boot-install-another-machine)).

| What | After a rebuild |
|---|---|
| Node's boot disk | **erased**: Proxmox, all VMs on it, TrueNAS's own settings |
| Data disks | not written until TrueNAS imports the pool; the pool is found by name and imported as it is |
| Backup shelf | not touched; set up again in an attended step |
| Anything you set by hand in TrueNAS (shares, users, apps) | lost, unless it is in the settings file you upload afterwards |

## Prepare once

1. Boot server: set `homelab_pxe_auto_operator` to the user you log in with ([CONFIG](../CONFIG.md)), and both
   the Proxmox and the TrueNAS ISO. Deploy.
2. Node: UEFI network boot must work on the card in `HOST_BOOT_MAC`, and the node must have a BMC.
   If its firmware cannot boot the system disk, the boot stick stays in ([INSTALL](INSTALL.md)).
3. Your computer: copy `rebuild.env.example` to `~/.homelab/rebuild/rebuild.env` and fill it in. Only you should be
   able to read that directory. Add:

   | File | Content |
   |---|---|
   | `files/root/homelab/proxmox/.env` | the node's settings, with `TRUENAS_MAC`, `TRUENAS_POOL`, `TRUENAS_HOSTPCI` |
   | `files/etc/ssh/ssh_host_*` | optional: the node keeps its SSH identity |
   | `root.hash` | root's password hash for the web interface |
   | `truenas.keys` | SSH public keys for `truenas_admin` |

   **Save them now, while the node works.** Together with this repository they are all that a rebuild needs.
4. In TrueNAS: System, General Settings, Manage Configuration, Download File, with the secret seed. Keep it with the rest.

`HOST_KEY` is the only way into the new system over SSH. `check` and `host` refuse a key that is missing, does not match its `.pub`, or has a
passphrase and is not in your SSH agent (`ssh-add`).

This covers the node and TrueNAS only. k3s VMs are made afterwards: [from bare metal to k3s](../../proxmox/README.md#from-bare-metal-to-k3s).

## Rebuild

```sh
proxmox/rebuild/rebuild.sh check                          # settings, SSH key, boot server, BMC; changes nothing
proxmox/rebuild/rebuild.sh --dry-run host --erase SERIAL  # the answer file
ssh root@node 'qm shutdown <id>; poweroff'                # the node must be off
proxmox/rebuild/rebuild.sh all --erase SERIAL             # everything below
```

| Step | What it does |
|---|---|
| `host` | arms the node for one boot, starts it from the network, installs Proxmox on the disk with that serial number |
| `setup` | package sources, updates, kernel options, your saved files, `host/10-host-prep.sh`, restart |
| `truenas` | makes the VM with one empty disk, installs TrueNAS, sets address, SSH keys, time zone, SNMP |
| `storage` | shuts the VM down, attaches the controllers, starts it, imports `TRUENAS_POOL`, writes the shelf's units with the timer off |
| `shelf --power-on` | **not part of `all`**: switches the backup shelf on, imports its pool, makes the tasks, switches it off, enables the timer |

If a step fails, repeat it, then run the ones after it. `disarm` withdraws an offer that was not used; it also expires after 30 minutes.

For a first try, pull the trays of the data disks, run `host`, `setup` and `truenas`, push them back in with the
node off, and run `storage`.

## Afterwards

- `proxmox/truenas/setup.sh import` refuses a pool with a missing disk, a second pool of the same name, or another
  GUID than `TRUENAS_POOL_GUID`. Check the disks, then import by hand in TrueNAS if it is right.
- Shares, users or apps: upload the settings file in TrueNAS and let it restart. It must come from the same release.
- Backup shelf, when you are there: `rebuild.sh shelf --power-on` ([SHELF](SHELF.md)). It needs `SHELF_SOURCES`. An existing
  shelf pool is imported with its old backups. Do not run `setup.sh pool`: that is only for new disks and erases them.
