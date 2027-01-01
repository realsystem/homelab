# Configuration reference

Defaults live in `ansible/inventory/group_vars/all/homelab.yml` (Git, generic).
Instance values go in **`/etc/homelab/instance.yml`** on the server (root-only,
outside Git; template `docs/instance.example.yml`). `./deploy` loads it
automatically. For one run you can also pass `-e name=value` (values given with
`-e` arrive as text; the roles cast them). Role tunables are in each role's
`defaults/main.yml`.

## Platform

| Variable | Default | Meaning |
|---|---|---|
| `homelab_expected_os_version` | `26.04` | Preflight refuses any other Ubuntu release |
| `homelab_node_name` | host name | Kubernetes node name and tailnet host name |
| `homelab_node_ip` | default IPv4 | Address k3s advertises |
| `homelab_admin_user` | `$SUDO_USER` | Gets a kubeconfig; its SSH key presence gates SSH hardening |
| `homelab_state_dir` | `/etc/homelab` | Root-only: age key, instance values, stored credentials |

## Storage

| Variable | Default | Meaning |
|---|---|---|
| `homelab_pool_fast` / `homelab_pool_bulk` | `fast` / `bulk` | ZFS pool names |
| `homelab_fast_partlabel` | `homelab-fast` | GPT label of the NVMe partition backing `fast` |
| `homelab_fast_min_free_gib` | `100` | Free space required: unpartitioned after the last partition on the boot disk, or unallocated in the LVM volume group holding `/` |
| `homelab_fast_backing` | `auto` | `auto`, `partition` or `lvm`. `auto` uses a partition if there is room, else a logical volume in the volume group of `/` |
| `homelab_fast_lv_name` | `homelab-fast` | Logical volume name when the fast pool lives on LVM |
| `homelab_fast_lv_size` | `100%FREE` | Size of that logical volume (`lvol` syntax, for example `200g`) |
| `homelab_bulk_disks` | `auto` | `auto` = rotational, non-removable, non-USB disks other than the boot disk, at least `homelab_bulk_min_size_gib`; or an explicit list of `/dev/disk/by-id` paths |
| `homelab_bulk_disk_count` | `4` | Disks the run must find; any other count stops the run |
| `homelab_bulk_min_size_gib` | `1000` | Auto-selection ignores smaller disks |
| `homelab_bulk_layout` | `mirror` | `mirror` (pairs), `raidz1`, `raidz2` |
| `homelab_arc_max_gib` | `8` | ZFS cache cap |
| `homelab_allow_wipe` | from `HOMELAB_ALLOW_WIPE=yes` | Consent to erase disks with existing data |
| `homelab_replication_interval` | `hourly` | How often `fast/k8s` is replicated to `bulk/replica` (systemd calendar) |

StorageClasses: `fast` (default) and `bulk`. Apps that want bulk storage must
name `bulk`.

## Exposure of private services (ADR 0003)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_exposure` | `none` | `tailscale`, `wireguard` or `none` |
| `homelab_tailscale_tags` | `[]` | Tags for the host on the tailnet (tailscale mode) |
| `homelab_wg_interface` | `wg0` | WireGuard interface (wireguard mode) |
| `homelab_wg_address` | `10.99.0.1/24` | Host address and network for WireGuard |
| `homelab_wg_port` | `51820` | UDP port; forward it on your router so sites can dial in |
| `homelab_wg_peers` | `[]` | List of `{name, public_key, allowed_ips, keepalive}` |
| `homelab_private_pool` | `10.99.0.224/28` | Service addresses on the WireGuard network; reachable only through the tunnel |

Modules mark a Service with label `homelab.io/expose=private`; the instance's
overlay includes `platform/components/expose-private/<mode>`.

## LAN services (ADR 0003)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_lan_enabled` | `false` | MetalLB layer-2 pool plus one shared Envoy Gateway |
| `homelab_lan_pool` | empty | Free LAN range outside your router's DHCP range, e.g. `a.b.c.240-a.b.c.249`. A range that is not part of your LAN also works if your router (or each device) has a static route to it through the server's address |
| `homelab_lan_gateway_ip` | empty | Address of the shared Gateway, from that pool |
| `homelab_lan_domain` | empty | Set it (e.g. `lab.home.arpa`) to serve HTTPS for `*.<domain>` from an internal CA; needs a wildcard DNS record (RUNBOOKS.md) |

Apps attach an HTTPRoute to Gateway `lan` in namespace `envoy-gateway-system`
(with a domain: `sectionName: https`; plain HTTP redirects to HTTPS).
The pool does not auto-assign: a Service gets a LAN address only by asking for
pool `lan` (annotation `metallb.io/address-pool: lan`).

