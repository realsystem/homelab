# 0007: Ansible for host and bootstrap, one POSIX shim, no custom tools

Status: proposed

## Context
After a manual Ubuntu install, one command must produce the whole platform. The
owner wants to avoid shell scripts and home-made Python tools.

## Decision
- Ansible (`ansible-core`, local connection) owns the host and the bootstrap.
- Native modules for ZFS (`community.general.zpool`, `zfs`), partitioning
  (`parted`), Kubernetes objects (`kubernetes.core`), and the official
  `k3s-io/k3s-ansible` collection for k3s.
- `deploy` is a ~15-line POSIX shim that installs Ansible and calls a playbook.
  It is the only shell script allowed.
- Flux takes over inside the cluster after bootstrap.

## Reasons
- Idempotent by design; re-running is the repair and upgrade path.
- Check mode and linting come for free.
- Ready-made modules replace hand-written scripts for every step.

## Alternatives
- Pure cloud-init: good for first boot, poor for re-runs and verification.
- Terraform: no benefit for one local host.
- Nix or Talos: stronger immutability, bigger departure from the chosen
  Ubuntu base.

## Consequences
`community.general` must be 11.0.0 or newer for the `zpool` module. Pin
collection versions in `ansible/requirements.yml`.

## Revisit when
A second host managed by this repo, or Ansible run time above 30 minutes.
