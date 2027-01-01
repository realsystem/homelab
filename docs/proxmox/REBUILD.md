# Rebuild a node from nothing

`proxmox/rebuild/rebuild.sh` wipes a Proxmox node and brings it back with its TrueNAS VM and the existing data
pool, without questions ([ADR 0033](../adr/0033-unattended-rebuild.md)). It runs on your computer. The node
installs over the network from a boot server that stays on ([RUNBOOKS](../RUNBOOKS.md#network-boot-install-another-machine)).

| What | After a rebuild |
|---|---|
| Node's boot disk | **erased**: Proxmox, all VMs on it **including k3s and its volumes**, TrueNAS's own settings |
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

`all` covers the node and TrueNAS. k3s is a step of its own: [the k3s step](#the-k3s-step).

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

| `k3s` | **not part of `all`**: makes the k3s VM, runs `./deploy` in it, tests it ([below](#the-k3s-step)) |

If a step fails, repeat it, then run the ones after it. `disarm` withdraws an offer that was not used; it also expires after 30 minutes.

For a first try, pull the trays of the data disks, run `host`, `setup` and `truenas`, push them back in with the
node off, and run `storage`.

## Afterwards

- `proxmox/truenas/setup.sh import` refuses a pool with a missing disk, a second pool of the same name, or another
  GUID than `TRUENAS_POOL_GUID`. Check the disks, then import by hand in TrueNAS if it is right.
- Shares, users or apps: upload the settings file in TrueNAS and let it restart. It must come from the same release.
- Backup shelf, when you are there: `rebuild.sh shelf --power-on` ([SHELF](SHELF.md)). It needs `SHELF_SOURCES`. An existing
  shelf pool is imported with its old backups. Do not run `setup.sh pool`: that is only for new disks and erases them.

## The k3s step

With an orchestrator ([ADR 0039](../adr/0039-deploy-from-an-orchestrator.md)) this step makes the VM and its first
deploy; later deploys come from the role `realsystem.homelab.cluster`.

One VM beside TrueNAS that is a complete k3s: control plane, storage classes `fast` and `bulk`, and room for normal
pods ([ADR 0034](../adr/0034-k3s-beside-truenas.md)). Your computer needs `ansible-core`, `python3-yaml` and `ssh`
(on Windows: WSL, with the settings and key copied into it, because SSH refuses keys on a Windows drive).
Put three files next to `rebuild.env`:

| File | Content |
|---|---|
| `inventory.yml` | from `proxmox/examples/inventory.example.yml`. Leave `hostpci` and `disk_passthrough` empty and use the disk with `purpose: bulk` |
| `instance.yml` | from `docs/instance.example.yml` and `proxmox/examples/instance.vm.example.yml` |
| `age.key` | `age-keygen -o age.key`, mode 0600. Keep a copy on another machine |

```sh
proxmox/rebuild/rebuild.sh --dry-run k3s    # all checks, then the commands; changes nothing
proxmox/rebuild/rebuild.sh k3s
```

It first checks the files, that `inventory.yml` agrees with `rebuild.env` (node, address, gateway, key), VM IDs, the
address, free and promised storage, memory (4 GiB stays for Proxmox), the start order, and that no other VM has the
disks. Only then it changes something. It never deletes or replaces a VM or a disk: `proxmox/vm/vm.sh destroy` does
that, with its own flags. The API stays closed to the network; use `proxmox/out/kubeconfig` through
`ssh -L 6443:127.0.0.1:6443 <admin_user>@<address>`.

| It stops at | What exists | Do |
|---|---|---|
| a check, "nothing was changed" | nothing new | fix what the message names, run it again |
| `template` | maybe an unfinished VM with the template's ID | "not a template": look at it, then `qm destroy <template_vmid>` on the node; run it again |
| `vms` | the VM, maybe without all its disks | run it again; it adds what is missing |
| `prep` | the VM | `ssh <admin_user>@<address> cloud-init status --long`; run it again |
| `deploy` | the VM and part of k3s | read the failed task; log on the VM: `/var/log/homelab/deploy.log`; run it again |
| "a check failed" | k3s | `proxmox/validate.sh` lists the checks; [VALIDATION](VALIDATION.md#troubleshooting) |

**What a rebuild of the node destroys.** The whole k3s VM: etcd, all volumes in `fast` and `bulk`, and with them the
replicas, etcd snapshots and host backup, which are on the same disk. Before you erase the node:

1. Keep `inventory.yml`, `instance.yml` and `age.key` on your computer. With them the step makes the same, empty cluster.
2. Apps that Flux deploys come back by themselves; anything applied by hand must be saved as YAML.
3. Volumes: turn on the off-site backup ([CONFIG](../CONFIG.md), `homelab_offsite_*`), run it, and see that it finished. Or copy the data
   out with `kubectl cp`. Restoring means a new volume and copying the data back in.
4. k3s's own state and tokens: `/bulk/backups` in the VM, to another machine. You need it only to restore the old
   etcd instead of starting fresh ([RUNBOOKS](../RUNBOOKS.md)).
