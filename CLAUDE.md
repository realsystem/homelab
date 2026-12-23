# homelab

Software for a single-node bare-metal k3s home lab on Ubuntu 26.04: Ansible host layer, Flux
platform layers, and (next) a telemetry ingest module. This host is Autonomy's home-hub cell
(ADR 0020; `realsystem/autonomy` ADR-019). Overview: README.md, docs/DESIGN.md.

## Commands
- Lint (CI `lint`): `yamllint .`, `ansible-lint`, `for p in ansible/playbooks/*.yml; do ansible-playbook --syntax-check "$p"; done`,
  `shellcheck deploy lab/lab.sh ansible/roles/base/files/*`. ansible.cfg at the root points at the vendored collections.
- Lab (needs Docker; CI `e2e`): `lab/lab.sh up`, `lab/lab.sh verify`, `status`, `logs [k3s|flux|<app>]`, `down`, `reset`.
  Cannot run in a cloud session without Docker; CI runs it.
- Conformance (CI `conformance`): see `tests/conformance/README.md` (Hurl against any endpoint).
- Network boot (CI `pxe`): `sudo tests/pxe/run.sh` boots QEMU machines from the pxe role; no Docker needed.
- Host (on the server only): `sudo ./deploy check|site|status|upgrade|drift|restore-drill`.

## Architecture
- `deploy`: POSIX shim, installs ansible-core and git from apt, runs `ansible/playbooks/<verb>.yml`
  with `/etc/homelab/instance.yml` if present.
- `ansible/roles`: preflight, base, power, storage, network, cluster, gitops, protect, pxe, verify.
- `clusters/home/platform.yaml`: Flux layers; `${HOMELAB_*}` from the `homelab-vars` ConfigMap pick each layer's variant.
- `platform/<layer>/<variant>/`: layer contents; `platform/components/`: kustomize components apps include.
- `tests/e2e/`: lab fixtures (OCI source, no ZFS); `tests/conformance/`: ingest contract tests.
- `docs/`: DESIGN, AUTOMATION, CONFIG, RUNBOOKS, HARDWARE, REQUIREMENTS, contracts/, adr/.

## Conventions
- Branch + PR to `main`, squash-merge after green CI, subjects `feat:`, `fix:`, `docs:`, `ci:`, `lab:`.
- Decisions change only by a new ADR that supersedes the old one (ADR 0021). Each ADR needs a row in
  `docs/adr/README.md` and a `## Revisit when` section; CI checks both.
- Requirements in `docs/REQUIREMENTS.md` carry ids and the check that proves them; design claims carry
  evidence tags [V] [R] [D] [A] [Q].
- No hostnames, host IPs, site names or hardware names in `ansible/roles`, `ansible/playbooks`, `platform`
  (gitleaks rules). Instance values live in `/etc/homelab/instance.yml` on the host.
- Small shell utilities only where no ready tool exists (`homelab-ntfy`, `homelab-heartbeat`, `lab/lab.sh`).

## Gotchas
- Vendored collections: after bumping `ansible/requirements.yml`, refresh with
  `ansible-galaxy collection install -r ansible/requirements.yml -p ansible/collections --force`
  (needs Galaxy access). CI fails until versions match.
- HelmRelease drift detection is `warn`, not `enabled`: some charts patch their own webhooks at runtime.
- In the lab the layers read an OCIRepository; on the host, a GitRepository (or signed tags).
- Merges in this repo need the owner's explicit OK each time.

## Definition of done
- All CI jobs green: lint (incl. vendored collections), manifests, e2e (lab), conformance, docs, secrets.
- Docs updated: CONFIG for new variables, RUNBOOKS for new procedures, an ADR for new decisions,
  REQUIREMENTS for new guarantees, AUTOMATION section 12 for verification status.
