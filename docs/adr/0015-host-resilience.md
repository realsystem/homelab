# 0015: Resource safety, power and hung-kernel recovery

Status: accepted (UPS and off-site parts are placeholders until the hardware exists)

## Decision
- **Memory reservations:** the kubelet keeps `system-reserved` (2 GiB plus the ZFS ARC
  cap, since the kubelet counts the ARC as used memory) and `kube-reserved` (1 GiB), with a
  hard eviction threshold, so a leaking pod is evicted before the node runs out of memory.
- **Priority classes:** `homelab-platform` > `homelab-ingest` > default (0) >
  `homelab-batch` (never preempts, evicted first).
- **Graceful shutdown:** the kubelet stops pods during host shutdown (UPS, patch reboots).
- **Hardware watchdog:** systemd pets the board watchdog (`iTCO_wdt` by default) and the
  board reboots a hung kernel. Ubuntu blacklists watchdog drivers from auto-loading, so
  the module is loaded explicitly.
- **Power restore:** the BMC is set to power the box on after a power cut.
- **UPS (NUT):** clean shutdown on low battery, events to ntfy. Off until a UPS exists.
- **Off-site (restic):** daily backup of `/bulk/backups` and `/bulk/archive` to a target you
  own, weekly read-back check. Off until a target exists. An append-only rest-server
  target protects against a compromised server deleting its own backups.
- **Registry mirrors:** optional `registries.yaml` for pull-through caches and Docker Hub
  credentials, so rebuilds do not stall on rate limits.

## Not done (accepted risk)
- Digest pinning and signature verification for every image: charts are pinned by version;
  the effort is not worth it at this scale. Revisit for internet-exposed apps.
- Mirrored NVMe: needs a second drive and code changes; replication to `bulk` covers it.

## Revisit when
A UPS or off-site target installed (turn the placeholders on), or memory pressure evictions seen in practice.
