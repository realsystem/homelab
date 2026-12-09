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
| `homelab_fast_min_free_gib` | `100` | Free space required after the last partition on the boot disk |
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
| `homelab_lan_pool` | empty | Free LAN range outside your router's DHCP range, e.g. `a.b.c.240-a.b.c.249` |
| `homelab_lan_gateway_ip` | empty | Address of the shared Gateway, from that pool |

Apps attach an HTTPRoute to Gateway `lan` in namespace `envoy-gateway-system`.
The pool does not auto-assign: a Service gets a LAN address only by asking for
pool `lan` (annotation `metallb.io/address-pool: lan`).

## Host network

| Variable | Default | Meaning |
|---|---|---|
| `homelab_ssh_port` | `22` | |
| `homelab_ssh_allow_v4` / `_v6` | RFC1918 + tailnet range / ULA + link-local | Sources allowed to reach SSH |

## Watchdog (ADR 0012)

| Variable | Default | Meaning |
|---|---|---|
| `homelab_heartbeat_url` | empty (off) | Push URL on ANOTHER device (e.g. a self-hosted Uptime Kuma push monitor); pinged only while the cluster API is ready and all pools are healthy |
| `homelab_heartbeat_interval` | `5min` | |
| `homelab_ntfy_url` / `homelab_ntfy_topic` | empty (off) | ntfy server for ZFS events (degraded pool, resilver, scrub errors) |

## First-run inputs (environment variables)

| Variable | Used for |
|---|---|
| `HOMELAB_AGE_KEY_FILE` | Path to the age key you generated on another machine (required once) |
| `TS_AUTHKEY` | Host joins the tailnet (tailscale mode) |
| `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_CLIENT_SECRET` | Tailscale Kubernetes operator (tailscale mode) |
| `HOMELAB_ALLOW_WIPE=yes` | Consent to erase disks with existing data |

Pass them with `sudo VAR=value ./deploy`. They are stored root-only under
`/etc/homelab/`, so re-runs do not need them again.

## Cluster

| Variable | Default | Meaning |
|---|---|---|
| `k3s_version` | pinned | k3s release |
| `homelab_flux_version` | pinned | Flux release |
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
