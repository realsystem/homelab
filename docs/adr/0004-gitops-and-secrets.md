# 0004: Flux for GitOps, SOPS with age for secrets

Status: proposed

## Decision
Flux reconciles `platform/` and `clusters/home/` from this repo. Secrets are
committed only as SOPS-encrypted files (age keys). The age private key lives
off-repo and is backed up separately.

## Reasons
- Flux is light on one node and has native SOPS decryption.
- Secrets never appear in plaintext in Git, which lets the repo stay public.
- A production guard in CI refuses plaintext Secrets and known dev/default
  values; gitleaks runs on every PR.

## Alternatives
Argo CD (heavier UI and footprint), Helmfile with no controller (no drift
correction).

## Consequences
Losing the age key means re-creating all secrets. Document key backup in the
runbooks.

See also: 0008 for how first-run secrets and the age key are bootstrapped.

## Revisit when
More than one operator, or secrets that must rotate automatically.
