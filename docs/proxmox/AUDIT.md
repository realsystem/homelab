# Compatibility and assumption audit

Audited commit `aa76686` of this repository.

## The repository differs from the brief

The brief expects K3s install and post-bootstrap **shell scripts**. There are none: the
host is built by **Ansible** (`./deploy`, a small POSIX shim, is the only script;
ADR 0007) and the cluster layers by **Flux**. `./deploy` runs on the machine it builds,
so it runs unchanged inside the server VM.

The existing server is described as deployed and holding data. Read
[MIGRATION](MIGRATION.md) before doing anything to it.

## Assumptions about the cluster (taken from the code)

| Item | Value | Where |
|---|---|---|
| k3s version | `v1.36.7+k3s1` | `ansible/inventory/group_vars/all/homelab.yml` |
| Datastore | embedded etcd (`cluster-init: true`), snapshots every 6 h to `bulk` | `k3s-config.yaml.j2` |
| Secrets encryption | on | `k3s-config.yaml.j2` |
| CNI | flannel (VXLAN) with the built-in NetworkPolicy controller | ADR 0001 |
| Ingress | bundled Traefik disabled; Envoy Gateway only with `homelab_lan_enabled` | `platform/gateway` |
| Load balancer | servicelb disabled; MetalLB L2 (LAN and WireGuard pools) | `platform/metallb` |
| API VIP | **none**. No kube-vip anywhere; agents use the server address | |
| Volumes | OpenEBS ZFS LocalPV: `fast` (default), `bulk`; local-storage disabled | `platform/storage-classes` |
| Topology | exactly one server; more machines join as agents | ADR 0001 |

## Bare-metal assumptions

| Area | Finding | In a VM |
|---|---|---|
| NIC names | No physical interface is named. `cni0`, `flannel.1`, `tailscale0`, `wg0` only | No change |
| Node IP / name | default-route IPv4; hostname | Static address from cloud-init on the first NIC. Keep the old hostname when migrating |
| Swap | `base` turns it off | No change |
| sysctl | `base` sets forwarding, inotify, swappiness | `guest-prep.yml` adds `br_netfilter` and bridge sysctl |
| Firewall | nftables table `inet homelab`, default drop. 6443 from loopback, pods, tailnet only | Server unchanged. **Workers are blocked** until patch 0001 |
| `/etc/hosts`, DNS | Not managed by the repo | `guest-prep.yml` adds node names, also to the cloud-init template |
| TLS SANs | k3s-io role adds the node IP | Extra names via a `config.yaml.d` drop-in (`tls-san+`) |
| containerd / cgroups | k3s defaults; kubelet drop-in reserves memory incl. 8 GiB ZFS ARC | No change; size the VM with that in mind |
| Disks by id | `bulk` disks auto-selected: rotational, >= 1000 GiB, only if the pool is absent | Existing pool is imported, never recreated |
| Fast pool | needs free space on the boot disk or a `homelab-fast` partition | Second virtual disk, pre-labelled: **no role change** |
| Watchdog | `iTCO_wdt` | virtual `i6300esb` through `base_watchdog_modules` |
| IPMI | BMC power policy set by `base` | No `/dev/ipmi0` in a VM; `host/10-host-prep.sh` does it |
| UPS | NUT in `power` role | Cable is on the Proxmox host: keep disabled in the VM |
| SMART | `smartd` on all disks | Unit has `ConditionVirtualization=no`: drop-in needed with a passed-through controller. Virtual disks have no SMART |
| Time, outbound access | preflight requires NTP sync and reachability | Cloud image provides both if DNS and gateway are right |
| Admin user | `SUDO_USER`; SSH hardened only if keys exist | cloud-init user; assumes its default passwordless sudo |

## File-by-file matrix

Status: **Unchanged**, **Shim** (works because something outside the file prepares the
VM), **Review** (check by hand), **Patch** (change proposed, not applied).

