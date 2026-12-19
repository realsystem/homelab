# 0005: Plain Helm charts for telemetry, not the VictoriaMetrics operator

Status: superseded by 0022 (packaging only)

## Decision
Deploy victoria-metrics-single, vmauth, vmalert, Grafana and Alertmanager from
plain charts wrapped by Kustomize components.

## Reasons
- Fewer CRDs and controllers on a small cluster.
- The sink must stay swappable (Phase 2 move, possibly to another host or
  Compose). Plain components map onto both.
- Each module is opt-in, so a user can run only the TSDB, or TSDB plus Grafana.

## Consequences
No VMAgent/VMAlert custom resources. If scale ever needs the operator, adopt
it in a new ADR.

## Revisit when
More than about 10 VictoriaMetrics components, or a need the plain charts cannot express.
