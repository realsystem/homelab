# 0019: Join the existing fleet tooling: edge_server heartbeat protocol, Autonomy lab contract

Status: accepted · 2026-12-09
Relates to: Autonomy P14 ("smallest thing"), P10 ("the doctor is never the patient"), `design/lab.md` §3.1

## Context
`edge_server` already runs an off-site Uptime Kuma (`ops/monitor`, provisioned from code) and
host senders with a fixed protocol. Autonomy has a laptop lab with a contract every repo's
lab script follows. Building separate equivalents here would duplicate both.

## Decision
- **Heartbeat**: `homelab-heartbeat` speaks edge_server's sender protocol. For a Kuma push URL
  it sends `status=up|down&msg=<summary>`, with the reason when down (API not ready, pool not
  healthy, a backup stale). For other URLs it pings only while healthy. The receiver is
  edge_server's off-site monitor: make a push monitor for this host with `kuma-provision.sh`.
  No second Uptime Kuma.
- **Lab**: `lab/lab.sh up | down | status | logs [service] | reset | verify` follows the
  Autonomy contract (`LAB_DIR`, `LAB_NETWORK`, `LAB_PROJECT`, `LAB_REPOS`; writes
  `$LAB_DIR/homelab.env`; only bash, git and docker; idempotent; no sudo; containers labelled
  `autonomy.lab=true`). It pushes the working tree to an in-lab OCI registry, so uncommitted
  changes are tested. CI's e2e job runs exactly this.

## Consequences
Autonomy's orchestrator can add the homelab part to its lab. Remote restarts of this box, if
ever wanted, should use edge_server's TOTP-gated peer requests (Autonomy ADR-018), not new
automation here.

## Revisit when
The edge_server heartbeat protocol changes, or Autonomy's lab orchestrator calls this part.
