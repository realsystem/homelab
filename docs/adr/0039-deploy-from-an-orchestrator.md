# 0039: Deploy from an orchestrator, at one pinned commit

Status: proposed
Relates to: 0007, 0011, 0017, 0025, 0029

## Context

`./deploy` runs on the server, by hand. A home with several machines wants one place that says which version and which
settings each of them has, and that deploys and checks them all. Two things stood in the way. In `branch` mode Flux
follows a branch while the host stays at the commit somebody checked out, so the two layers drift apart with every
merge. And the same repository serves a second kind of machine, a network boot server, where a plain `./deploy` would
try to build a k3s server.

## Decision

- An Ansible collection, `realsystem.homelab` in `ansible/collection/`, **wraps** `./deploy` and reimplements nothing.
  Role `cluster` is for the k3s server, role `pxe_server` for a machine that only serves network boot.
- **One commit for everything.** The role checks out a full commit SHA in `/opt/realsystem/homelab` and sets the new
  `homelab_repo_mode: commit`: the deploy points Flux at exactly the commit it runs from (`GitRepository.spec.ref.commit`).
  A merge changes nothing until the orchestrator names the new commit. `signed-tag` may be used instead; then the
  highest signed tag must be that same commit, or the check at the end fails. `branch` is refused by the role and
  stays the default for `./deploy` by hand.
- **The settings come from the orchestrator.** It writes `/etc/homelab/instance.yml` whole. The first time, it stops if
  the file on the server has settings the orchestrator does not know.
- **Disks are out of reach.** On an installed machine a missing pool stops the run, because `./deploy site` would make
  a new one. The first installation needs an explicit switch. Consent to erase disks cannot be given through the role.
- **A boot server is marked.** `./deploy pxe-server` leaves `/etc/homelab/pxe-server-only` on a machine without k3s, and
  `site`, `check` and `upgrade` refuse such a machine, however they are started.
- The deploy runs as a transient systemd unit, so a lost connection does not cut it off. It runs only when the version,
  the settings or a failed health check call for it. A changed k3s version goes through `./deploy upgrade` first,
  which can roll back.
- Workers stay with `proxmox/rebuild/worker.sh`. The role only keeps them admitted: it stops when the new settings
  would shut one out.

## Alternatives

- *`ansible-pull` on each server*: nobody sees whether it worked, and secrets would need another way in.
- *Rewrite the roles to run over SSH*: two ways to deploy, both to be tested.
- *Flux at a branch, the host at a commit*: the present state, and the reason for this record.
- *Flux at a tag made for each deploy*: needs a push for every deploy, and tags can be moved.

## Consequences

- The pinned commit must stay reachable in the repository: pin commits on `main`, not on a branch that will be squashed.
- After taking over, changes by hand in `/etc/homelab/instance.yml` are overwritten at the next run.
- `proxmox/rebuild/rebuild.sh k3s` still makes the VM, its partitions, the TLS names and the NFS class. Running its
  deploy step on a server that an orchestrator manages puts Flux back on a branch until the next orchestrator run.

## Revisit when

- The orchestrator should also switch workers on and off or prepare disks.
- A second person deploys, or commits must be signed: then make `signed-tag` the only mode.
