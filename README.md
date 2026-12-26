# homelab

Software side of a single-node, bare-metal Kubernetes home lab (k3s on Ubuntu
Server 26.04 LTS), including a reusable telemetry ingest module.

Status: deployed and running on the real server (k3s, ZFS pools, Flux layers, LAN
Gateway, telemetry sink with alerts). Verified in CI (lint, manifests, a Docker lab with
real k3s and Flux, the ingest conformance suite) and by real deploys. Grafana, off-site
backup, UPS, the watchdog, upgrades and the restore drill are not yet run on hardware. See
[AUTOMATION.md](docs/AUTOMATION.md) section 12 for exactly what is verified.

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

## Optional: k3s in a VM on Proxmox VE

Proxmox VE runs on the metal and the same `./deploy` runs inside a cloud-init VM. The layer
in `proxmox/` builds the VM template, clones and prepares VMs, and can join worker VMs.
One server VM has run on real hardware; workers, NFS and migration have not ([what is tested](docs/proxmox/VALIDATION.md#what-has-been-tested)).

Installing Proxmox erases its target disk. If the server already holds data, read
[MIGRATION](docs/proxmox/MIGRATION.md) first. Then:

1. [Install Proxmox](docs/proxmox/INSTALL.md) and [prepare the hosts](docs/proxmox/HOST.md).
2. [Create the VMs and deploy](proxmox/README.md).
3. [Operate](docs/proxmox/OPERATIONS.md) and [validate](docs/proxmox/VALIDATION.md).

## Optional: install other machines over the network

`homelab_pxe_enabled: true` makes this server offer the Ubuntu installer to machines that
boot from the network, next to your router's own DHCP. A machine left alone boots its own
disk. Setup and troubleshooting: [RUNBOOKS](docs/RUNBOOKS.md#network-boot-install-another-machine).

## Telemetry ingest

The real purpose of the server: remote sites push time series here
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

| Command | Does |
|---|---|
| `./deploy check` | read-only preflight |
| `./deploy` | full bootstrap, idempotent |
| `./deploy status` | health report (writes and removes a small test volume in each class) |
| `./deploy upgrade` | upgrade k3s to the pinned version; rolls back and alerts on failure |
| `./deploy drift` | read-only check that the host matches the repo (also nightly) |
| `./deploy restore-drill` | restore every backup into scratch space and check it (also quarterly) |
| `lab/lab.sh up \| verify \| down` | the platform in Docker on a laptop (Autonomy lab contract) |

## Docs

- [Design](docs/DESIGN.md), [Automation](docs/AUTOMATION.md), [Config reference](docs/CONFIG.md), [Runbooks](docs/RUNBOOKS.md)
- [Hardware to buy](docs/HARDWARE.md): UPS, NVMe with power-loss protection, off-site box, spare disk
- [Requirements](docs/REQUIREMENTS.md), [Telemetry ingest contract](docs/contracts/telemetry-ingest.md), [Conformance suite](tests/conformance/README.md)
- This host is the home hub of [Autonomy](https://github.com/realsystem/autonomy) (ADR 0020)
- [Telemetry ingest requirements](docs/requirements/telemetry-ingest.md)
- Proxmox: [audit](docs/proxmox/AUDIT.md), [install](docs/proxmox/INSTALL.md), [migration](docs/proxmox/MIGRATION.md), [backup shelf](docs/proxmox/SHELF.md)
- [Decision records](docs/adr/) (0022 sink, 0023 alerts, 0024 Grafana, 0025 Proxmox VMs, proposed, 0028 network boot, proposed)

Rules in short: generic core in Git, instance values on the host
(`/etc/homelab/instance.yml`); nothing exposed by accident; no SaaS required;
secrets only as SOPS-encrypted files; pinned versions.