## Host network

| Variable | Default | Meaning |
|---|---|---|
| `homelab_ssh_port` | `22` | |
| `homelab_ssh_allow_v4` / `_v6` | RFC1918 + tailnet range / ULA + link-local | Sources allowed to reach SSH |
| `homelab_cluster_allow_v4` | `[]` | Worker addresses allowed to reach API, kubelet, flannel VXLAN and MetalLB gossip |
| `homelab_firewall_allow` | `[]` | More ports of the host to open, each for one source: `[{address: 192.0.2.30, port: 9100, proto: tcp, service: metrics}]`. `proto` (`tcp`, `udp`) and `service` are optional |

## Watchdog and alerts (ADR 0012, 0013)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_heartbeat_url` | empty (off) | Push monitor URL on edge_server's off-site Uptime Kuma (ADR 0019): gets `status=up|down` with the reason. Other URLs are pinged only while healthy |
| `homelab_heartbeat_interval` | `5min` | |
| `homelab_ntfy_url` / `homelab_ntfy_topic` | empty (off) | ntfy server for failed units (backups, k3s, sanoid), SMART, UPS, ZFS events and Flux errors, and a self-check every 15 min (API, pools, telemetry sink, backup age) |
| `homelab_pool_full_percent` | `85` | Heartbeat and self-check warn when a pool is fuller |
| `homelab_freshness_replication_min` | `180` | Heartbeat withheld if the last replication is older (minutes) |
| `homelab_freshness_host_backup_min` | `1560` | Same, host-config backup |
| `homelab_freshness_etcd_min` | `480` | Same, newest etcd snapshot |
| `homelab_freshness_offsite_min` | `1560` | Same, off-site backup (when enabled) |

## Host resilience (ADR 0015)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_hw_watchdog_sec` | `30s` | Hung kernel is rebooted by the board watchdog (if `/dev/watchdog0` exists) |
| `homelab_power_restore_always_on` | `true` | BMC powers the box on after a power cut |
| `homelab_smart_schedule` | short daily 02:00, long Sat 03:00 | smartd self-test schedule |
| `homelab_smart_temp_warn` / `_crit` | `45` / `55` | Disk temperature alerts (C) |
| `homelab_ups_enabled` | `false` | NUT: clean shutdown on low battery, events to ntfy (PLACEHOLDER until you have a UPS) |
| `homelab_ups_driver` / `homelab_ups_port` | `usbhid-ups` / `auto` | Most USB UPSes |
| `homelab_ups_extra` | `[]` | Extra `ups.conf` lines |
| `homelab_system_reserved_gib` | `2` | Memory kept for the OS; the ARC cap is added on top |
| `homelab_kube_reserved_gib` | `1` | Memory kept for k3s |
| `homelab_eviction_memory` | `1Gi` | Pods are evicted below this much free memory |
| `homelab_shutdown_grace` | `60s` | Time pods get to stop when the host shuts down |

## Off-site backup (ADR 0015, PLACEHOLDER until you have a target)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_offsite_enabled` | `false` | Daily restic backup plus a weekly read-back check |
| `homelab_offsite_repository` | empty | e.g. `rest:http://<host>:8000/homelab` (use `rest-server --append-only`) or `sftp:user@host:/path` |
| `homelab_offsite_password` | empty | At least 16 characters, no single quotes. Keep a copy with your age key |
| `homelab_offsite_env` | `{}` | Extra environment, e.g. S3 credentials |
| `homelab_offsite_paths` | `/bulk/backups`, `/bulk/archive`, `/bulk/mirror` | Directories sent |
| `homelab_offsite_volumes` | `true` | Also send every app volume (telemetry included), from its newest snapshot. Set to `false` if the target or uplink is too small; then app data has no off-site copy |
| `homelab_offsite_skip_namespaces` | `registry-cache`, `homelab-verify` | Namespaces whose volumes are not sent |
| `homelab_offsite_prune` | `true` | Remove old snapshots weekly. Set to `false` for an append-only target, which refuses deletes, and prune there (RUNBOOKS.md) |
| `homelab_offsite_calendar` | `*-*-* 01:30` | When |
| `homelab_offsite_keep` | 7 daily, 5 weekly, 12 monthly | restic retention |

