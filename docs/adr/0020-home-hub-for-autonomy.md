# 0020: This host is Autonomy's home-hub cell; k3s is its host runtime

Status: accepted · 2026-12-09
Relates to: Autonomy ADR-019 (supersedes ADR-011 for the home hub), Autonomy Q-03

## Context
Autonomy's design names a `home-hub` cell (owner console, knowledge, workers, the backup
archive) and leaves open which machine it is (Q-03). Autonomy ADR-011 chose "containers and
systemd; no Kubernetes" for its components.

## Decision
- This host is the home hub. Its host runtime is k3s, recorded in Autonomy ADR-019, which
  supersedes ADR-011 for the home hub only.
- Autonomy components keep their portable packaging (container image, config, `secret://`
  references), so the same image runs under compose or systemd on the Pi and the VPS.
  Nothing in an Autonomy component may depend on Kubernetes APIs.
- Agents run in namespaces with `tenant-baseline` and `egress-allowlist` (Autonomy's
  security doc: agents get limited egress).
- The telemetry sink here is also the hub's metrics store (contract TI-010).

## Revisit when
Autonomy ADR-019 is superseded, or a component starts needing Kubernetes APIs.
