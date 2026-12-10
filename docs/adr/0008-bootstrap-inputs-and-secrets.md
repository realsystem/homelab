# 0008: First-run inputs; bring-your-own age key

Status: accepted (revised in design review)
Relates to: 0004, 0011

## Context
The deploy must run unattended, and secrets must never be committed in plaintext.
The first draft generated the age key on the server and asked the owner to copy
it off afterwards. If the NVMe died before that, every SOPS secret in Git became
unreadable.

## Decision
- The **age key is generated on another machine** and brought in on the first run:
  `sudo HOMELAB_AGE_KEY_FILE=/path/to/age.key ./deploy`. It is installed root-only
  at `/etc/homelab/age.key`. The deploy never generates one.
- Preflight validates the key and refuses to replace an installed key with a
  different one.
- Tailscale credentials (only in `tailscale` mode) come from environment
  variables on the first run and are stored root-only under `/etc/homelab/secrets/`.
- Host-generated secrets (WireGuard private key, later ingest tokens) are created
  once and never rotated by re-runs.
- `/etc/homelab` is copied daily to the bulk pool (`homelab-host-backup`).

## Consequences
A copy of the age key exists off the box from day one. Losing both the other
machine's copy and this box means re-creating all SOPS secrets.

## Revisit when
A hardware key (YubiKey) for age, or a second operator.
