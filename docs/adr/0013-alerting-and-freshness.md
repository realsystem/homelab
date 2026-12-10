# 0013: Failure alerts and backup freshness

Status: accepted
Relates to: 0012

## Context
The most common way small self-hosted setups lose data is a backup job that silently
stops working. A failed systemd timer only writes to the journal. The first heartbeat
checked cluster and pool health but not whether backups were current.

## Decision
- Every backup unit (replication, host backup, off-site, off-site read-back) and key
  existing services (k3s, sanoid, ZED, smartd, NUT) have `OnFailure=homelab-notify@`.
  The notifier posts to ntfy when configured.
- Each backup touches a stamp in `/var/lib/homelab/` on success. The heartbeat is
  withheld when any stamp, or the newest etcd snapshot, is older than its limit. So a
  backup that stops for any reason (even one that never fails loudly) stops the
  heartbeat, and the watchdog on the other device alerts.
- Flux reconciliation errors go to the same ntfy topic (generic webhook provider).
- SMART: short self-test daily, long weekly, temperature limits; warnings go to ntfy.
- One small shell utility (`homelab-ntfy`, about 10 lines) is shared by systemd, smartd
  and NUT, because those tools call an executable and none ships an ntfy client.

## Consequences
- Two independent alert paths: push (ntfy, from this box) and absence (heartbeat, on
  another box). Losing the box entirely is caught by the second.
- Until `homelab_ntfy_url` and `homelab_heartbeat_url` are set, failures are only
  logged; the deploy summary says so.

## Revisit when
More than about 20 alerts per week (alert fatigue: tune or route by severity), or a monitoring stack that can replace the shell notifier.
