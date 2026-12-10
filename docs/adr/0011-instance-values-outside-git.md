# 0011: Instance values live on the host, outside Git

Status: accepted

## Context
Flux reads this repository anonymously, so it is public. Instance details (LAN
ranges, WireGuard peers, watchdog URLs with tokens) would become public if
committed. Splitting into a public core repo and a private instance repo is the
other option.

## Decision
- Instance values go in `/etc/homelab/instance.yml` on the server (root-only).
  `./deploy` loads it automatically as extra vars. Template:
  `docs/instance.example.yml`.
- The repo holds only generic defaults plus the instance's *choice of layers*
  (`clusters/<name>/`), which contains no addresses.
- Values Flux needs reach it through the `homelab-vars` ConfigMap the bootstrap
  writes; mode choices select platform paths by substitution.
- The file is included in the daily host backup to the bulk pool.
- CI fails on literal IPv4 host addresses outside `docs/`, `examples/` and `tests/`.

## Alternatives
Private instance repo with a Flux deploy key: cleaner GitOps history for instance
changes, more moving parts. Revisit if instance config grows beyond a few values.

## Consequences
Instance values are not versioned in Git. Keep a copy of `instance.yml` with the
age key on your other machine.

## Revisit when
Instance values growing beyond a few dozen lines, or a second instance; then a private instance repo with a Flux deploy key.