| File | Status | Exact change or note |
|---|---|---|
| `deploy` | Unchanged | run inside the server VM by `deploy.yml` |
| `ansible.cfg` | Unchanged | `host_key_checking=False` there; `orchestrate.sh` turns checking back on |
| `ansible/inventory/hosts.yml`, `host_vars/home/vars.yml` | Unchanged | `home` stays the inventory alias; the node name is the VM hostname |
| `ansible/inventory/group_vars/all/homelab.yml` | Patch 0001 | only with workers |
| `ansible/requirements.yml` | Unchanged | |
| `ansible/playbooks/site.yml`, `check.yml`, `status.yml`, `drift.yml` | Unchanged | |
| `ansible/playbooks/upgrade.yml` | Review | upgrades the server only; run `orchestrate.sh agents` after |
| `ansible/playbooks/restore-drill.yml` | Review | should fail on the replica check until the first hourly replication |
| `roles/preflight/tasks/main.yml`, `defaults` | Unchanged | needs >= 30000 MB RAM: the server VM gets 49152 |
| `roles/preflight/tasks/disks.yml` | Shim | finds the `homelab-fast` partition made by `guest-prep.yml` |
| `roles/base/tasks/main.yml` | Shim | instance override `base_watchdog_modules: [i6300esb]` |
| `roles/base/defaults`, `handlers`, `files/*` | Unchanged | |
| `roles/power/*` | Shim | `homelab_ups_enabled: false` (the default) |
| `roles/storage/tasks`, `defaults`, `templates/sanoid.conf.j2` | Shim | pre-made partition; existing `bulk` imported before the run |
| `roles/network/tasks/*`, `defaults`, `handlers` | Unchanged | |
| `roles/network/templates/nftables.conf.j2` | Patch 0001 | admit agents; renders identically when the list is empty |
| `roles/network/templates/wireguard.netplan.yaml.j2` | Review | unchanged; move the router's port forward to the VM address |
| `roles/cluster/tasks/*`, `templates/*`, `defaults`, `handlers` | Unchanged | TLS SANs come from the drop-in |
| `roles/gitops/*` | Unchanged | telemetry tokens live in `/etc/homelab/secrets`: restore them when migrating |
| `roles/protect/*` | Unchanged | replica and host backup paths collide with old data: see MIGRATION |
| `roles/verify/*` | Unchanged | reused by `validate.sh` through `./deploy status` |
| `collections/.../k3s/orchestration` roles `prereq`, `k3s_server` | Unchanged | |
| same, role `k3s_agent` | Unchanged | called by `join-agents.yml` |
| other vendored collections | Unchanged | |
| `clusters/home/*` | Unchanged | `bulk-nfs` is applied as a separate Flux Kustomization |
| `platform/priority-classes`, `storage-classes`, `openebs-zfs` | Review | with workers: ZFS volumes exist only on the server; keep workers tainted |
| `platform/metallb`, `lan`, `gateway`, `cert-manager` | Review | works on a Linux bridge; do not enable the Proxmox firewall MAC/IP filter on the VM NIC |
| `platform/exposure/*` | Unchanged | Tailscale gives the VM a new node identity and address |
| `platform/telemetry*`, `alerts`, `registry-cache`, `components/*` | Unchanged | |
| `lab/lab.sh`, `tests/*` | Unchanged | do not cover the Proxmox layer |
| `.github/workflows/ci.yml` | Patch 0002 | shellcheck and offline tests for `proxmox/` |
| `.gitleaks.toml`, `.yamllint`, `.ansible-lint`, `.sops.yaml` | Unchanged | |
| `docs/CONFIG.md` | Patch 0001 | one row |
| `docs/adr/` | Patch 0003 | ADR 0025 and its index row |

## Hardware: check before buying or racking

| Item | Finding |
|---|---|
| NIC | SFP+ cards are installed in both servers. Confirm driver and link after install |
| NVMe | Only in the 4U, started through the rEFInd USB stick with an NVMe driver ([INSTALL](INSTALL.md)) |
| 1U disks | No NVMe: Proxmox and any VM disks there are on HDD, slow for etcd. Consider a SATA SSD |
| RAM | `preflight` needs 30000 MB in the server VM: that does not fit comfortably on the 32 GB 4U |
| DS2246 | Its drives are often formatted with 520-byte sectors and need reformatting to 512 before ZFS can use them. Check yours |
| Passthrough | Whether the SATA controller has its own IOMMU group is unknown until `20-passthrough.sh report` runs |

