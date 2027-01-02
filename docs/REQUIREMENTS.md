# Requirements

**Status:** v1 · 2026-12-09 · Format from Autonomy's `design/requirements.md`: each requirement is a
testable constraint with an id and the check that proves it (ADR 0021).

Priority: **M** must, **S** should. Evidence: **[V]** a check exists and runs (CI job, verify
task, drill), **[A]** stated but not yet proven, **[Q]** open.

## Host and platform

| Id | Requirement | P | Proven by | Ev. |
|---|---|---|---|---|
| HL-001 | One command takes a fresh Ubuntu install to the full platform, with no questions mid-run | M | `./deploy`: run on the server; a rebuild from blank has not been repeated | [A] |
| HL-002 | Re-running the deploy changes nothing on a converged host | M | `homelab-drift` nightly `--check` | [V] |
| HL-003 | The deploy never needs Ansible Galaxy; collections are vendored and match their published checksums | M | CI `lint`: vendored-collections step | [V] |
| HL-004 | Disks holding data are never erased without explicit consent | M | preflight disk checks (simulated) | [V] |
| HL-005 | Nothing outside the host firewall's allow list is reachable from the LAN | M | `nft -c` render checks; host verify (listeners; no NodePort on private Services) | [V] |
| HL-006 | Private services are reachable only on the chosen private path (tailnet, WireGuard or none) | M | lab verify (private pool, no NodePort), firewall forward-chain guard | [V] |
| HL-007 | LAN services are served over HTTPS from an internal CA, HTTP redirects | S | lab verify | [V] |
| HL-008 | Namespaces using `tenant-baseline` refuse ingress from other namespaces | M | lab verify (network policy) | [V] |
| HL-009 | Namespaces using `egress-allowlist` reach only DNS and themselves | M | lab verify (egress) | [V] |
| HL-010 | No vendor account is needed to run, recover or stop the platform | M | exposure `none`/`wireguard` modes; mirrors; vendored code | [V] |
| HL-011 | With network boot on, a client that nobody touches boots its own disk; an installer starts only when chosen | M | CI `pxe` (BIOS and UEFI machines with a bootable disk) | [V] |

## Change control

| Id | Requirement | P | Proven by | Ev. |
|---|---|---|---|---|
| HL-020 | In signed-tag mode, only owner-signed tags are applied | M | Flux `verify` (mode Tag); not yet exercised in CI | [A] |
| HL-021 | Host drift is reported within 24 h | S | `homelab-drift.timer` | [V] |
| HL-022 | A failed k3s upgrade rolls back automatically and alerts | M | `upgrade.yml` rescue path; not yet exercised | [A] |
| HL-023 | A failed Helm upgrade rolls back automatically | S | `remediation.strategy: rollback` on every HelmRelease | [V] |
| HL-024 | No secret, placeholder or dev value reaches the host or Git | M | preflight production guard; gitleaks; Autonomy secret scan; check-sops | [V] |

## Recovery and alerting

