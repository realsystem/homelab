# Homelab platform: design

Status: draft v2 (after design review). Evidence tags (ADR 0021): [V] verified by a check,
[R] external source, [D] decision of this design, [A] assumption, [Q] open question.
Requirements with ids: [REQUIREMENTS.md](REQUIREMENTS.md). Software side only. Hardware facts below were supplied by the
owner; items tagged **[A]** have not been checked on the machine.

## 1. Goals

A single-node, bare-metal Kubernetes platform for a home lab that:

1. Hosts a reusable telemetry ingest stack (see
   [requirements/telemetry-ingest.md](requirements/telemetry-ingest.md)) as one
   module among several.
2. Leaves room for unrelated home workloads (other namespaces, own quotas).
3. Is reproducible from this repo: host setup, cluster, platform services and
   apps are all code. Rebuilding the box from a blank disk is a runbook, not
   archaeology.
4. Can grow: a second machine (joining as an agent) and a NAS-backed bulk tier
   must not need a rewrite (data moves by backup and restore; see RUNBOOKS.md).

Non-goals: HA on one node, public internet exposure, any required SaaS.

## 2. Hardware (Phase 1)

| Item | Value |
|---|---|
| Machine | Supermicro X10-generation board, Docker/k8s host |
| RAM | 64 GB |
| Drive bays | 4 x 3.5" |
| PCIe | several free slots |
| Disks on hand | a pool of 2 TB 3.5" HDDs (age and SMART state unknown) |
| Fast storage plan | NVMe SSD on a PCIe adapter (boot + fast tier) |
| OS | Ubuntu Server 26.04 LTS (assumed from "ubuntu 26 server") |

### Decision record: what the "fast" tier is

The earlier suggestion of "an SSD" does **not** replace any 3.5" HDD. The four
bays stay as 4 x 2 TB HDD (the bulk tier). The fast tier is an **NVMe SSD in a
PCIe slot**, which also holds the OS. No drive bay is spent on it. Existing
disks are reused as-is; they can be swapped for larger ones later with
`zpool replace` (section 4).

### Hardware assumptions to check before installing [A]

- **NVMe boot on this X10 board.** Older X10 BIOS versions may not boot from
  NVMe. Update to the latest BIOS first. Fallback if it still cannot boot:
  keep `/boot` and the ESP on a tiny SATA SSD or USB stick, with everything
  else on the NVMe.
- **Single NVMe has no redundancy.** A second NVMe in a mirror needs either a
  second adapter or a dual-slot adapter, and the latter needs PCIe
  bifurcation in BIOS. Until then the fast tier is non-redundant, so section 5
  (backups to the bulk pool) is mandatory, not optional.
- **Disk health.** Run `smartctl -t long` and a destructive burn-in
  (`badblocks`) on each 2 TB disk before it joins the pool. Keep the spares.
- **BMC/IPMI** must stay off the tailnet and the internet (management VLAN or
  unplugged).
- NVMe choice: prefer a drive with power-loss protection or decent endurance.
  Telemetry writes are small, but the TSDB writes continuously.

## 3. Layers

```
Layer 3  Workloads   telemetry | home-services | other tenants  (one namespace each)
Layer 2  Platform    Flux (GitOps), SOPS/age, OpenEBS ZFS, MetalLB, Envoy Gateway,
                     exposure (tailscale | wireguard | none), replication, watchdog
Layer 1  Cluster     k3s single node, embedded etcd, flannel + built-in NetworkPolicy
Layer 0  Host        Ubuntu 26.04 LTS, ZFS, chrony, nftables, unattended security updates
Disks    NVMe: ESP + root (ext4) + "fast" ZFS pool  |  4 x 2 TB HDD: "bulk" ZFS pool
```

Each layer is installed by a different mechanism and can be rebuilt on its own:

| Layer | Mechanism | Directory |
|---|---|---|
| 0 Host | Ansible (idempotent, re-runnable) | `ansible/` |
| 1 Cluster | k3s-io Ansible collection, config as template | `ansible/` |
| 2 Platform | Flux Kustomizations | `platform/` |
| 3 Workloads | Flux Kustomizations, opt-in modules | `modules/`, `clusters/` |

## 4. Storage

### Pools

- **`fast`** (NVMe): one ZFS pool on a partition of the NVMe, `ashift=12`,
  `compression=zstd`. Holds VictoriaMetrics data, Grafana state, Mosquitto
  persistence, other latency-sensitive PVCs. Root filesystem stays ext4 (about
  100 GB) so the host boots without ZFS import issues.
- **`bulk`** (4 x 2 TB HDD): one ZFS pool of **two mirrored pairs**
  (about 4 TB usable). Holds snapshots, backups, Parquet/CSV archives,
  media and anything big or cold.