## Proposed changes to existing files

None is applied. Each patch passes `git apply --check`. Review, then
`git apply proxmox/patches/<name>.patch`.

- `0001-firewall-cluster-nodes.patch`: needed only for workers.
- `0002-ci-proxmox-checks.patch`: CI coverage.
- `0003-adr-proxmox.patch`: records the decision (ADR 0021 requires supersede, not edit).

New, beside the existing files: `proxmox/`, `platform/nfs-storage/`, `docs/proxmox/`.
The code diffs are reproduced below; 0003 adds only the ADR text and its index row.

```diff
--- a/ansible/inventory/group_vars/all/homelab.yml	2026-12-21 22:11:50.936771046 -0800
+++ b/ansible/inventory/group_vars/all/homelab.yml	2026-12-21 22:14:57.987498406 -0800
@@ -61,6 +61,9 @@
   - 172.16.0.0/12
   - 192.168.0.0/16
   - 100.64.0.0/10
+# Addresses of other k3s nodes (workers) allowed to reach the API, kubelet, VXLAN and MetalLB.
+# Empty on a single node: the rendered firewall is then the same as without this setting.
+homelab_cluster_allow_v4: []
 homelab_ssh_allow_v6:
   - fc00::/7
   - fe80::/10
--- a/ansible/roles/network/templates/nftables.conf.j2	2026-12-21 22:11:50.939287979 -0800
+++ b/ansible/roles/network/templates/nftables.conf.j2	2026-12-21 22:14:57.987125769 -0800
@@ -18,6 +18,14 @@
 		elements = { {{ homelab_ssh_allow_v6 | join(', ') }} }
 	}
 
+{% if homelab_cluster_allow_v4 | length > 0 %}
+	set cluster_v4 {
+		type ipv4_addr
+		flags interval
+		elements = { {{ homelab_cluster_allow_v4 | join(', ') }} }
+	}
+
+{% endif %}
 	chain input {
 		type filter hook input priority filter; policy drop;
 
@@ -43,6 +51,12 @@
 		tcp dport {{ homelab_ssh_port }} ip saddr @ssh_v4 accept
 		tcp dport {{ homelab_ssh_port }} ip6 saddr @ssh_v6 accept
 
+{% if homelab_cluster_allow_v4 | length > 0 %}
+		# Other k3s nodes: API, kubelet, flannel VXLAN and MetalLB speaker gossip.
+		ip saddr @cluster_v4 tcp dport { 6443, 7946, 10250 } accept
+		ip saddr @cluster_v4 udp dport { 7946, 8472 } accept
+
+{% endif %}
 		# DHCP client replies.
 		udp dport 68 accept
 		udp dport 546 accept
--- a/docs/CONFIG.md	2026-12-21 22:11:50.941157354 -0800
+++ b/docs/CONFIG.md	2026-12-21 22:14:57.987326777 -0800
@@ -73,6 +73,7 @@
 |---|---|---|
 | `homelab_ssh_port` | `22` | |
 | `homelab_ssh_allow_v4` / `_v6` | RFC1918 + tailnet range / ULA + link-local | Sources allowed to reach SSH |
+| `homelab_cluster_allow_v4` | `[]` | Worker addresses allowed to reach API, kubelet, flannel VXLAN and MetalLB gossip |
 
 ## Watchdog and alerts (ADR 0012, 0013)
 
```

```diff
--- a/.github/workflows/ci.yml	2026-12-21 22:11:50.856865165 -0800
+++ c/.github/workflows/ci.yml	2026-12-21 22:11:51.098797455 -0800
@@ -56,7 +56,9 @@
             ansible-playbook --syntax-check "$p"
           done
       - name: shellcheck
-        run: shellcheck deploy lab/lab.sh tests/alerts/run.sh tests/local/simulate.sh ansible/roles/base/files/*
+        run: shellcheck -x deploy lab/lab.sh tests/alerts/run.sh tests/local/simulate.sh ansible/roles/base/files/* proxmox/*.sh proxmox/*/*.sh
+      - name: Proxmox layer dry runs against stubs
+        run: proxmox/tests/run.sh
 
   manifests:
     runs-on: ubuntu-latest
```
