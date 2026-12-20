# 0024: Grafana with a provisioned datasource and dashboard

Status: accepted
Relates to: 0022, 0023, 0006

## Context
Operators need to see what the store holds and which sources are silent. Alerts (ADR 0023) tell
when something stopped; a dashboard shows the state at a glance. ADR 0005 listed Grafana.

## Decision
- Grafana is an opt-in Flux layer, `telemetry-grafana` (`homelab_telemetry_grafana_enabled`),
  in namespace `telemetry`, as plain manifests (as in ADR 0022). Variants: `https` (HTTPRoute
  `grafana.<homelab_lan_domain>` on the LAN Gateway), `internal` (no route; `kubectl port-forward`),
  `disabled`. The variant follows the LAN settings.
- The datasource (type `prometheus`, URL `http://victoria-metrics:8428`) and the "Source health"
  dashboard are files in Git, provisioned read-only. Grafana reads the store directly, inside the
  cluster; it does not go through vmauth and has no per-site token.
- One local `admin` user. The password is generated once into
  `/etc/homelab/secrets/telemetry/_grafana.password` and published as Secret `grafana-admin`.
  Sign-up, anonymous access, analytics and update checks are off. SSO is the placeholder in ADR 0014.
- A 2 Gi volume on the telemetry storage class holds Grafana's own database (users, preferences).
  It is not backed up: everything else is provisioned from Git.
- Runs as root with a read-only root filesystem and only the capabilities it needs to write its
  volume, for the same volume-ownership reason as ADR 0022.

## Consequences
- Grafana sees all sites. Per-site dashboards for a site's own staff would need per-site data
  sources behind vmauth; not provided.
- The dashboard must not contain `${...}`, which Flux would substitute; CI checks it.
- Anyone on the LAN who can reach the Gateway sees the login page; access needs the admin password.

## Revisit when
More than one human needs access, SSO is wanted, or dashboards are edited often enough that
provisioning from Git gets in the way.
