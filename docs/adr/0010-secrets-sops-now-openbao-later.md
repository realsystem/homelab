# 0010: Secrets: SOPS with age now, OpenBao optional later, not HashiCorp Vault

Status: proposed
Relates to: 0004, 0008

## Context
A secrets server (Vault or its community fork OpenBao) was considered against
SOPS with age. Vault has been under the Business Source License since 2023 and
is owned by IBM; OpenBao is the MPL-2.0 Linux Foundation fork.

## Decision
- Core: SOPS with age, decrypted by Flux. No secrets server in the core.
- Optional module later: OpenBao with the External Secrets Operator syncing
  values into ordinary Kubernetes Secrets. Not HashiCorp Vault, because of the
  licence.

## Reasons
- A secrets server starts sealed. On one node, every reboot (including the
  patch reboots in the design) needs an unseal. Auto-unseal with a key held in
  a Kubernetes Secret puts the unlock key next to the vault, and cloud key
  services are excluded by the no-SaaS rule.
- Secrets management would have to be healthy before everything that needs
  secrets; SOPS has no such ordering problem.
- The current secret set is small and static. Dynamic credentials, an internal
  CA and audit are not needs yet.

## Consequences
Workloads read ordinary Kubernetes Secrets either way, so adopting OpenBao later
does not change them. Revisit with a second node, many services needing rotating
credentials, or an internal CA.

## Revisit when
More than 10 cells, dynamic credentials, or multiple operators (the same triggers as Autonomy ADR-013).
