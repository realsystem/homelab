# 0036: VMs and workers run on demand

Status: proposed

Adds to 0025, 0034 and 0035.

## Context

The Proxmox node is not always on, and when it is, often only one of its VMs is needed. A physical worker is useless
without its k3s server: started alone, or left alone when the node goes off at night, it would run for nothing until
somebody notices. And a worker that was switched off by its BMC stayed in the cluster as `NotReady`.

## Decision

- **VMs:** `onboot` in the inventory and `TRUENAS_ONBOOT` say whether a VM starts with the node. Default stays on; a node used
  on demand sets both off, and something else starts the VMs: a person, or Home Assistant through the Proxmox API with a login
  that may only see and switch these VMs. The scripts start a VM themselves when a step needs it. A shutdown of the
  node still stops running VMs cleanly, in order.
- **Worker:** `homelab-worker-guard` on the machine asks the cluster with the node's own login whether it is a `Ready` member.
  After 10 minutes without a yes it powers the machine off, after a start and at any later time. It warns on the screen and to
  everybody logged in; `hold` stops it until the next start. It is installed after the first successful join, so
  a machine that never joined stays on for debugging.
- **Server:** `homelab-worker-reaper` removes a node with the label `homelab.io/on-demand=true` after 3 minutes away. Any way of
  switching a worker off then leaves a complete cluster. Other nodes are never touched.

## Alternatives

- *Let Home Assistant or the scripts switch the worker off*: does not work when they are the part that is down.
- *Only check once after the start*: the nightly shutdown of the node would still leave the worker on.
- *A pod or a CronJob for the cleaner*: needs an image and API rights; the server has both the client and the login.

## Consequences

- A k3s server that is down for 10 minutes, for example in a long upgrade, switches the workers off. Use `hold` before.
- Whatever needs TrueNAS, such as the backup shelf's timer, needs somebody to start its VM first.
- A worker that really fails disappears from the cluster after 3 minutes instead of staying as `NotReady`.

## Revisit when

- Something important runs on a worker, or has to run while the server is down.
- The node is always on again.
