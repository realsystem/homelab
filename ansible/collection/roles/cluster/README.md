# cluster

Deploys the k3s server: fetches the pinned commit, writes `/etc/homelab/instance.yml`, runs `./deploy check` and `./deploy site`
(`./deploy upgrade` before it when k3s gets a newer version), and checks the result.

```yaml
- hosts: homelab_cluster
  become: true
  roles:
    - role: realsystem.homelab.cluster
      homelab_deploy_version: "<full commit SHA>"
      homelab_deploy_instance:
        homelab_lan_enabled: true
        homelab_lan_pool: 192.0.2.240-192.0.2.249
        homelab_lan_gateway_ip: 192.0.2.240
      homelab_deploy_workers_v4: [192.0.2.11]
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
| `homelab_deploy_allow_first_install` | `false` | Allow the first installation. It makes the ZFS pools on empty disks |
| `homelab_deploy_age_key_file` | empty | Age key on the controller, copied only if the server has none |
| `homelab_deploy_workers_v4` | `[]` | Addresses of the workers, admitted by the firewall. `homelab_cluster_allow_v4` in the instance settings wins |
| `homelab_deploy_firewall_allow` | `[]` | More ports to open: `[{address, port, proto, service}]`. An entry taken out is closed again |

**When it deploys.** Nothing recorded yet, another version, other settings, a failed health check, or `homelab_deploy_force`.
Otherwise it only reads. The record is `/var/lib/realsystem/homelab.json`, written after the checks passed.

**What it never does.** Make, import or erase a pool on an installed machine; replace or print the age key; switch a machine
on or off; restart it; join or remove workers. A machine that is off is simply unreachable. Ubuntu's own unattended upgrades,
which `./deploy` configures, still restart the server at night when an update needs it.

**First installation.** Set `homelab_deploy_allow_first_install: true` and `homelab_deploy_age_key_file` once. A VM needs its two
virtual disks prepared first: `proxmox/rebuild/rebuild.sh k3s` does that ([REBUILD](../../../../docs/proxmox/REBUILD.md)).

**If it fails.** Before `./deploy site` starts, the earlier version and settings are put back. After that, fix the cause and run it
again. The deploy itself is the systemd unit `homelab-deploy` and survives a lost connection.

**What `verify` checks.** The commit on the host and in Flux; both pools `ONLINE`; k3s and the firewall running, dropping by default
and admitting the listed workers and ports; nodes Ready (on-demand workers may be away); Flux sources, Kustomizations and Helm
releases reconciled; the LAN gateway from a client.

**Ports.** SSH from private networks (`homelab_ssh_allow_v4`); TCP 6443, 7946, 10250 and UDP 7946, 8472 from workers; TCP 80 and 443 on
`homelab_lan_gateway_ip`; UDP 51820 in WireGuard mode; the network boot ports if it is on. This role owns the host firewall.