Why two mirrors rather than raidz1: the disks are old and unknown, so raidz1
rebuild risk is high; mirrors give better IOPS, resilver only touches one pair,
and the pool can be upgraded two disks at a time. Usable capacity is the same
as raidz2 (about 4 TB) with better performance. Reconsider raidz2 only if
capacity per disk becomes the constraint.

Rules:
- Always address disks by `/dev/disk/by-id`, never `/dev/sdX`.
- `autoexpand=on`; growing = replace both disks of a pair with bigger ones.
- Scrub monthly, SMART monitoring and alerts for both pools.
- ARC limited to **8 GiB** by default (`zfs_arc_max`), configurable, so the
  other 56 GB stay available for workloads.

### Kubernetes storage classes

| Class | Backed by | Use |
|---|---|---|
| `fast` | OpenEBS ZFS LocalPV on `fast` | databases, TSDB, anything with IOPS needs |
| `bulk` | OpenEBS ZFS LocalPV on `bulk` | archives, backups, media |
| `bulk-nfs` (Phase 2) | NFS CSI to the NAS | new class; data moves by backup and restore |

`fast` is the default class. Volumes are bound to this node's pools; a class
cannot be re-pointed in place, so Phase 2 creates a new class and restores each
app's data onto new volumes (ADR 0002, RUNBOOKS.md). Per-namespace quotas cap
how much of each class an app can claim.

## 5. Backup and recovery

- Application level: `vmbackup` CronJob writes TSDB snapshots to a `bulk` PVC.
- Filesystem level: sanoid snapshots of both pools; `syncoid` replicates
  `fast/k8s` to `bulk/replica` hourly. This covers the single-NVMe risk.
- Cluster level: etcd snapshots from k3s to `bulk` every 6 h; the desired state
  is in Git.
- Host level: `/etc/homelab` (age key, instance values, WireGuard key), k3s
  config and token copied daily to `bulk/backups/host`.
- Keys: the age key is generated on another machine and brought in, so a copy
  exists off the box from the start (ADR 0008).
- Watchdog: heartbeat to another device; ZFS events to ntfy (ADR 0012).
- Optional module, off by default: restic to any S3/SFTP/rclone target.

Restore must be tested, not assumed. The first CI milestone for the telemetry
module is backup, wipe, restore.

## 6. Network exposure (ADR 0003)

Principle: nothing is reachable from the network by accident. The k3s API (6443) and
kubelet (10250) ports bind on all addresses by design (pods reach the API through the
node address), so the host firewall is the control: inbound is dropped except from
loopback, pod interfaces, the tailnet interface and SSH from private ranges.

- Host: nftables default-deny inbound; SSH only from private ranges and the
  tailnet; the WireGuard UDP port in wireguard mode.
- k3s: `servicelb` and the bundled Traefik disabled. `kube-proxy`
  `nodeport-addresses` restricted so NodePorts do not bind on every
  interface. `node-ip` set explicitly.
- Private services (ingest, Grafana): `homelab_exposure` = `tailscale`
  (operator, uses Tailscale's coordination service), `wireguard` (plain WireGuard,
  MetalLB pool reachable only through the tunnel) or `none` (default). Modules label
  Services `homelab.io/expose=private` and never name a mode.
- Ingest auth: **vmauth** with per-token bearer auth and rate limits. TLS comes
  from Tailscale certs, or from cert-manager with an internal CA for plain
  WireGuard.
- LAN services: opt-in MetalLB layer-2 pool plus one shared Envoy Gateway on a
  fixed LAN address; apps attach HTTPRoutes. Plain HTTP until an internal CA is added.
- NetworkPolicy: default-deny per namespace, explicit allows.

## 7. Platform choices (summary; details in `adr/`)

| Concern | Choice | ADR |
|---|---|---|
| Distribution | k3s, embedded etcd (for built-in snapshots); extra machines join as agents | 0001 |
| Storage tiers | NVMe `fast` (default class) + HDD `bulk`, ZFS, OpenEBS ZFS LocalPV, replication | 0002 |
| Exposure | pluggable private path (tailscale / wireguard / none), opt-in LAN gateway | 0003 |
| GitOps and secrets | Flux + SOPS/age | 0004 |
| Telemetry charts | plain Helm charts, no VM operator | 0005 |
| TSDB | VictoriaMetrics single-node (accepts old and out-of-order samples) | 0006 |
| Host automation | Ansible plus one POSIX shim, no custom tools | 0007 |
| First-run inputs and secrets | bring-your-own age key; env vars for Tailscale credentials | 0008 |
| Test tooling | lint, flux-local, vmalert-tool, Chainsaw, Hurl, gitleaks | 0009 |
| Secrets server | SOPS now; OpenBao optional later; not HashiCorp Vault | 0010 |
| Instance values | `/etc/homelab/instance.yml` on the host, outside Git | 0011 |
| Recovery and watchdog | replication, host backup, external heartbeat | 0012 |
| Alerts and freshness | OnFailure to ntfy, stamps, heartbeat withheld when stale | 0013 |
| LAN names, HTTPS, SSO | wildcard DNS, internal CA, OIDC at the Gateway | 0014 |
| Host resilience | memory reservations, priorities, watchdog, UPS, off-site | 0015 |
| Rebuild without upstreams | vendored collections, git mirrors, registry cache | 0016 |
| Change control | signed deploy tags, drift reporting | 0017 |
| Upgrades and recovery | rollback, repair limits, manifests, restore drills | 0018 |
| Fleet integration | edge_server heartbeat protocol, Autonomy lab contract | 0019 |
| Role in Autonomy | this host is the home hub; k3s is its runtime | 0020 |
| Documentation | supersede, revisit, evidence tags, requirement ids | 0021 |
| Network boot | opt-in proxy DHCP and iPXE on the host | 0026 |

