# 0023: Stale-source alerts with vmalert and Alertmanager

Status: accepted
Relates to: 0022, 0011, TI-040, TI-041

## Context
The ingest contract (TI-040) requires an alert when a source stops reporting, except inside an
expected offline window. A site that sends nothing is otherwise invisible: no error, just a gap.

## Decision
- A separate opt-in Flux layer, `telemetry-alerts` (`homelab_telemetry_alerts_enabled`), adds
  vmalert and Alertmanager to namespace `telemetry`. It depends on the `telemetry` layer.
- The host bootstrap renders the rules (`vmalert-rules.yml.j2`) from `homelab_telemetry_stale_after`,
  `_stale_for`, `_offline` and `_sources` into the Secret `vmalert-rules`. Rules are not in Git
  because they name sites. One rule covers every source by default; each entry of
  `homelab_telemetry_sources` gets its own rule and is excluded from the default one.
- A source is a `(site, node, source)` label set, and "stopped" means its newest sample is older
  than `stale_after` for `stale_for`, while the current time is outside every offline window.
  Windows have a time zone and may wrap midnight. vmalert's own `ALERTS` series are excluded,
  otherwise a pending alert would count as fresh data and cancel itself.
- Alertmanager sends a webhook to ntfy with ntfy's `template=alertmanager`, resolved notices
  included. Without an ntfy address the receiver is empty: alerts are visible in vmalert only.
- The expression is proven by `tests/alerts` (vmalert-tool unit tests, CI job `manifests`); the
  wiring by lab `verify` (a source with a 2 h old sample alerts, a live one does not).

## Consequences
- Only series seen in the last 7 days are watched; a source silent for longer stops alerting.
- A site name that is a typo creates no alert (nothing ever reported); the first data does.
- vmalert and Alertmanager are not exposed outside the cluster.

## Revisit when
Alerts are needed on other conditions (disk, lag, rejected samples), or more than one
notification channel is wanted.
