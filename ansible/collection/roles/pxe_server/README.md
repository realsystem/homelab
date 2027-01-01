# pxe_server

Deploys only the network boot server ([RUNBOOKS](../../../../docs/RUNBOOKS.md#network-boot-install-another-machine)) on a machine that is
not the k3s server. The only thing it runs is `./deploy pxe-server`. It refuses a machine with k3s, and marks this one so that
`./deploy site` and the role `cluster` refuse it.

```yaml
- hosts: homelab_boot_server
  become: true
  roles:
    - role: realsystem.homelab.pxe_server
      homelab_deploy_version: "<full commit SHA>"
      homelab_deploy_instance:
        homelab_pxe_ubuntu_enabled: true
```

| Variable | Default | Meaning |
|---|---|---|
| `homelab_deploy_version` | required | Full commit SHA on `main` |
| `homelab_deploy_instance` | required | Content of `/etc/homelab/instance.yml`, the variables of [CONFIG](../../../../docs/CONFIG.md). without the secret ones |
| `homelab_deploy_instance_secrets` | `{}` | The secret ones: `homelab_offsite_password`, `homelab_registry_configs`. Never shown |
| `homelab_deploy_allow_unpinned` | `false` | Accept a branch name as the version; it is resolved to a commit at each run |
| `homelab_deploy_repo_url` | this repository | https URL, public: Flux reads it too |
| `homelab_deploy_checkout_dir` | `/opt/realsystem/homelab` | Root-owned checkout. Local changes in it stop the run |
| `homelab_deploy_force` | `false` | Run `./deploy` even if nothing calls for it |
| `homelab_deploy_allow_removals` | `false` | Accept that hand-made settings are dropped, or that a worker is no longer admitted |
| `homelab_deploy_timeout` | `5400` | Seconds one run of `./deploy` may take |
| `homelab_deploy_verify_timeout` | `600` | Seconds each check waits for the service to become healthy |
| `homelab_deploy_verify_client` | `localhost` | Host from which the service is tried as a client. Empty = skip |

**Ports**: UDP 67, 69 and 4011, TCP `homelab_pxe_http_port` (8069). This role does **not** touch the firewall. Whoever owns it must open
them by interface: a client asks on UDP 67 before it has an address.

**What `verify` checks.** The commit; the mark; the service; the UDP ports; the boot menu, on the machine and from a client.
