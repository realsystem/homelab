# 0009: Ready-made test tooling

Status: proposed

## Decision
- `ansible-lint`, `yamllint`, syntax-check and check mode for Ansible.
- `kustomize build`, `kubeconform`, `flux-local`, `kube-linter` for manifests.
- `vmalert-tool unittest` for the stale-source and EXPECTED_OFFLINE rules.
- Chainsaw (declarative Kubernetes e2e) on k3d for backfill, outage/replay,
  backup/restore; Hurl for HTTP and auth assertions.
- gitleaks, plus a CI check that fails on plaintext Secrets or dev defaults.
- Host layer: verified on the real machine first; a throwaway Ubuntu 26.04 VM
  with loopback-file disks in CI later, if the runner exposes KVM.

## Reasons
Each acceptance test in the requirements maps to an existing declarative tool,
so no test harness code is written by hand.

## Consequences
ZFS, NVMe boot and the real firewall are not provable in containers. Tests
that need them are marked accordingly until the VM suite exists.

## Revisit when
A ready-made tool replacing one of the CI shell steps, or the host-layer VM test becoming possible.
