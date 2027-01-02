# realsystem.homelab

Ansible collection that deploys this repository to a machine over SSH, at a pinned commit ([ADR 0039](../../docs/adr/0039-deploy-from-an-orchestrator.md)).
It runs the repository's own `./deploy` and then checks the result by itself.

| Role | For |
|---|---|
| [cluster](roles/cluster/README.md) | the k3s server: host, ZFS, k3s, Flux |
| [pxe_server](roles/pxe_server/README.md) | a machine that only serves network boot |
| [pxe_standby](roles/pxe_standby/README.md) | a second machine that takes over network boot while that one is away |
| [backup](roles/backup/README.md) | encrypted backups of settings, from machines, switches and SNMP devices; entry points of its own |

```sh
ansible-galaxy collection install "git+https://github.com/realsystem/homelab.git#/ansible/collection/,<commit>"
```

Use the same commit for the collection and for `homelab_deploy_version`. Example: [ansible/examples](../examples/deploy.yml).
Needs ansible-core 2.17 or newer; the servers need Ubuntu 26.04. Set `become: true` in the play.

Each role has three entry points:

| `tasks_from` | Does |
|---|---|
| (none) | `validate`, then deploys if needed, then `verify` |
| `validate` | checks input and machine; read-only, needs no checkout |
| `verify` | checks that the service works; read-only |
