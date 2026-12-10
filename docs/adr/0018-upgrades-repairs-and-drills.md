# 0018: Upgrades with rollback, repair limits, backup manifests and restore drills

Status: accepted · 2026-12-09
Relates to: Autonomy OPS-002 (restore tested), OPS-003 (repairs limited), OPS-004 (rollback on failed readiness)

## Decision
- **Upgrades** (`./deploy upgrade`): before, an etcd snapshot, a recursive ZFS snapshot of the
  fast pool's volumes and a copy of the k3s binary; after, the full verify role. On any failure
  the previous binary is restored, k3s restarted and checked, an alert sent, and the run fails.
  Flux HelmReleases roll back a failed upgrade (`remediation.strategy: rollback`).
- **Repair limits**: k3s may restart at most `homelab_k3s_start_limit_burst` times per
  `homelab_k3s_start_limit_interval`; then systemd stops trying and `OnFailure` alerts. This is
  Autonomy's "stops after repeated failures" rule applied to the one automatic repair here.
- **Backup manifests**: `deployed.json` travels with the host backup and becomes
  `/bulk/backups/MANIFEST.json` in every off-site backup.
- **Restore drills**: quarterly (`homelab-restore-drill.timer`, or `./deploy restore-drill`),
  each replicated volume is cloned and mounted, the host backup's age key and instance file are
  compared with the live ones, the newest etcd snapshot is checked, and the age key is restored
  from the off-site copy and compared. Result goes to ntfy either way.
- **Recovery target**: total loss of this box restored on new hardware in under 4 hours from
  off-site copies plus the keys you hold (Autonomy's home-hub target). Runbook in RUNBOOKS.md.

## Consequences
The automated drill proves the backups are readable and current; it does not prove the 4-hour
target. That needs a manual drill on spare hardware once a year (RUNBOOKS.md).

## Revisit when
An upgrade rollback is needed in practice (check the procedure held), or a second machine makes
a rolling upgrade possible.
