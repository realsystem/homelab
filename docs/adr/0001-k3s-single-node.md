# 0001: k3s on Ubuntu 26.04, single node, embedded etcd

Status: proposed

## Context
One bare-metal server now, a second machine (Lenovo M720s) possibly later. The
cluster must be easy to operate by one person and reproducible from Git.

## Decision
k3s on Ubuntu Server 26.04 LTS, started with `--cluster-init` (embedded etcd).
`servicelb` and bundled Traefik disabled. Flannel with the built-in
NetworkPolicy controller.

## Reasons
- Small footprint, single binary, good fit for one node.
- Starting on SQLite makes adding nodes later awkward; embedded etcd from day
  one keeps a second node possible.
- Ubuntu is the owner's choice; ZFS ships with the kernel.

## Alternatives
- Talos: immutable and clean, but harder to debug as a first bare-metal
  cluster and no SSH. Revisit if the host layer becomes a burden.
- kubeadm: more moving parts with no benefit on one node.

## Consequences
Single node means no HA. Recovery relies on backups (DESIGN section 5).