| Id | Requirement | P | Proven by | Ev. |
|---|---|---|---|---|
| HL-030 | Every store is backed up: fast pool replicated hourly, host config daily, etcd every 6 h; all of these and every app volume off-site daily (when configured) | M | timers; heartbeat freshness checks; `tests/recovery`; off-site not yet run on hardware | [A] |
| HL-031 | A backup that stops for any reason stops the heartbeat within its freshness limit | M | `homelab-heartbeat` stamp checks | [V] |
| HL-032 | Restores are tested quarterly, automatically, with the result reported; a missing, partial or old replica fails | M | `homelab-restore-drill.timer`; `tests/recovery` (CI) | [V] |
| HL-033 | Total loss of the host is recovered on new hardware in under 4 h from off-site copies and owner-held keys | S | manual yearly drill (RUNBOOKS.md) | [A] |
| HL-034 | Failed services, SMART warnings, ZFS events, UPS events and Flux errors reach the owner | M | OnFailure units, smartd, ZED, NUT, Flux Alert (lab: Flux Alert only) | [V] |
| HL-035 | A hung kernel reboots itself; power returns the box to on | S | hardware watchdog, BMC policy (hardware run pending) | [A] |
| HL-037 | Turning a feature off never deletes its data | M | CI manifests check; lab `verify` (telemetry off and on) | [V] |
| HL-038 | A nearly full pool or a telemetry sink that is down is reported | S | `homelab-heartbeat` checks, `homelab-selfcheck.timer` (hardware run pending) | [A] |
| HL-039 | The backup shelf loses power only after its pool is exported; a failed backup is reported | M | `proxmox/tests/shelf.sh` (CI, stub TrueNAS and PDU); on hardware with test data | [A] |
| HL-055 | An unattended install starts only on a machine armed for that one boot, and erases only the disk named by its serial number | M | CI `pxe` (armed machine), `proxmox/tests/rebuild.sh`, `proxmox/tests/worker.sh`, `proxmox/tests/pbs.sh` | [V] |
| HL-056 | No disk or controller is given to two VMs, and the k3s step never replaces a VM or disk; every refusal comes before the first change | M | `proxmox/tests/k3s.sh` (CI, stub node) | [V] |
| HL-057 | `worker.sh off` switches a physical worker off only when it is empty, and only its named disk can be erased | M | `proxmox/tests/worker.sh` (CI, stub machine) | [V] |
| HL-059 | A datastore is made only on disks that are named and empty; installing the backup server again leaves its datastore as it was | M | `proxmox/tests/pbs.sh` (CI, stubs); CI `pbs-install` (real installer in a VM) | [V] |
| HL-058 | A physical worker without its cluster for 10 minutes shuts down, unless it is on hold; the server removes only on-demand workers that are away | M | `proxmox/tests/worker.sh` (CI, stubs) | [V] |
| HL-060 | A deploy from an orchestrator puts host and Flux at the same commit, is recorded only after an independent check, and changes nothing when nothing changed | M | `tests/collection/run.sh` (CI, stand-ins for k3s, ZFS and `./deploy`); real deploy in a VM | [V] |
| HL-061 | On an installed machine no deploy from an orchestrator makes, imports or erases a pool, and a network boot server never becomes a k3s server | M | `tests/collection/run.sh` (CI) | [V] |
| HL-062 | A standby network boot server answers only while the main one does not, and holds only files that match the main server's checksums | M | `tests/pxe/standby.sh` (CI `pxe-standby`: real systemd, dnsmasq, nginx, and a machine that boots) | [V] |
| HL-036 | k3s crash loops stop after the configured limit and alert | S | systemd start limits on k3s | [V] |

## Telemetry ingest

The ingest contract has its own clause ids (TI-xxx) in
[contracts/telemetry-ingest.md](contracts/telemetry-ingest.md), each proven by the conformance suite
or the lab checks named there.

| Id | Requirement | P | Proven by | Ev. |
|---|---|---|---|---|
| HL-050 | The sink runs only when enabled, with one generated token per named site and no secret in Git | M | preflight site check; gitops role token files (mode 0600); gitleaks | [V] |
| HL-051 | The sink answers only through the private exposure path chosen for the host | M | lab `verify` (private-pool address); host `verify` summary | [V] |
| HL-052 | A source that stops reporting raises one alert to ntfy, not inside its offline window, keeps it for `homelab_telemetry_watch_for`, and resolves when data returns | M | `tests/alerts` (CI); lab `verify` (stale source) | [V] |
| HL-053 | Grafana shows the store through a provisioned datasource and dashboard, needs a login, and is served only on the LAN Gateway or inside the cluster | M | lab `verify` (Grafana check); CI manifests render | [V] |
| HL-054 | A site's token reads and writes only that site's data | M | lab `verify` (isolation check) | [V] |

## Owner attention (Autonomy NFR-020)

| Id | Requirement | P | Proven by | Ev. |
|---|---|---|---|---|
| HL-040 | Alerts per week are countable and stay under 20 in normal operation | S | ntfy topic history; to be reported by the telemetry module | [Q] |
