# homelab

A Kubernetes home lab built from scripts: k3s on Ubuntu Server 26.04 LTS, with ZFS storage, GitOps (Flux), a LAN
gateway, backups and a telemetry ingest module. One server runs everything, on bare metal or in a VM on Proxmox VE. A
second machine can join as a worker and stay off until it is needed.

The Proxmox node and the worker are installed over the network without questions, from an empty disk to a tested system.

## Choose your setup

| You have | Do | Guide |
|---|---|---|
| One machine for k3s only | install Ubuntu, then `sudo ./deploy` on it | [Quickstart](#quickstart) |
| One machine for storage and k3s | Proxmox VE with a TrueNAS VM and a k3s VM | [Everything on Proxmox VE](#everything-on-proxmox-ve) |
| An old server for backups of the VMs | Proxmox Backup Server, installed over the network | [Backup server](#backup-server) |
| A spare machine for more power now and then | a bare-metal worker, switched on demand | [Worker on demand](#worker-on-demand) |
| A laptop with Docker | `lab/lab.sh up`: the platform with real k3s and Flux | [AUTOMATION](docs/AUTOMATION.md) |

## Status

| Part | Verified |
|---|---|
| `./deploy`: k3s, ZFS pools, Flux layers, LAN gateway | CI, and on real hardware on bare metal and in a VM |
| Telemetry sink with alerts | CI, and on real hardware |
| Proxmox node with TrueNAS, installed unattended | on real hardware |
| Bare-metal worker, installed unattended | on real hardware |
| Proxmox Backup Server, installed unattended | CI, with the real installer in a virtual machine, and in a VM on real Proxmox VE with a real boot server; **not yet on hardware** |
| Off-site backup, UPS, hardware watchdog, upgrade with rollback, restore drill | **not yet on hardware** |

Exactly what was tested, and how: [AUTOMATION section 12](docs/AUTOMATION.md) and
[VALIDATION](docs/proxmox/VALIDATION.md#what-has-been-tested).

## Quickstart

1. On your other machine: `age-keygen -pq=false -o age.key` (classic key; newer age versions default to post-quantum keys, which this setup does not accept). Keep it there; copy it to the server.
2. Install Ubuntu Server 26.04 LTS in UEFI mode on the NVMe only: 1 GB ESP, about
   100 GB root, **leave the rest unpartitioned**. With the LVM option, leave at least 100 GB
   unallocated in the volume group instead; the deploy then puts the fast pool on a logical volume. Do not touch the HDDs. Enable
   OpenSSH with your key.
3. On the server:

```
git clone https://github.com/realsystem/homelab && cd homelab
sudo install -d -m 0700 /etc/homelab
sudo install -m 0600 docs/instance.example.yml /etc/homelab/instance.yml
sudoedit /etc/homelab/instance.yml          # exposure mode, LAN range, gateway IP, watchdog
sudo HOMELAB_AGE_KEY_FILE=~/age.key TS_AUTHKEY=... TS_OAUTH_CLIENT_ID=... TS_OAUTH_CLIENT_SECRET=... ./deploy check
sudo HOMELAB_AGE_KEY_FILE=~/age.key TS_AUTHKEY=... TS_OAUTH_CLIENT_ID=... TS_OAUTH_CLIENT_SECRET=... ./deploy
```

The `TS_*` variables are needed only with `homelab_exposure: tailscale`. If the
HDDs hold old data, preflight stops and tells you; add `HOMELAB_ALLOW_WIPE=yes`
only if you intend to erase them. Keep a copy of `instance.yml` next to your age key.

The deploy summary lists what is still off: watchdog, alerts, UPS and off-site backup
stay as placeholders in `instance.yml` until you have the hardware (docs/HARDWARE.md).
Fewer than four HDDs: set `homelab_bulk_disk_count`. A small NVMe: lower
`homelab_fast_min_free_gib` and the telemetry and registry-cache sizes (see CONFIG).

## Everything on Proxmox VE

Proxmox VE runs on the metal, TrueNAS and k3s in VMs beside each other. The same `./deploy` runs inside the k3s VM. One
small machine that stays on is the boot server; the scripts run on your computer, where the settings and keys stay.

```sh
sudo ./deploy pxe-server                                   # once, on the boot server
proxmox/rebuild/rebuild.sh all --erase SERIAL              # Proxmox, TrueNAS VM, existing data pool imported
proxmox/rebuild/rebuild.sh k3s                             # the k3s VM, deployed and tested
```

`--erase` takes the serial number of the one disk that may be erased; any other disk stops the installation. Data disks
belong to TrueNAS only. Settings and every step: [REBUILD](docs/proxmox/REBUILD.md). By hand instead:
[install Proxmox](docs/proxmox/INSTALL.md), [prepare the host](docs/proxmox/HOST.md), [create the VMs](proxmox/README.md).
Moving an existing server with data: [MIGRATION](docs/proxmox/MIGRATION.md) first.

## Worker on demand

```sh
proxmox/rebuild/worker.sh all NAME --erase SERIAL          # install Ubuntu over the network, join the cluster, test it
proxmox/rebuild/worker.sh off NAME                         # move its pods away, remove it from the cluster, power off
proxmox/rebuild/worker.sh on NAME                          # power on, wait until it is back
```

The cluster stays healthy while the worker is off. It needs a BMC (IPMI) and network boot. Volumes exist only on the
server, so pods ask for the worker with a node selector: [WORKER](docs/proxmox/WORKER.md).

## Backup server

```sh
proxmox/rebuild/pbs.sh install --erase SERIAL              # Proxmox Backup Server over the network
proxmox/rebuild/pbs.sh setup                               # repositories, updates, time, keys
proxmox/rebuild/pbs.sh datastore --yes                     # on named, empty disks; prune and garbage collection
proxmox/rebuild/pbs.sh connect                             # a token, and the storage in Proxmox VE
```

Settings, notes for an HP DL380 G7, and how to install it again and keep the backups: [PBS](docs/proxmox/PBS.md).

## Install other machines over the network

`homelab_pxe_enabled: true` makes the k3s server offer installers to machines that boot from the network, next to your
router's own DHCP; `sudo ./deploy pxe-server` does it on a machine without k3s. The menu has Ubuntu Server, and Proxmox VE,
Proxmox Backup Server and TrueNAS if you name their ISOs. A machine left alone boots its own disk. Setup and troubleshooting:
[RUNBOOKS](docs/RUNBOOKS.md#network-boot-install-another-machine).

## Telemetry ingest

Remote sites push time series here
([contract](docs/contracts/telemetry-ingest.md)). Everything is opt-in in `instance.yml`:

```
homelab_telemetry_enabled: true
homelab_telemetry_sites: [site-a, site-b]    # one generated bearer token per site
homelab_telemetry_alerts_enabled: true       # "source stopped reporting" alerts to ntfy
homelab_telemetry_grafana_enabled: true      # https://grafana.<homelab_lan_domain>
```

Then `sudo ./deploy`. VictoriaMetrics sits behind vmauth (only the ingest and read paths
are routed), tokens live in `/etc/homelab/secrets/telemetry/`, never in Git. Offline
windows and per-source thresholds for the alerts are in [CONFIG](docs/CONFIG.md); how to
connect a site, rotate a token, read the alerts and log in to Grafana is in
[RUNBOOKS](docs/RUNBOOKS.md). Not built yet: client templates, MQTT.

## Commands

On the server:

| Command | Does |
|---|---|
| `./deploy check` | read-only preflight |
| `./deploy` | full bootstrap, idempotent |
| `./deploy status` | health report (writes and removes a small test volume in each class) |
| `./deploy upgrade` | upgrade k3s to the pinned version; rolls back and alerts on failure |
| `./deploy drift` | read-only check that the host matches the repo (also nightly) |
| `./deploy pxe-server` | only the network boot server, on a machine without k3s |
| `./deploy restore-drill` | restore every backup into scratch space and check it (also quarterly) |
| `lab/lab.sh up \| verify \| down` | the platform in Docker on a laptop (Autonomy lab contract) |

From another computer, with Ansible: the collection in [ansible/collection](ansible/collection/README.md) deploys a pinned
commit and checks the result.

## Docs

- [Design](docs/DESIGN.md), [Automation](docs/AUTOMATION.md), [Config reference](docs/CONFIG.md), [Runbooks](docs/RUNBOOKS.md)
- [Hardware to buy](docs/HARDWARE.md): UPS, NVMe with power-loss protection, off-site box, spare disk
- [Requirements](docs/REQUIREMENTS.md), [Telemetry ingest contract](docs/contracts/telemetry-ingest.md), [Conformance suite](tests/conformance/README.md)
- This host is the home hub of [Autonomy](https://github.com/realsystem/autonomy) (ADR 0020)
- [Telemetry ingest requirements](docs/requirements/telemetry-ingest.md)
- Proxmox: [rebuild](docs/proxmox/REBUILD.md), [worker](docs/proxmox/WORKER.md), [operate](docs/proxmox/OPERATIONS.md), [validate](docs/proxmox/VALIDATION.md), [install](docs/proxmox/INSTALL.md), [migration](docs/proxmox/MIGRATION.md), [backup shelf](docs/proxmox/SHELF.md), [audit](docs/proxmox/AUDIT.md)
- [Decision records](docs/adr/README.md)

Rules in short: generic core in Git, instance values on the host
(`/etc/homelab/instance.yml`); nothing exposed by accident; no SaaS required;
secrets only as SOPS-encrypted files; pinned versions.

## License

Apache License 2.0, see [LICENSE](LICENSE).
