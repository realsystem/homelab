# homelab

Software for a single-node bare-metal k3s home lab on Ubuntu 26.04: Ansible host layer, Flux
platform layers with a telemetry ingest sink, and an optional layer to run it in a Proxmox VM. This host is Autonomy's home-hub cell
(ADR 0020; `realsystem/autonomy` ADR-019). Overview: README.md, docs/DESIGN.md.

## Commands
- Lint (CI `lint`): `yamllint .`, `ansible-lint`, `for p in ansible/playbooks/*.yml; do ansible-playbook --syntax-check "$p"; done`,
  `shellcheck -x` on the files the CI `lint` job lists, `proxmox/tests/run.sh`, `proxmox/tests/shelf.sh`, `proxmox/tests/truenas.sh`, `proxmox/tests/rebuild.sh`, `proxmox/tests/k3s.sh`, `proxmox/tests/worker.sh`, `proxmox/tests/pbs.sh`. CI has shellcheck
  0.9; newer versions flag other things. ansible.cfg at the root points at the vendored collections.
- Lab (needs Docker; CI `e2e`): `lab/lab.sh up`, `lab/lab.sh verify`, `status`, `logs [k3s|flux|<app>]`, `down`, `reset`.
  Cannot run in a cloud session without Docker; CI runs it.
- Conformance (CI `conformance`): see `tests/conformance/README.md` (Hurl against any endpoint).
- Network boot (CI `pxe`): `sudo tests/pxe/run.sh` boots QEMU machines from the pxe role; no Docker needed.
- Collection (CI `collection`): `cd ansible/collection && ansible-lint`, `tests/collection/run.sh` (needs Docker).
- Backup server (CI `pbs-install`, only when its files change): `tests/pxe/pbs-install.sh` installs the real ISO in a VM. It changes the machine it runs on; leave it to CI.
- Host (on the server only): `sudo ./deploy check|site|status|upgrade|drift|restore-drill`.

## Architecture
- `deploy`: POSIX shim, installs ansible-core and git from apt, runs `ansible/playbooks/<verb>.yml`
  with `/etc/homelab/instance.yml` if present.
- `ansible/roles`: preflight, base, power, storage, network, cluster, gitops, protect, pxe, verify.
- `ansible/collection/`: collection `realsystem.homelab`, wraps `./deploy` for an orchestrator (ADR 0039). Not to be confused with
  the vendored `ansible/collections/`. Its variables all start with `homelab_deploy_`.
- `clusters/home/platform.yaml`: Flux layers; `${HOMELAB_*}` from the `homelab-vars` ConfigMap pick each layer's variant.
- `platform/<layer>/<variant>/`: layer contents; `platform/components/`: kustomize components apps include.
- `tests/e2e/`: lab fixtures (OCI source, no ZFS); `tests/conformance/`: ingest contract tests.
- `proxmox/`: scripts and playbooks that build VMs on Proxmox VE and run `./deploy` inside (ADR 0025,
  proposed; on real Proxmox: `host/00`, `10`, `20`, `truenas/`, `rebuild/`, and one server VM; no workers, NFS or migration). Docs in `docs/proxmox/`. Physical workers: `rebuild/worker.sh` (ADR 0035). Backup server: `rebuild/pbs.sh`, `pbs/server.sh` (ADR 0037; not yet on hardware).
- `docs/`: DESIGN, AUTOMATION, CONFIG, RUNBOOKS, HARDWARE, REQUIREMENTS, contracts/, adr/, proxmox/.

## Conventions
- Branch + PR to `main`, squash-merge after green CI, subjects `feat:`, `fix:`, `docs:`, `ci:`, `lab:`.
- Decisions change only by a new ADR that supersedes the old one (ADR 0021). Each ADR needs a row in
  `docs/adr/README.md` and a `## Revisit when` section; CI checks both.
- Requirements in `docs/REQUIREMENTS.md` carry ids and the check that proves them; design claims carry
  evidence tags [V] [R] [D] [A] [Q].
- No hostnames, host IPs, site names or hardware names in `ansible/roles`, `ansible/playbooks`, `platform`
  or `ansible/collection` (gitleaks rules; the collection may name its namespace and use 192.0.2.0/24). Instance values live in `/etc/homelab/instance.yml` on the host.
- Small shell utilities only where no ready tool exists (`homelab-ntfy`, `homelab-heartbeat`, `lab/lab.sh`, `proxmox/`).

## Gotchas
- Vendored collections: after bumping `ansible/requirements.yml`, refresh with
  `ansible-galaxy collection install -r ansible/requirements.yml -p ansible/collections --force`
  (needs Galaxy access), then `find ansible/collections -name '*.lock' -delete`: their developers' lock files are never
  used here and only raise security alerts. CI fails until both are done.
- HelmRelease drift detection is `warn`, not `enabled`: some charts patch their own webhooks at runtime.
- In the lab the layers read an OCIRepository; on the host, a GitRepository (or signed tags).
- Merges in this repo need the owner's explicit OK each time.

## Definition of done
- All CI jobs green: lint (incl. vendored collections), manifests, e2e (lab), conformance, docs, secrets.
- Docs updated: CONFIG for new variables, RUNBOOKS for new procedures, an ADR for new decisions,
  REQUIREMENTS for new guarantees, AUTOMATION section 12 for verification status.
