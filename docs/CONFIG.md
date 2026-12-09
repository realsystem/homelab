# Configuration reference

All defaults live in `ansible/inventory/group_vars/all/homelab.yml`. Override
them in `ansible/inventory/host_vars/<host>/vars.yml`, or for one run with
`-e name=value` (values given with `-e` arrive as text; the roles cast them).
Role-level tunables are in each role's `defaults/main.yml`.

## Platform

| Variable | Default | Meaning |
|---|---|---|
| `homelab_expected_os_version` | `26.04` | Preflight refuses any other Ubuntu release |
| `homelab_node_name` | host name | Kubernetes node name and tailnet host name |
| `homelab_node_ip` | default IPv4 | Address k3s advertises |
| `homelab_admin_user` | `$SUDO_USER` | Gets a kubeconfig; its SSH key presence gates SSH hardening |
| `homelab_state_dir` | `/etc/homelab` | Root-only: age key, stored credentials |

## Storage

| Variable | Default | Meaning |
|---|---|---|
| `homelab_pool_fast` / `homelab_pool_bulk` | `fast` / `bulk` | ZFS pool names |
| `homelab_fast_partlabel` | `homelab-fast` | GPT label of the NVMe partition backing `fast` |
| `homelab_fast_min_free_gib` | `100` | Free space required after the last partition on the boot disk |
| `homelab_bulk_disks` | `auto` | `auto` = rotational, non-removable, non-USB disks other than the boot disk, at least `homelab_bulk_min_size_gib` in size; or an explicit list of `/dev/disk/by-id` paths (skips auto-selection) |
| `homelab_bulk_disk_count` | `4` | Disks the run must find; any other count stops the run |
| `homelab_bulk_min_size_gib` | `1000` | Auto-selection ignores smaller disks |
| `homelab_bulk_layout` | `mirror` | `mirror` (pairs), `raidz1`, `raidz2` |
| `homelab_arc_max_gib` | `8` | ZFS cache cap |
| `homelab_allow_wipe` | from `HOMELAB_ALLOW_WIPE=yes` | Consent to erase disks that already hold data |

## Network

| Variable | Default | Meaning |
|---|---|---|
| `homelab_ssh_port` | `22` | |
| `homelab_ssh_allow_v4` / `_v6` | RFC1918 + tailnet range / ULA + link-local | Sources allowed to reach SSH |
| `homelab_tailnet_enabled` | `true` | Join the tailnet on the host |
| `homelab_tailscale_operator_enabled` | `true` | Install the Tailscale operator credentials. If you set it to `false`, also remove `platform/tailscale-operator` from `clusters/<name>/kustomization.yaml`, or Flux will wait for an operator that cannot start |
| `homelab_tailscale_tags` | `[]` | Tags for the host node |

## Credentials (first run, environment variables)

| Variable | Used for |
|---|---|
| `TS_AUTHKEY` | Host joins the tailnet |
| `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_CLIENT_SECRET` | Tailscale Kubernetes operator |
| `HOMELAB_ALLOW_WIPE=yes` | Consent to erase disks with existing data |

Pass them with `sudo VAR=value ./deploy`. They are stored root-only under
`/etc/homelab/secrets/`, so re-runs do not need them again.

## Cluster

| Variable | Default | Meaning |
|---|---|---|
| `k3s_version` | pinned | k3s release |
| `homelab_flux_version` | pinned | Flux release |
| `homelab_repo_url` / `homelab_repo_ref` | from this checkout | Repository and branch Flux follows (must be https and public) |
| `homelab_cluster_path` | required | Directory under the repo Flux applies, e.g. `clusters/home` |

## Role tunables worth knowing

| Variable | Role | Default |
|---|---|---|
| `preflight_min_ram_mb` | preflight | `30000` |
| `base_reboot_time` | base | `04:00` (patch reboot window) |
| `storage_snapshot_policy` | storage | 36 hourly, 30 daily, 3 monthly |
| `cluster_etcd_snapshot_cron` / `_retention` | cluster | every 6 h, keep 20 |
| `verify_pvc_test` | verify | `true` |
| `verify_strict_listeners` | verify | `false` |
