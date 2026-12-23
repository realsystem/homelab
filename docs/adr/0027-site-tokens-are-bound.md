# 0027: A site's token is bound to its site

Status: accepted
Supersedes: the consequence in 0022 that no site label is forced by the sink; the 7 day limit in 0023.

## Context
Every token could read all sites' data and write under any site's name. A leaked token from one
remote site exposed the others. Separately, a source silent for more than 7 days left the alert's
lookback, which ended the alert with a false "resolved" notice.

## Decision
- vmauth adds `extra_label=site=<site>` to every request made with a site's token.
  VictoriaMetrics then overwrites the label on writes and filters every read by it. Clients
  cannot override it. `homelab_telemetry_unrestricted_sites` lifts it for a token that must
  handle several sites.
- vmalert records when each source was last seen (`homelab:source_last_seen`) into the store. The
  alerts read that small series over `homelab_telemetry_watch_for` (30 days).

## Consequences
- A client that sends a wrong `site` label is corrected silently.
- Grafana and vmalert read the store directly and still see every site.
- After the watch period a source is dropped with a resolved notice; the alert text says so.

## Revisit when
Sites need to share data with each other, or tokens need finer rights (write-only).
