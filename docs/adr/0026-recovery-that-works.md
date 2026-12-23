# 0026: Recovery paths that hold when used

Status: accepted
Supersedes: parts of 0002 and 0006 (`vmbackup` for the TSDB), 0012 (what goes off-site), 0016 (what a
rebuild needs) and 0018 (what the drill proves). The rest of each stands.

## Context
A review on 2026-12-22 tested the recovery paths. The off-site backup left out etcd and the host
configuration, because `--one-file-system` skips datasets mounted below `backups/`. App data was
never sent. Pruning failed on the append-only target the docs recommend. The restore drill passed
with no replica. The NVMe runbook stopped at the first replication. `./deploy upgrade` could not
start. Turning telemetry off deleted its volume.

## Decision
- **Off-site holds everything needed**: the backup directories with the datasets inside them, and
  every app volume, read from its newest sanoid snapshot. `homelab-volumes` (a small script; no
  ready tool mounts "the newest snapshot of each") does the mounting.
- **Pruning is its own weekly unit** and can be turned off, so a target that refuses deletes
  cannot fail or hide a backup.
- **The drill fails** on a missing, incomplete or old replica, and checks the off-site copy for
  etcd snapshots and volumes.
- **A rebuilt host sets earlier backups aside** (rename or copy, never delete) before it writes
  to the bulk pool.
- **Turning a feature off keeps its data**: namespaces and volumes that hold data carry
  `kustomize.toolkit.fluxcd.io/prune: disabled`. It does remove timers, credentials and the
  WireGuard interface.
- **Upstreams**: an installed host can be re-deployed without them; a new machine needs GitHub,
  the registries and the chart repositories. ADR 0016 promised more than the code did.
- **A self-check** sends pool fullness, a sink that is down and stale backups to ntfy, so they
  are noticed without an external heartbeat too.

## Consequences
- The first off-site upload is as large as your volumes. `homelab_offsite_volumes: false` opts out.
- Volumes are copied from atomic ZFS snapshots, as after a power cut. VictoriaMetrics is built to start
  from that state, so `vmbackup` is not used; an app that needs more must
  dump its data to a volume itself.
- Data of a disabled feature uses space until you delete it (RUNBOOKS.md, "Turn a feature off").
- `tests/recovery` runs these paths in CI against a stub `zfs`. ZFS itself is only exercised on
  the host.

## Revisit when
An app needs application-consistent backups, or the off-site volume copy outgrows the target.
