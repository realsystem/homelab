# Proxmox layer: k3s in cloud-init VMs

Proxmox VE runs on the metal. k3s runs in VMs built from an Ubuntu 26.04 cloud image.
Inside the server VM the repository's own `./deploy` runs as before. Nothing here
replaces an Ansible role or a Flux layer.

**Status:** `rebuild/`, `truenas/`, `host/00`, `10` and `20`, and one k3s server VM have run on real hardware; worker VMs and NFS have not. See
[what was and was not tested](../docs/proxmox/VALIDATION.md#what-has-been-tested).

## Read first

| Document | When |
|---|---|
| [AUDIT](../docs/proxmox/AUDIT.md) | What changes and what does not; hardware conflicts |
| [MIGRATION](../docs/proxmox/MIGRATION.md) | **Before touching the running server** |
| [INSTALL](../docs/proxmox/INSTALL.md) | Installing Proxmox, including the 4U's rEFInd boot |
| [HOST](../docs/proxmox/HOST.md) | Preparing the nodes |
| [REBUILD](../docs/proxmox/REBUILD.md) | Wiping a node and getting it back unattended, with TrueNAS and its data pool |
| [WORKER](../docs/proxmox/WORKER.md) | A physical machine as k3s worker, switched on demand |
| [OPERATIONS](../docs/proxmox/OPERATIONS.md) | Storage, backup, upgrade, power |
| [SHELF](../docs/proxmox/SHELF.md) | A backup shelf behind the TrueNAS VM, powered by a PDU |
| [VALIDATION](../docs/proxmox/VALIDATION.md) | Checks and troubleshooting |

## From bare metal to k3s

Each step is started by you. Network boot only delivers an installer; it knows nothing about VMs.

| Step | Command | Runs on | Result |
|---|---|---|---|
| 1. Boot server | `sudo ./deploy pxe-server` | a machine that stays on, not a node | installers offered over the network ([RUNBOOKS](../docs/RUNBOOKS.md#from-a-machine-that-is-not-the-homelab-server)) |
| 2. Node, unattended | `proxmox/rebuild/rebuild.sh all --erase SERIAL` | your computer | Proxmox, TrueNAS VM, existing pool imported ([REBUILD](../docs/proxmox/REBUILD.md)) |
| 2. Node, by hand | the installer from the menu or a stick, then `proxmox/host/*.sh` | the node | Proxmox, prepared ([INSTALL](../docs/proxmox/INSTALL.md), [HOST](../docs/proxmox/HOST.md)) |
| 3. k3s, beside TrueNAS | `proxmox/rebuild/rebuild.sh k3s` | your computer | checks, then `orchestrate.sh` and `validate.sh` ([the k3s step](../docs/proxmox/REBUILD.md#the-k3s-step)) |
| 3. k3s, by hand | `proxmox/orchestrate.sh` | your computer | VMs; it runs plain `./deploy` inside the server VM |
| 4. Backup server, optional | `proxmox/rebuild/pbs.sh install --erase SERIAL`, then `setup`, `datastore`, `connect` | your computer | Proxmox Backup Server on a physical machine, as storage of the node ([PBS](../docs/proxmox/PBS.md)) |
| 4. Worker, optional | `proxmox/rebuild/worker.sh all NAME --erase SERIAL` | your computer | Ubuntu on a physical machine, joined to the server ([WORKER](../docs/proxmox/WORKER.md)) |

- **Nothing starts step 3 by itself**: `rebuild.sh all` stops at TrueNAS. What has run on real hardware: [VALIDATION](../docs/proxmox/VALIDATION.md#what-has-been-tested).
- `rebuild.sh k3s` checks that `inventory.yml` agrees with `rebuild.env`. By hand you copy the node's name and address into
  `proxmox/inventory.yml` yourself. Both need root SSH to the node.
- A rebuild erases every VM on the node's boot disk, k3s included.
- Never run plain `./deploy` on the boot server or on a Proxmox node: it builds a k3s server.

## Requirements

- Operator machine: `ansible-core`, `python3-yaml`, `ssh`, for `worker.sh` also `python3-netaddr` and `ipmitool`, the collections already
  vendored in this repository.
- Root SSH to each Proxmox node. Scripts in `host/` run on the node itself.

## Use

```sh
cp proxmox/.env.example proxmox/.env && chmod 600 proxmox/.env
cp proxmox/examples/inventory.example.yml proxmox/inventory.yml
cp proxmox/examples/instance.vm.example.yml /secure/path/instance.yml  # merge your values

# in inventory.yml: SSD-backed vm_storage and the bulk disks are required (docs/proxmox/HOST.md)
python3 proxmox/lib/inventory.py validate
proxmox/orchestrate.sh --dry-run            # print the Proxmox commands, touch nothing
proxmox/orchestrate.sh template vms prep    # template, VMs, guest preparation
proxmox/orchestrate.sh deploy agents kubeconfig
proxmox/validate.sh
```

`repo_url` and `repo_ref` must point at a pushed branch that contains
`platform/nfs-storage`.

## Commands

| Command | Effect |
|---|---|
| `orchestrate.sh [--dry-run\|--check] [stage...]` | stages: `template vms prep deploy agents kubeconfig` |
| `template/build-template.sh [--force] <vm-host>` | build the template on that VM's node |
| `vm/vm.sh create\|status <host\|all>` | clone and configure; safe to re-run |
| `vm/vm.sh destroy <host> --yes [--unprotect]` | delete the VM **and its virtual disks** |
| `vm/vm.sh rebuild <host> --yes [--unprotect]` | destroy, then create |
| `validate.sh [--reboot-test <host> --yes]` | health checks |
| `tests/run.sh` | offline tests with a stub `qm` |
| `rebuild/rebuild.sh check\|host\|setup\|truenas\|storage\|all\|shelf\|k3s\|disarm` | from your computer: the whole node over the network; `host` **erases its boot disk** |
| `rebuild/pbs.sh check\|install\|setup\|datastore\|connect\|disarm` | from your computer: a physical backup server; `install` **erases the disk you name** |
| `rebuild/worker.sh check\|install\|join\|all\|off\|on\|disarm NAME` | from your computer: a physical worker; `install` **erases the disk you name** |
| `truenas/vm.sh create\|attach` | the TrueNAS VM and its controllers |
| `truenas/setup.sh import` | import the existing main pool; never creates one |
| `truenas/setup.sh disks\|pool --yes [--wipe]\|tasks` | the shelf's pool and tasks inside TrueNAS, through its API |
| `truenas/install.sh [--enable]` | the backup timer |
| `truenas/shelf.sh status\|on\|backup\|off\|run` | backup shelf: power, import, replicate, export |
| `tests/truenas.sh` | offline tests of the TrueNAS scripts with stubs |
| `tests/shelf.sh` | offline tests with a stub TrueNAS and PDU |

`--check` runs the guest playbooks in Ansible check mode. It cannot predict what
`./deploy` would change on a VM that has never been deployed.

## Layout

```
proxmox/
  .env.example  .gitignore  orchestrate.sh  validate.sh
  examples/   inventory.example.yml  instance.vm.example.yml
  lib/        common.sh  truenas.sh  inventory.py
  template/   build-template.sh  vendor-data.cfg
  vm/         vm.sh  preflight.sh
  rebuild/    rebuild.sh  worker.sh  pbs.sh  rebuild.env.example  pbs.env.example
  pbs/        server.sh (runs on the backup server)
  host/       00-base.sh  10-host-prep.sh  20-passthrough.sh  30-storage-node.sh
  truenas/    vm.sh  setup.sh  install.sh  shelf.sh  homelab-shelf.service  homelab-shelf.timer
  ansible/    guest-prep.yml  deploy.yml  join-agents.yml  kubeconfig.yml  templates/
  tests/      run.sh  rebuild.sh  k3s.sh  worker.sh  pbs.sh  truenas.sh  shelf.sh  mock/
platform/nfs-storage/enabled/   bulk-nfs StorageClass (csi-driver-nfs)
```

Secrets: `.env`, `inventory.yml`, `instance.yml` and `out/` are git-ignored. The age key
is copied to the VM's tmpfs for one run and then removed (the repository's `./deploy`
installs its own copy in `/etc/homelab`). SOPS/age stays as it is; no Vault.

No Terraform/OpenTofu wrapper is provided: cloning is `vm.sh` around `qm`, which needs
no API token or state file.