## Rebuild without upstreams (ADR 0016)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_git_mirrors` | `[]` | Extra repos to mirror to `/bulk/mirror` (this repo is always mirrored), e.g. `[{name: autonomy, url: ...}]` |
| `homelab_git_mirror_calendar` | `hourly` | Mirror refresh |
| `homelab_registry_cache_enabled` | `false` | In-cluster Docker Hub pull-through cache; containerd uses it once Ready and falls back to Docker Hub |
| `homelab_registry_cache_ip` | `10.43.200.50` | Fixed service address (inside k3s's default service range) |
| `homelab_registry_cache_size` | `50Gi` | Cache volume on the `bulk` class |

## Network boot (ADR 0028, 0029)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_pxe_enabled` | `false` | Offer a PXE menu with interactive installers to x86-64 machines on the LAN |
| `homelab_pxe_interface` | interface of the default route | Must be on the same network segment as the clients. Clients are sent to this interface's own address, so it can be a second card |
| `homelab_pxe_http_port` | `8069` | Serves the menu, kernel, initrd and ISO; open to that interface only |
| `homelab_pxe_iso_url` | Ubuntu Server 26.04.1 | Installer ISO, `https://...iso`. Downloaded once, about 3 GB on the root disk |
| `homelab_pxe_iso_sha256` | empty | Empty = verify against the `SHA256SUMS` file next to the ISO at download only. Set = the ISO on disk is also checked on every deploy and in the nightly drift check, and downloaded again if it differs |
| `homelab_pxe_ubuntu_enabled` | `true` | Offer the Ubuntu installer. `false` saves its download |
| `homelab_pxe_proxmox_iso_url` | empty | Set = offer the Proxmox VE installer, for example `https://enterprise.proxmox.com/iso/proxmox-ve_9.3-1.iso` (about 2 GB) |
| `homelab_pxe_proxmox_iso_sha256` | empty | Required with the URL; checked on every deploy |
| `homelab_pxe_pbs_iso_url` | empty | Set = offer the Proxmox Backup Server installer, for example `https://enterprise.proxmox.com/iso/proxmox-backup-server_4.2-1.iso` (about 1.5 GB) |
| `homelab_pxe_pbs_iso_sha256` | empty | Required with the URL; checked on every deploy |
| `homelab_pxe_truenas_iso_url` | empty | Set = offer the TrueNAS installer, for example `https://download.sys.truenas.net/TrueNAS-SCALE-Goldeye/25.10.10/TrueNAS-SCALE-25.10.10.iso` (about 2 GB) |
| `homelab_pxe_truenas_iso_sha256` | empty | Required with the URL, from the `.iso.sha256` file next to the ISO; checked on every deploy |
| `homelab_pxe_serial_console` | `ttyS0,115200` | Port and speed for the serial installer entries. A BMC's serial-over-LAN is often `ttyS1` |
| `homelab_pxe_auto_operator` | empty | Set = unattended installs are possible, and this user of the boot server may arm a machine for one ([ADR 0033](adr/0033-unattended-rebuild.md)). Whoever controls that user can have a machine on this network segment erased at its next network boot |

## Telemetry sink (ADR 0022)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_telemetry_enabled` | `false` | Run VictoriaMetrics behind vmauth in namespace `telemetry` |
| `homelab_telemetry_sites` | `[]` | Site names (lowercase letters, digits, dashes). One bearer token per site is made on the first deploy in `/etc/homelab/secrets/telemetry/<site>.token`. Required when enabled |
| `homelab_telemetry_unrestricted_sites` | `[]` | Sites whose token is not bound to its own site label (ADR 0027). Only for a client that forwards for several sites |
| `homelab_telemetry_storage_class` | `fast` | Storage class of the TSDB volume |
| `homelab_telemetry_size` | `100Gi` | TSDB volume size |
| `homelab_telemetry_retention` | `1y` | VictoriaMetrics `-retentionPeriod` (a bare number means months) |
| `homelab_telemetry_alerts_enabled` | `false` | Run vmalert and Alertmanager and alert when a source stops reporting (ADR 0023); sends to ntfy when `homelab_ntfy_url` and `_topic` are set |
| `homelab_telemetry_stale_after` | `6h` | Silence longer than this counts as stopped (`30m`, `6h`, `1d`) |
| `homelab_telemetry_watch_for` | `30d` | A silent source keeps alerting about this long (whole days), then is dropped with a resolved notice |
| `homelab_telemetry_stale_for` | `10m` | The condition must hold this long before the alert fires |
| `homelab_telemetry_offline` | `[]` | Windows when silence is expected: `[{from: "22:00", to: "06:00", tz: "Europe/Berlin"}]`; `tz` defaults to UTC; windows may wrap midnight |
| `homelab_telemetry_grafana_enabled` | `false` | Run Grafana with the "Source health" dashboard (ADR 0024). At `https://grafana.<homelab_lan_domain>` when the LAN has a domain, otherwise cluster-only. User `admin`, password in `/etc/homelab/secrets/telemetry/_grafana.password` |
| `homelab_telemetry_sources` | `[]` | Overrides per source: `{site, node?, source?, stale_after?, offline?}`; `offline: []` means no window for that source |

The sink is reachable through the `ingest` Service in the exposure mode set by `homelab_exposure`.

## Change control (ADR 0017)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_repo_mode` | `branch` | `branch`; `commit`: Flux follows exactly the commit this deploy runs from ([ADR 0039](adr/0039-deploy-from-an-orchestrator.md)), which must be on a branch of the public repository; or `signed-tag`: Flux applies only the highest `vX.Y.Z` tag with a valid OpenPGP signature |
| `HOMELAB_GIT_SIGNING_KEY_FILE` (env, first run) | none | Your armored OpenPGP public key, for signed-tag mode |
| `homelab_drift_calendar` | `05:30` daily | Read-only drift check; differences go to ntfy |

## Upgrades, repair limits, drills (ADR 0018)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_k3s_start_limit_burst` / `_interval` | `5` / `1h` | k3s restarts allowed before systemd stops and alerts |
| `homelab_drill_calendar` | the 15th of Jan, Apr, Jul, Oct, 06:00 | Quarterly restore drill |

## Container registries (PLACEHOLDER)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_registry_mirrors` | `{}` | k3s `registries.yaml` mirrors (pull-through cache) |
| `homelab_registry_configs` | `{}` | Registry credentials, e.g. a Docker Hub token to avoid rate limits |

## Platform components for apps

| Component | Use |
|---|---|
| `platform/components/tenant-baseline` | Pod Security baseline, default-deny ingress with allows for same namespace, the Gateway and Tailscale |
| `platform/components/tenant-quota` | ResourceQuota and LimitRange defaults |
| `platform/components/expose-private/<mode>` | Expose Services labelled `homelab.io/expose=private` |
| `platform/components/sso-oidc` | OIDC login at the Gateway (PLACEHOLDER until an identity provider exists) |
| `platform/components/egress-allowlist` | Egress limited to DNS and the same namespace (agents, untrusted input); add your own allows |

Priority classes for pods: `homelab-platform`, `homelab-ingest`, `homelab-batch`.

## First-run inputs (environment variables)

| Variable | Used for |
|---|---|
| `HOMELAB_AGE_KEY_FILE` | Path to the age key you generated on another machine (required once) |
| `TS_AUTHKEY` | Host joins the tailnet (tailscale mode) |
| `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_CLIENT_SECRET` | Tailscale Kubernetes operator (tailscale mode) |
| `HOMELAB_ALLOW_WIPE=yes` | Consent to erase disks with existing data |

With the Ansible collection these are options of its roles: [collection](../ansible/collection/README.md).

Pass them with `sudo VAR=value ./deploy`. They are stored root-only under
`/etc/homelab/`, so re-runs do not need them again.

## Cluster

| Variable | Default | Meaning |
|---|---|---|
| `k3s_version` | pinned | k3s release |
| `homelab_flux_version` | pinned | Flux release |
| `homelab_flux_sha256` | pinned | SHA-256 of that release's `install.yaml`; change both together |
| `homelab_repo_url` / `homelab_repo_ref` | from this checkout | Repository and branch Flux follows (https, public) |
| `homelab_cluster_path` | `clusters/home` (host_vars) | Directory Flux applies |

## Role tunables worth knowing

| Variable | Role | Default |
|---|---|---|
| `preflight_min_ram_mb` | preflight | `30000` |
| `base_reboot_time` | base | `04:00` (patch reboot window) |
| `storage_snapshot_policy` | storage | 36 hourly, 30 daily, 3 monthly |
| `cluster_etcd_snapshot_cron` / `_retention` | cluster | every 6 h, keep 20 |
| `protect_host_paths` | protect | `/etc/homelab`, k3s config and token, netplan |
| `verify_pvc_test` | verify | `true` |
| `verify_strict_listeners` | verify | `false` |

## Per-namespace quotas

Include `platform/components/tenant-quota` in an app's kustomization. Defaults:
4 CPU / 8 GiB requested, 16 GiB memory limits, 20 claims, 100 GiB of `fast`,
1 TiB of `bulk`, with LimitRange defaults so pods without resources still fit.
Patch the numbers in the app's overlay when needed.
