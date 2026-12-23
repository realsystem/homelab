# Conformance suite: telemetry ingest

Proves a sink meets [docs/contracts/telemetry-ingest.md](../../docs/contracts/telemetry-ingest.md).
Each test names the contract clauses it covers.

| Test | Clauses | Runs against |
|---|---|---|
| `ingest/auth.hurl` | TI-002 | any endpoint |
| `ingest/backfill.hurl` | TI-011, TI-012, TI-030, TI-031 | any endpoint |
| outage and replay (CI job `conformance`) | TI-010, TI-032 | CI only: it stops and starts the sink |

For a quick end-to-end trial on one machine (fake readings, a source that goes silent) see
`tests/local/simulate.sh` and the runbook "Test the telemetry path locally".

## Run against a real endpoint

Needs [Hurl](https://hurl.dev). The timestamps are 12 hours ago, one second apart:

```
now=$(date +%s)
t1=$(( (now - 43200) * 1000 )); t2=$(( t1 + 1000 )); t3=$(( t1 + 2000 ))
hurl --test \
  --variable base_url=https://ingest.example.internal \
  --variable token="$(cat /path/to/site-token)" \
  --variable t1_ms=$t1 --variable t3_ms=$t3 \
  --variable t1_ns=${t1}000000 --variable t2_ns=${t2}000000 --variable t3_ns=${t3}000000 \
  tests/conformance/ingest/*.hurl
```

A site token stores and reads only its own site (TI-007), whatever `site` the suite sends.
The suite writes series named `conformance_*` with `site="conformance"`; delete them after
a run against a production sink if you want a clean database.
