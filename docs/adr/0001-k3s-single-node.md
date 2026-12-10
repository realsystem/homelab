# 0001: k3s on Ubuntu 26.04, single node, embedded etcd

Status: accepted (revised in design review)

## Context
One bare-metal server now. A second machine may join later. The cluster must be
easy to operate by one person and reproducible from Git.

## Decision
k3s on Ubuntu Server 26.04 LTS with embedded etcd (`cluster-init`), servicelb and
bundled Traefik disabled, flannel with the built-in NetworkPolicy controller.
A second machine joins as an **agent** (worker), not as a second server.

## Reasons
- Small footprint, single binary, good fit for one node.
- Embedded etcd gives k3s's built-in scheduled snapshots (`etcd-snapshot-*`),
  which we write to the bulk pool. The default SQLite datastore has no such
  feature.
- Earlier draft said etcd was chosen "so a second server can join". That was
  wrong: two etcd members need both up (quorum of 2), so a second server
  *lowers* availability. HA needs three servers. Agents join with any datastore.

## Alternatives
- Talos: immutable and clean, but harder to debug as a first bare-metal cluster.
- kubeadm: more moving parts with no benefit on one node.
- SQLite datastore: lighter, but no built-in snapshots.

## Consequences
Single node means no HA. Recovery relies on backups (DESIGN section 5,
RUNBOOKS.md). Going HA later means three servers, not two.

## Revisit when
Three or more machines that should share workloads (HA needs three servers), or k3s operational cost exceeding the benefit of the platform layers.

## Revision history
- 2026-12-08: decision text edited in place during the design review, before the
  supersede-only rule (ADR 0021) existed. From now on, changes come as a new ADR.
