# Decision records

Changed only by superseding (ADR 0021). Each has a "Revisit when" trigger; CI checks both.

| ADR | Decision | Status |
|---|---|---|
| [0001](0001-k3s-single-node.md) | k3s single node, embedded etcd; extra machines join as agents | accepted |
| [0002](0002-storage-tiers.md) | NVMe fast pool and HDD bulk pool, ZFS, replication | accepted |
| [0003](0003-exposure-model.md) | Pluggable private exposure, opt-in LAN gateway | accepted |
| [0004](0004-gitops-and-secrets.md) | Flux for GitOps, SOPS with age | accepted |
| [0005](0005-plain-helm-charts.md) | Plain Helm charts for telemetry | superseded by 0022 (packaging) |
| [0006](0006-victoriametrics-tsdb.md) | VictoriaMetrics single-node | accepted |
| [0007](0007-ansible-as-host-tool.md) | Ansible for the host, one POSIX shim | accepted |
| [0008](0008-bootstrap-inputs-and-secrets.md) | First-run inputs; bring-your-own age key | accepted |
| [0009](0009-test-toolchain.md) | Ready-made test tooling | accepted |
| [0010](0010-secrets-sops-now-openbao-later.md) | SOPS now, OpenBao later, not Vault | accepted |
| [0011](0011-instance-values-outside-git.md) | Instance values on the host, outside Git | accepted |
| [0012](0012-recovery-and-watchdog.md) | Recovery on one box and an external watchdog | accepted |
| [0013](0013-alerting-and-freshness.md) | Failure alerts and backup freshness | accepted |
| [0014](0014-lan-tls-dns-sso.md) | LAN names, HTTPS from an internal CA, SSO | accepted |
| [0015](0015-host-resilience.md) | Resource safety, power, hung-kernel recovery | accepted |
| [0016](0016-rebuild-without-upstreams.md) | Vendored collections, git mirrors, registry cache | accepted |
| [0017](0017-signed-deploys-and-drift.md) | Signed deploy tags and drift reporting | accepted |
| [0018](0018-upgrades-repairs-and-drills.md) | Upgrade rollback, repair limits, manifests, restore drills | accepted |
| [0019](0019-fleet-heartbeat-and-lab-contract.md) | edge_server heartbeat protocol, Autonomy lab contract | accepted |
| [0020](0020-home-hub-for-autonomy.md) | This host is Autonomy's home hub; k3s is its runtime | accepted |
| [0021](0021-documentation-discipline.md) | Supersede, revisit, evidence tags, requirement ids | accepted |
| [0022](0022-telemetry-sink-module.md) | Telemetry sink as plain manifests, per-site tokens | accepted |
| [0023](0023-stale-source-alerts.md) | Stale-source alerts: vmalert and Alertmanager to ntfy | accepted |
| [0024](0024-grafana-dashboards.md) | Grafana with a provisioned datasource and dashboard | accepted |
| [0025](0025-proxmox-vm-host.md) | k3s runs in VMs on Proxmox VE | proposed |
| [0026](0026-recovery-that-works.md) | Recovery paths that hold: off-site scope, drill, set-aside, keep data when off | accepted |
| [0027](0027-site-tokens-are-bound.md) | Site tokens bound to their site; longer stale-source watch | accepted |
| [0028](0028-network-boot.md) | Opt-in network boot: proxy DHCP, iPXE, local disk as default | proposed |
| [0029](0029-proxmox-over-network-boot.md) | Proxmox VE in the network boot menu; `./deploy pxe-server` for another machine | proposed |
| [0030](0030-truenas-in-network-boot.md) | TrueNAS in the network boot menu | proposed |
| [0031](0031-backup-shelf.md) | Backup shelf behind the TrueNAS VM, powered only during backups | proposed |
| [0032](0032-truenas-by-script.md) | The TrueNAS VM and the shelf's settings are made by scripts | proposed |
| [0033](0033-unattended-rebuild.md) | Unattended rebuild of a Proxmox node with TrueNAS, armed for one boot | proposed |
| [0034](0034-k3s-beside-truenas.md) | k3s beside TrueNAS on one node, bulk pool on a virtual disk | proposed |
| [0035](0035-bare-metal-worker.md) | A physical machine as k3s worker, installed over the network and switched on demand | proposed |
| [0036](0036-on-demand.md) | VMs and workers run on demand; a worker without a cluster shuts down | proposed |
| [0037](0037-backup-server.md) | Proxmox Backup Server on its own machine, installed over the network | proposed |
| [0038](0038-blindvault-outside-the-core.md) | blindvault delivers secrets to hosts outside the k3s core | proposed |
| [0039](0039-deploy-from-an-orchestrator.md) | Deploy from an orchestrator: Ansible collection, host and Flux at one pinned commit | proposed |
| [0040](0040-pull-backups.md) | Settings are pulled from every machine and device into one encrypted store | proposed |
| [0041](0041-standby-boot-server.md) | A standby network boot server that is silent while the main one answers | proposed |