## 8. Repository layout

```
homelab/
  README.md
  docs/
    DESIGN.md                       this file
    requirements/telemetry-ingest.md   original target spec
    adr/                            decision records
    RUNBOOKS.md                     restore, rollback, Phase 2 migration, triage
    instance.example.yml            template for /etc/homelab/instance.yml
  deploy                            ~15-line POSIX shim: installs Ansible, runs a playbook
  ansible.cfg                       at the repo root so tools and CI find it
  ansible/                          playbooks, roles, inventory, pinned collections
                                    (preflight, base, storage, network, cluster, gitops,
                                    protect, pxe, verify)
  platform/                         Flux layers: openebs-zfs, storage-classes, metallb,
                                    gateway/<on|off>, lan/<on|off>, exposure/<mode>,
                                    components/ (expose-private, tenant-quota)
  modules/                          generic, opt-in, parameterised
    telemetry/                      tsdb, grafana, alerting, mqtt, ingress, backup components
  clusters/
    home/                           this lab's enabled layers and modules (no addresses)
  examples/
    remote-sites-farm/              overlay for the driving use case
    generic-iot/
  clients/                          vmagent template + systemd/compose unit, label contract
  tests/                            kind/k3d acceptance tests, grep guard, prod guard
  .github/                          CI (pinned actions), Dependabot, gitleaks
```

Why one repo: the host, cluster and modules are one lifecycle for a single
operator, and a standalone repo keeps `modules/` reusable. The rule from the
requirements still applies: `modules/` and `platform/` are generic. Anything
site-, farm- or hardware-specific lives in `examples/`, and instance values
(addresses, peers, URLs) live on the host in `/etc/homelab/instance.yml` (ADR 0011).

## 9. Resource budget (64 GB, indicative)

| Component | RAM |
|---|---|
| Host + k3s + CNI | about 3 GB |
| ZFS ARC (capped) | 8 GB |
| Flux, OpenEBS, MetalLB, Envoy Gateway, Tailscale operator | about 2 GB |
| Telemetry (VictoriaMetrics, vmauth, vmalert, Grafana, Alertmanager, Mosquitto) | 8 to 10 GB |
| **Free for other workloads** | about 40 GB |

PriorityClasses make ingest win under pressure; each tenant namespace includes
the `tenant-quota` component (ResourceQuota plus LimitRange defaults).

## 10. Phased delivery

1. Host: Ansible roles and the `deploy` shim for Ubuntu 26.04, ZFS pools, k3s,
   nftables, per [AUTOMATION.md](AUTOMATION.md). Runbook for the hardware
   checks in section 2.
2. Platform: Flux, SOPS/age, storage classes, MetalLB, Envoy Gateway, exposure
   modes, replication, watchdog.
3. Telemetry core: VictoriaMetrics, vmauth, backfill / outage-replay / auth
   tests running on k3d in CI.
4. Grafana provisioning and alerting, including the stale-source rule with
   `STALE_AFTER` and `EXPECTED_OFFLINE`.
5. Backup, restore and `migrate-host`.
6. MQTT, raw archive export, second example overlay, sizing notes.

## 11. Open items

- Exact X10 board model and BIOS version (NVMe boot).
- NVMe model and size; whether a second NVMe for a mirror is planned.
- Which other home workloads go on this box (sets the quotas).
- Confirm the target is Ubuntu 26.04 LTS.
- Repo visibility: public. No hostnames, IPs, tokens or site names in Git;
  instance values on the host (ADR 0011), secrets SOPS-encrypted.
- HTTPS on the LAN Gateway: cert-manager with an internal CA (follow-up).
- Off-site backup (restic to a target you own): optional module, later.
- Docker-dependent tests are "verified in CI only" until a daemon is available
  to the build environment.
