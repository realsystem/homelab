# Contract: telemetry ingest (v0.2)

**Status:** draft · 2026-12-09 · Source requirements: [requirements/telemetry-ingest.md](../requirements/telemetry-ingest.md)

Any sink that passes the conformance suite in [`tests/conformance/`](../../tests/conformance/README.md)
meets this contract, whatever runs it (the k3s module on this host, a compose stack, a
NAS-backed setup in Phase 2). This is the same rule as Autonomy's NFR-011: an
implementation is replaceable when it passes the same conformance level. Each clause has
an id, and the test that proves it is named next to it.

Evidence tags as in Autonomy's design package: **[V]** verified by a test here, **[D]** design
decision, **[A]** assumption not yet verified.

## 1. Transport and authentication

| Id | Clause | Proven by |
|---|---|---|
| TI-001 | The sink accepts writes over HTTP(S) on one base URL; clients dial out to it, the sink never connects to clients | [D] |
| TI-002 | Every write needs a bearer token (`Authorization: Bearer <token>`). Missing or wrong token: HTTP 401, nothing stored | `auth.hurl` [V] |
| TI-003 | One token per site, so a site can be revoked alone. Tokens are secrets (`secret://` references or SOPS files), never in Git in plaintext | [D] |
| TI-004 | The ingest URL is reachable only on the private path (`homelab_exposure`: tailnet or WireGuard), never on a public interface | host `verify` role, lab `verify` [V] |
| TI-005 | A valid token reaches only the ingest and read paths above. Admin paths (delete, snapshot, TSDB status) are not routed, and the proxy's own metrics, flags and pprof endpoints need an admin key | lab `verify` (route check) [V] |
| TI-007 | A token is bound to its site: whatever the client sends, writes are stored with that `site` label and reads return only that site. Exception: sites the operator lists as unrestricted (a hub that forwards for others) | lab `verify` (isolation check) [V] |
| TI-006 | Accepted data survives a restart of the store | lab `verify` (restart check) [V] |

## 2. Protocols

| Id | Clause | Proven by |
|---|---|---|
| TI-010 | Prometheus remote write: `POST <base>/api/v1/write` (snappy protobuf) | `outage-replay` CI job (vmagent) [V] |
| TI-011 | InfluxDB line protocol: `POST <base>/write`, nanosecond timestamps unless `precision` says otherwise; metric name `<measurement>_<field>` | `backfill.hurl` [V] |
| TI-012 | Queries for verification and dashboards: Prometheus query API under `<base>/api/v1/`, raw export under `<base>/api/v1/export`; accepted data is readable within 10 s | `backfill.hurl` [V] |

## 3. Labels

| Id | Clause | Proven by |
|---|---|---|
| TI-020 | Every series carries `site`, `node` and `source`. Values are lowercase `[a-z0-9-]`, set by the client from its own configuration; the sink overwrites `site` (TI-007) | client templates [D] |
| TI-021 | No high-cardinality labels (timestamps, request ids, free text). Budget: under 10,000 active series per site | sizing notes [D] |

## 4. Time and backfill

| Id | Clause | Proven by |
|---|---|---|
| TI-030 | Samples up to 7 days old are accepted and stored at their own timestamps (sites buffer through 12 h outages) | `backfill.hurl` (12 h) [V], 7 d [A] |
| TI-031 | Out-of-order samples within a series are accepted and returned in time order | `backfill.hurl` [V] |
| TI-032 | A client with a disk queue that keeps producing while the sink is down delivers everything after the sink returns: no gaps and no duplicates | `outage-replay` CI job [V] |

## 5. Health and staleness

| Id | Clause | Proven by |
|---|---|---|
| TI-040 | A source that stops reporting raises an alert after its `STALE_AFTER`, not inside its `EXPECTED_OFFLINE` window, and resolves when data returns | `tests/alerts` unit tests (CI) and lab `verify` (stale source alerts, live one does not) [V] |
| TI-041 | The default `STALE_AFTER` is not shorter than the longest expected gap | preflight rejects malformed durations and windows; the value is the operator's to size [A] |

## 6. Interoperability with Autonomy

- Autonomy's hub telemetry (`autonomy/ops/hub`: OTel Collector → Prometheus) can write to this
  sink with the Collector's `prometheusremotewrite` exporter (TI-010), so the home hub runs one
  time-series store, not two. [D]
- Clients follow the same label contract as Autonomy cells (`site` = cell's site, `node` = node id).

## Versioning

- v0.2 (2026-12-22): TI-007 added. A client that wrote several sites through one token must be
  listed in `homelab_telemetry_unrestricted_sites`.

Changes that would make a passing sink fail are a new major version; record them in this
file with the date.
