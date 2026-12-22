# 0025: k3s runs in cloud-init VMs on Proxmox VE

Status: proposed

Supersedes, if accepted: the bare-metal part of 0001 and the "only one shell script" rule
of 0007. Everything else in both stands.

## Context
Two Supermicro X10 servers: one for compute, one for storage and core services. The owner
wants a hypervisor on the metal and k3s in VMs, keeping the existing deploy.

## Decision
- Proxmox VE on both machines; k3s in VMs cloned from an Ubuntu 26.04 cloud image.
- `./deploy`, the Ansible roles and Flux run unchanged inside the single server VM.
- Hypervisor work lives in `proxmox/`, including shell scripts around `qm`.
- Still exactly one server; other VMs join as agents.
- The fast pool is a dedicated virtual disk; the bulk disks are passed through.

## Reasons
VMs can be rebuilt and backed up, and the host can carry other workloads. The deploy
already assumes only an Ubuntu machine, so little has to change.

## Alternatives
- Stay on bare metal: simpler, fewer layers to patch, direct SMART and watchdog.
- Terraform for VMs: adds state and an API token for a handful of VMs.
- Three k3s servers on two hosts: losing the host with two of them loses quorum.

## Consequences
One more layer to patch and monitor. No added availability. NVMe health is visible only on
the host. ZFS volumes exist only on the server VM.

## Revisit when
A third physical machine (real HA with three servers), or the hypervisor causing more
downtime than it saves.
