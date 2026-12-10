# 0012: Recovery on one box, and an external watchdog

Status: accepted

## Context
Single NVMe without redundancy; all alerting runs on the same machine, so it
cannot report its own outage. Remote sites buffer silently when the server is
down, so an outage can go unnoticed for days.

## Decision
- **Replication**: `syncoid` copies `fast/k8s` to `bulk/replica` hourly (received
  unmounted); sanoid prunes the replica's snapshots.
- **Host backup**: `/etc/homelab`, k3s config and token, and netplan files are
  copied daily to `bulk/backups/host` (rsync, root-only).
- **etcd**: k3s snapshots every 6 h to `bulk/backups/etcd`.
- **Watchdog**: a heartbeat to an endpoint on *another* device every 5 min, sent
  only when the cluster API is ready and all pools are healthy. The other device
  alerts on silence. Off until `homelab_heartbeat_url` is set (no SaaS default).
- **ZFS events** go to an ntfy server you name (ZED's built-in ntfy support).
- All of it is systemd units running existing tools; no scripts.

## Consequences
- Covers NVMe loss and bad changes; does not cover losing the whole box. Off-site
  backup (restic to a target you own) remains an optional later module.
- SMART warnings that do not yet cause I/O errors are not pushed anywhere until
  the telemetry module scrapes them.

## Revisit when
A second site that can hold replicas (replace bulk-pool replicas with off-site ZFS replication).
