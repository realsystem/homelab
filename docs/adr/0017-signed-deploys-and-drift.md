# 0017: Signed deploys and drift reporting

Status: accepted · 2026-12-09
Relates to: Autonomy observability doc §6 ("PR → CI → owner signs → cells pull"; config hash and drift)

## Context
Flux applies whatever lands on the tracked branch. Anyone who can push or merge on GitHub
therefore controls this server. Changes made by hand on the host or in the cluster went
unnoticed.

## Decision
- **`homelab_repo_mode: signed-tag`** (opt-in, needs your OpenPGP public key once): Flux follows
  the highest `vX.Y.Z` tag and verifies its OpenPGP signature before applying anything
  (`GitRepository.spec.verify`, mode `Tag`). Merging a PR changes nothing on the box until you
  sign and push a tag from your own machine. `branch` mode stays the default until the key exists.
- **Host drift**: a nightly read-only run of `drift.yml` with `--check --diff` (packages,
  settings, UPS, firewall, backup and alert units). Any difference or failed check goes to ntfy;
  the log is in `/var/log/homelab/drift.log`. A checkout pulled but not deployed also shows up.
- **Cluster drift**: Flux Kustomizations re-apply on every interval; HelmReleases report drift
  (`driftDetection: warn`). `warn`, not `enabled`, because several charts' controllers patch
  their own webhook certificates at runtime and correcting that breaks them.
- **What is deployed**: `/var/lib/homelab/deployed.json` (commit, versions, modes) is written
  each deploy, shown in the heartbeat message and copied into every backup.

## Consequences
In signed-tag mode a GitHub compromise cannot change the server. Losing your signing key means
re-running the deploy with a new public key.

## Revisit when
GitHub supports signed merge commits made with your own key, or a second person deploys.
