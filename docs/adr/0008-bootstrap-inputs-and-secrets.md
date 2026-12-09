# 0008: First-run inputs via environment, generated secrets created once

Status: proposed
Relates to: 0004

## Context
The deploy must run unattended and require nothing prepared on another machine,
while secrets still must never be committed in plaintext.

## Decision
- Credentials only a human can create (Tailscale auth key, operator OAuth
  client) are passed as environment variables on the first run and stored
  root-only under `/etc/homelab/`.
- Everything else (ingest tokens, Grafana admin, Mosquitto passwords, the age
  keypair) is generated on first run and created only if absent.
- Preflight fails before any change if a required input is missing.
- Later secrets are committed encrypted with SOPS using the printed age
  public key.
- The age private key and an encrypted secrets export must be copied off the
  box by the owner. The summary says so.

## Reasons
No laptop-side preparation, no prompts mid-run, no rotation on re-run.

## Consequences
The first-run secrets exist only on the box and in its backups until the owner
copies them off. Documented as a required follow-up.
