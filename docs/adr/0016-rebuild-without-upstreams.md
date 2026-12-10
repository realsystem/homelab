# 0016: Rebuild without upstreams: vendored collections, git mirrors, registry cache

Status: accepted · 2026-12-09
Relates to: Autonomy P1 (owner sovereignty), Autonomy observability doc §5 ("local mirror on hub")

## Context
On 2026-12-09 a deploy step failed because Ansible Galaxy's API answered in a way
`ansible-galaxy` could not read. A rebuild after hardware loss would have stopped there.
The deploy also depends on GitHub (the repo, Flux's source) and Docker Hub (images, with
rate limits). Autonomy's owner-sovereignty principle (P1) says no vendor account or service
may be required to start or recover.

## Decision
- **Ansible collections are vendored** in `ansible/collections/` and `ansible.cfg` reads only
  that path. `./deploy` installs only `ansible-core` and `git` from the Ubuntu archive.
  CI checks the vendored versions match `ansible/requirements.yml` and that every file Ansible
  executes (`plugins/`, `roles/`, `meta/`, `playbooks/`) matches the collection's own checksums.
- **Git mirrors**: bare mirrors of this repo (always) and any listed repos in
  `/bulk/mirror`, refreshed hourly, included in the off-site backup. A rebuild can clone from
  there when GitHub is unreachable.
- **Registry cache** (optional, `homelab_registry_cache_enabled`): an in-cluster pull-through
  cache for Docker Hub at a fixed service address. containerd is pointed at it only after it is
  Ready, and falls back to Docker Hub whenever it does not answer.

## Consequences
- About 21 MB of third-party code in the repo; collection updates need a refresh step (CLAUDE.md).
- Flux still reads GitHub during normal operation. Serving Flux from the local mirror needs an
  in-cluster git server; not done (see Revisit).

## Revisit when
A GitHub outage longer than a day affects operations (then serve Flux from the mirror), or
the vendored collections become a maintenance burden.
