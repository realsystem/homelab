# 0022: Telemetry sink as plain manifests, with per-site tokens

Status: accepted
Supersedes: 0005 (how the sink is packaged only; the other decisions in 0005 stand)
Relates to: 0003, 0006, 0011

## Context
ADR 0005 planned Helm charts for the sink. The first piece, VictoriaMetrics behind vmauth,
is two Deployments, two Services and a PVC. A chart adds a HelmRepository, values files and a
rollback story for little gain, and its defaults expose more than the contract allows.

## Decision
- The `telemetry` platform layer is plain Kubernetes manifests (`platform/telemetry/base`),
  one directory per exposure mode (`none`, `wireguard`, `tailscale`) that adds the matching
  `expose-private` component. `disabled` is empty. Later pieces (vmalert, Grafana, backup jobs)
  join the same layer as separate manifests, each opt-in.
- Writers dial in through vmauth, one bearer token per site (TI-003). Tokens are generated once
  per site by the gitops role into `/etc/homelab/secrets/telemetry/<site>.token`, never in Git,
  and published as the Secret `vmauth-config`. Delete a file and re-run to rotate.
- vmauth routes only the contract's ingest and read paths. Admin paths (delete, snapshot, TSDB
  status) are not routed. vmauth's own metrics, flags, pprof and reload endpoints need an admin
  key (`_admin.key`), because they would otherwise answer anyone who reaches the ingest port.
- VictoriaMetrics runs as the image's user (root) with a read-only root filesystem, no
  capabilities and no privilege escalation. A new ZFS dataset is root-owned and not every volume
  driver honours `fsGroup`, so a non-root user could not write on the host.
- Disabled unless `homelab_telemetry_enabled` is true and `homelab_telemetry_sites` is not empty.

## Consequences
- The conformance suite runs in the lab against the in-cluster sink (Hurl in a Job), as well as
  in the CI `conformance` job against bare containers.
- No site label is forced by the sink yet (TI-020 is still set by clients).
- Changing the sink to a Helm chart or the operator later needs a new ADR.

## Revisit when
More than five telemetry components in the layer, or a need to template per-site resources that
plain manifests cannot express cleanly.
