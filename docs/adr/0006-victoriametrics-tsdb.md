# 0006: VictoriaMetrics single-node as the TSDB

Status: proposed (from the requirements; no deviation)

## Decision
VictoriaMetrics single-node on the `fast` class, with Prometheus remote-write
and InfluxDB line-protocol ingest.

## Reasons
Remote sites buffer for hours and push in bursts. Old and out-of-order samples
must be accepted, which plain Prometheus does not do. Resource use is low
enough for a shared home box.

## Consequences
Retention and cardinality are config, with sizing notes in the docs. Backups use
`vmbackup` snapshots, not file copies of a live data dir.

## Revisit when
Ingest above what single-node VictoriaMetrics handles on this box, or a need for clustering.
