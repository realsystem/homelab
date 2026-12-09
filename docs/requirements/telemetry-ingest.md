# Task: build a reusable "telemetry ingest server" deploy set (server side only)

## Goal
Create a universal, parameterised deploy set that stands up a time-series
telemetry sink plus dashboards/alerts on any Linux host I own. It must be
reusable for different projects and sites WITHOUT editing the core. One
concrete use case drives the requirements (below), but it must live only in
examples/, never in the core.

## Driving use case (for requirements only, do not hardcode)
- Remote sites collect sensor data in Home Assistant on a Raspberry Pi. Their
  internet is intermittent and scheduled (about 12 h/day). The site buffers
  locally (vmagent with a disk-persistent queue) and pushes to this server
  whenever the link is up. Sites always dial out; the server never connects in.
- Backfill is normal: after a 12 h outage the server receives 12 h of
  old-timestamped data in a burst. Old timestamps must be accepted.
- The sink must be swappable. Phase 1 runs on a spare server (Supermicro X10,
  Docker host). Phase 2 moves to a NAS-backed setup (24-bay SAS shelf on a
  Lenovo M720s, 10 GbE). Migration must be a documented runbook, not a rewrite.
- Cloud is explicitly NOT the ingest path. Nothing in the core may require a
  third-party SaaS. Offsite backup is an optional module only.
- A separate home-automation instance on weak flash storage (USB) may consume
  summaries/alerts. It must never receive full history (write wear). Treat it as
  a consumer, not a sink.

## Hard rules
1. No hardcoded hostnames, IPs, paths, ports, site names, device names,
   labels, retention, thresholds or credentials. Everything comes from one
   documented config file (.env or values file) with an .env.example.
2. Core = generic. Specifics = examples/<name>/ overlays (include two:
   `examples/remote-sites-farm` and `examples/generic-iot`).
3. Modular: each component is an opt-in compose profile or module with a clear
   interface, so a user can run only the TSDB, or TSDB+Grafana, etc.
4. Secure by default: nothing published on 0.0.0.0. Bind to a configurable
   interface (default: loopback). Ingest is exposed only on a configured
   private interface (tailnet or WireGuard), with auth (bearer/basic via
   vmauth or Caddy) and optional TLS. Secrets come from files / SOPS, never
   from the repo. A production guard refuses default or dev secrets. Add a
   secret scan (gitleaks) to CI.
5. Storage is tiered and configurable: a "fast" path (SSD, for the TSDB) and
   an optional "bulk" path (NAS mount: NFS/SMB/local) for snapshots and raw
   archives. Never assume the TSDB lives on HDD or NAS.
6. amd64 and arm64 must both work. Pin image versions (digest or tag), no
   `latest`.

## Components (defaults are suggestions; deviate only with a written reason)
- TSDB: VictoriaMetrics single-node. It accepts old/out-of-order samples
  (plain Prometheus does not). Support Prometheus remote-write and InfluxDB
  line protocol ingest.
- Dashboards: Grafana, provisioned as code (datasource and a generic starter
  dashboard driven by labels, not by site names).
- Alerting: vmalert (+ Alertmanager or a webhook receiver) with PLUGGABLE
  notification targets (webhook, ntfy, Telegram, MQTT). Must include a generic
  "source stopped reporting" rule with:
    * per-source threshold (STALE_AFTER)
    * optional EXPECTED_OFFLINE windows (cron-like or HH:MM-HH:MM + timezone)
      so a known daily blackout does not page anyone
    * a documented default that is NOT shorter than the longest expected gap.
- MQTT (optional): Mosquitto with configurable topic prefix, auth, persistence.
  Includes a documented "summary bridge" pattern for low-volume pushes to a
  separate home-automation instance.
- Ingress (optional): Caddy or vmauth in front for auth/TLS/rate limit.
- Backup/restore: VictoriaMetrics snapshot -> bulk path (and optionally
  restic -> any S3/SFTP/rclone target, off by default). Scripted `backup`,
  `restore`, and a tested `migrate-host` runbook (stop, snapshot, rsync,
  start, repoint clients, verify no gaps).
- Optional daily raw export (Parquet/CSV) to the bulk path for long-term archive.
- Client-side contract (small, in `clients/`): a vmagent config template and
  systemd/compose unit showing disk-persistent remote-write with multiple
  `-remoteWrite.url` targets (so a second sink can be added in parallel), plus
  a labelling convention (site, node, source) as parameters. Document it so any
  other client (Telegraf, Home Assistant, ESPHome via MQTT) can follow the same
  contract.

## Deliverables
1. Repo layout proposal (standalone repo with name TBD, or an `ops/` folder in
   an existing repo, with a one-paragraph justification), then implement it.
2. `deploy` entrypoint (script or Makefile) with: `init` (generate config and
   secrets), `render`, `check` (preflight: ports, disk, perms, secrets, time
   sync), `up`, `down`, `status`, `backup`, `restore`, `migrate-host`,
   `upgrade`. Idempotent and safe to re-run.
3. Compose files/profiles, provisioning (Grafana, alert rules), .env.example,
   and the two example overlays.
4. Docs: README (5-minute quickstart), CONFIG reference (every variable),
   CONTRACT.md (ingest protocols, auth, labels, backfill guarantees),
   RUNBOOKS.md (migration, restore, upgrade, "no data" triage), sizing notes
   (retention vs disk, cardinality warnings), and short ADR-style decision
   notes for each non-obvious choice.
5. Tests (see below) and CI.

## Acceptance tests (must be automated: `deploy test`)
- Stack comes up from a clean .env.example plus generated secrets.
- Backfill: push samples timestamped 12 h in the past (and out of order);
  they are queryable at the right timestamps.
- Outage/replay: run a client with a disk queue, stop the server, keep
  producing, restart the server, and verify zero gaps and no duplicates.
- Auth: unauthenticated and wrong-token writes are rejected; the services
  listen only on the configured interfaces.
- Stale-source alert: fires after STALE_AFTER, does NOT fire inside an
  EXPECTED_OFFLINE window, and resolves on data return.
- backup -> wipe -> restore round trip preserves data.
- Production guard rejects dev/default secrets; gitleaks is clean.
- Grep check: no site-, farm- or hardware-specific strings in the core.

## Process and constraints
- Work in small PRs with tests. State assumptions at the top and continue;
  ask me only if a decision is irreversible or ambiguous in a way that changes
  the design.
- First step: write the repo layout and a short design note, then build the
  TSDB + ingest + auth + backfill/outage tests end-to-end, then add the
  other modules.
- Detect your environment: if there is no Docker daemon, verify with
  `docker compose config`, shellcheck, yamllint, schema validation and a
  fake-docker smoke test, and mark the Docker-dependent tests as
  "verified in CI only". Say clearly what was and was not run.
- If you have access to my Autonomy project/repos (edge_server deploy
  scripts, lab CI), follow their conventions: tailnet-only publishing,
  secret refs, production guard, pinned CI actions, Dependabot.
- Finish with a short report: what exists, what was verified, what is
  untested, and the exact commands for my first real deploy on a Linux host.