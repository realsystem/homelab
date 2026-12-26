# 0035: A physical machine as k3s worker, on demand

Status: proposed

Adds to 0025 (workers) and 0033 (unattended installs). 0001 stands: exactly one server.

## Context

The k3s server is a VM. A second machine is only needed now and then, so it should be off most of the time, and it
should come from nothing without questions, like the Proxmox node. A node that is off is `NotReady`: health checks
and every DaemonSet then report a problem that is none.

## Decision

- The machine is listed under `machines` in the inventory, with the MAC address it boots with and the serial number
  of its system disk. `proxmox/rebuild/worker.sh` installs, joins and switches it.
- **Install:** the boot server offers Ubuntu's own installer (subiquity autoinstall) to a machine armed for one boot, as
  in 0033. The installer chooses the disk by a pattern, so a check runs before it: exactly one disk has the serial
  number, or nothing is written. Login only with the SSH key.
- **Firewall:** the server admits the workers of the inventory (`homelab_cluster_allow_v4`, derived by `deploy.yml`).
- **On demand:** off means drained, removed from the cluster, then powered off. The cluster is complete without it, and
  checks need no exception. The machine registers again when it starts, with labels and taints from its own configuration.
- It is tainted. Volumes of `fast` and `bulk` exist only on the server, so a pod must ask for this node.

## Alternatives

- *Keep the node and ignore it while it is off*: every check, alert and Flux health check needs an exception, and a
  worker that really failed looks the same.
- *Proxmox on the machine, the worker in a VM*: one more system to maintain for one VM.
- *A ready-made image written to the disk*: faster, but drivers, boot mode and partitions are then ours to handle.
- *Wake and sleep it automatically with load (cluster autoscaler)*: more parts, for a machine used a few times a month.

## Consequences

- The user data on the boot server holds the SSH public key and the hash of a random password; it is there for one download.
- Pods without a controller, and data in `emptyDir`, on the worker are lost at `off`. A pod without a controller stops `off`.
- The worker has no host firewall of its own. SSH takes keys only, and the kubelet asks for authentication.
- A power cut while it is on leaves a `NotReady` node, and checks report it, until `worker.sh on` or `off`.

## Revisit when

- Pods should start the machine by themselves.
- The worker gets data disks.
