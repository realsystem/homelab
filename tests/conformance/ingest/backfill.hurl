# TI-011, TI-012, TI-030, TI-031: line protocol, 12 h old, written out of order
# (newest first), read back at the right timestamps and in time order.
POST {{base_url}}/write
Authorization: Bearer {{token}}
```
conformance_backfill,site=conformance,node=hurl,source=backfill value=3 {{t3_ns}}
conformance_backfill,site=conformance,node=hurl,source=backfill value=1 {{t1_ns}}
conformance_backfill,site=conformance,node=hurl,source=backfill value=2 {{t2_ns}}
```
HTTP 204

# Make just-written data searchable (VictoriaMetrics; other sinks may answer 404 here).
POST {{base_url}}/internal/force_flush
Authorization: Bearer {{token}}
HTTP *

GET {{base_url}}/api/v1/export
Authorization: Bearer {{token}}
[QueryStringParams]
match[]: conformance_backfill_value{site="conformance",source="backfill"}
# Written data must become readable within 10 s (TI-012); retry until the asserts pass.
[Options]
retry: 10
retry-interval: 1000
HTTP 200
[Asserts]
jsonpath "$.metric.__name__" == "conformance_backfill_value"
jsonpath "$.metric.node" == "hurl"
jsonpath "$.values" count == 3
jsonpath "$.values[0]" == 1
jsonpath "$.values[1]" == 2
jsonpath "$.values[2]" == 3
jsonpath "$.timestamps[0]" == {{t1_ms}}
jsonpath "$.timestamps[2]" == {{t3_ms}}
