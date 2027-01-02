# Automation design

Status: implemented and deployed on the server; section 12 lists what is verified and how. Goal: after a manual Ubuntu install, **one command** takes the
box from a blank OS to the full platform in [DESIGN.md](DESIGN.md), with no
questions asked mid-run.

## 1. Principles

1. Use ready-made tools. No custom Python tools on the host. Shell is limited to the `deploy`
   shim (section 3) and a few small utilities (section 11).
2. Everything is declarative and idempotent: re-running `deploy` is always safe
   and converges to the same state.
3. Fail early. All inputs and safety checks run in a preflight stage that
   changes nothing. After preflight passes, the run is hands-off.
4. Two owners, no overlap: **Ansible owns the host and the bootstrap**
   (OS, disks, k3s, Flux). **Flux owns everything inside the cluster**
   (platform and apps). Day-2 app changes are Git commits, not re-runs.

## 2. Tool choices

| Need | Tool | Notes |
|---|---|---|
| Host config and bootstrap | Ansible (`ansible-core`) | `ansible_connection=local`, runs on the server itself |
| ZFS pools and datasets | `community.general.zpool`, `zfs`, `zpool_facts` | native modules, check-mode aware (zpool module needs community.general 11.0.0+) |
| Disk partitioning | `community.general.parted` | uses the free space left on the NVMe |
| k3s install, upgrade | `k3s-io/k3s-ansible` collection (`k3s.orchestration`) | single-node supported; we add a config template |
| In-cluster objects during bootstrap | `kubernetes.core` (`k8s`, `helm`, `k8s_info`) | waits for readiness without shell |
| Cluster GitOps | Flux | installed by Ansible from the pinned release manifest |
| Secrets in Git | SOPS + age | key generated on another machine (section 5) |
| Snapshots and replication | `sanoid` / `syncoid` (apt) | config templated by Ansible |
| Disk health | `smartmontools` (smartd), ZED | alerts routed to the alerting module |
| Firewall | nftables (apt, templated) | own table, does not fight kube-proxy |
| Tailnet on host | official Tailscale apt repo | auth key from input |
| OS patching | `unattended-upgrades` with a reboot window | brief reboots are safe, sites buffer |
| TSDB backup | ZFS snapshots, hourly replica | `vmbackup` is not used |

## 3. The entry point

`./deploy` is a short POSIX shim. It exists because Ansible has to be installed before it can run.

```
./deploy              # = ./deploy site
./deploy <verb>       # runs ansible/playbooks/<verb>.yml
```

What the shim does, in order:
1. Refuse to run unless root, and say how to pass credentials
   (`sudo VAR=value ./deploy`).
2. Install `git` and `ansible-core` from apt if missing.
3. `ansible-playbook ansible/playbooks/<verb>.yml`, logging to
   `/var/log/homelab/deploy.log`. `ansible.cfg` lives at the repo root so
   linters and CI find it.

Verbs map to playbooks: `check`, `site` (default), `status`, `upgrade` (with rollback),
`drift` (read-only), `restore-drill`. No logic lives in the shim. Collections are vendored,
so the shim installs only `ansible-core` and `git` from the Ubuntu archive (ADR 0016).

From another computer, the Ansible collection in `ansible/collection/` runs the shim over SSH at a pinned commit (ADR 0039).

An alternative with no shim at all is documented too:
`ansible-pull -U <repo> ansible/playbooks/site.yml`.

## 4. What the first run does

`./deploy` runs `site.yml`, which includes these stages in order. Each stage is
a role with its own tag, so `--tags storage` re-runs only that stage.

| # | Stage | Result |
|---|---|---|
| 0 | **preflight** (read-only) | Hard asserts listed in section 6. Prints the plan, then continues without prompting if all pass |
| 1 | base | apt packages, unattended-upgrades with reboot window, swap off, sysctl, time sync, journald limits, SSH hardening |
| 2 | storage | partition the free NVMe space, create pool `fast`, create pool `bulk` (two mirrors), datasets, ARC cap, scrub and SMART timers, sanoid policies |
| 3 | network | nftables default-deny; per `homelab_exposure`: Tailscale on the host, or a WireGuard interface (netplan), or nothing |
| 4 | k3s | k3s via the k3s-io collection with our config (embedded etcd, no servicelb, no Traefik, pinned bind addresses, secrets encryption), wait for node Ready |
| 5 | gitops | install Flux, load your age key into it, publish `homelab-vars`, apply the `GitRepository` and `Kustomization` for `clusters/home` |
| 6 | converge | Ansible waits until Flux reports every layer Ready: storage, storage-classes, metallb, gateway, lan, exposure, then the enabled modules |
| 7 | protect | replication `fast` -> `bulk`, daily host-config backup, heartbeat to another device, ZFS events to ntfy (systemd units) |
| 8 | pxe | off by default; network boot for other machines (ADR 0028, 0029, 0030) |
| 9 | verify | assertions in section 7, then print a summary: what is up, keys, the manual follow-ups |

Stage 6 is where Flux does the work; Ansible only waits and asserts.

Estimated duration is 15 to 30 minutes, dominated by image and package
downloads. This is an estimate, not measured.

## 5. Inputs and secrets (what you provide)

Goal: one prerequisite from another machine (your age key), nothing else. Four kinds of input:

| Kind | Examples | How it gets in |
|---|---|---|
| Generic defaults | retention, pool names, timers | `ansible/inventory/group_vars/all/homelab.yml` (Git) |
| Instance values | exposure mode, LAN range and gateway IP, WireGuard peers, watchdog URLs | `/etc/homelab/instance.yml` on the host, outside Git (ADR 0011; template `docs/instance.example.yml`) |
| Age key | generated on your other machine | `sudo HOMELAB_AGE_KEY_FILE=/path/to/age.key ./deploy` on the first run (ADR 0008) |
| Tailscale credentials (tailscale mode only) | auth key, operator OAuth client | environment variables on first run: `TS_AUTHKEY`, `TS_OAUTH_CLIENT_ID`, `TS_OAUTH_CLIENT_SECRET`. Stored root-only under `/etc/homelab/secrets/` |

Generated on the host, once, never rotated by re-runs: the WireGuard private key
(wireguard mode) and, with the telemetry module, ingest tokens and the Grafana
admin password.

The age key is never generated on the server, so a copy exists off the box from
the start. Preflight validates it and refuses to replace an installed key with a
different one. `/etc/homelab` (key, instance values, WireGuard key) is copied daily
to the bulk pool.

Preflight refuses to start if a required input is missing (no age key; tailscale
mode without Tailscale credentials; LAN enabled without a pool and gateway
address), so nothing is half done.

## 6. Safety checks (stage 0, read-only)

Hard failures, with a message that says exactly how to fix it:

- OS is Ubuntu 26.04, architecture is amd64, run as root or with sudo.
- Network reachability to apt mirrors, GitHub, container registries (and the
  Tailscale apt repo in tailscale mode).
- Age key present or supplied, valid, and not replacing a different key.
- Exposure mode known; WireGuard peers complete; LAN pool and gateway address set
  when the LAN gateway is enabled.
- Time is synchronised.
- RAM at least the configured minimum; no swap or swap will be turned off.
- Ports needed by k3s are free; no foreign service on 0.0.0.0 beyond SSH.
- NVMe: free unpartitioned space of at least the configured size.
- HDDs: `bulk_disks: auto` selects rotational, non-removable disks other than the
  boot disk, excluding USB-attached disks and anything under the minimum size
  (`homelab_bulk_min_size_gib`). The run requires exactly the configured count (4).
  Disks are always referenced by `/dev/disk/by-id`. Set `homelab_bulk_disks` to an
  explicit list to bypass auto-selection.
- Boot disk uses a GPT partition table (anything else stops the run; converting
  would wipe it).
- SMART health is checked in the storage stage, just before pool creation: a disk
  that cannot be read or reports itself failing stops the run; log warnings are
  only reported.
- Disks that carry existing data or signatures stop the run unless
  `HOMELAB_ALLOW_WIPE=yes` is set. This is the single irreversible decision, so
  it is an explicit, one-time act.
- Required credentials present (section 5).

## 7. Verification (stage 7)

Pure assertions, no shell:

- Both pools `ONLINE`, `ashift=12`, expected vdev layout, ARC cap applied.
- Pools still import after a reboot (checked on the next run, plus a unit test
  in the VM suite). Ubuntu 26.04 has had zfs-mount ordering reports on some
  installs, so this is checked rather than assumed.
- Node Ready, StorageClasses `fast` and `bulk` exist, a test PVC binds on each
  and is removed.
- TCP listeners on all addresses are listed against an allow list (SSH and the
  k3s API and kubelet ports). k3s binds those ports on every address by design;
  the host firewall drops them from everywhere except loopback, pods and the
  tailnet. Unexpected listeners are reported, and fail the run only when
  `verify_strict_listeners` is true.
- Flux Kustomizations all Ready.
- With telemetry on: the sink, alerting and Grafana deployments are Available. The rejection of
  unauthenticated writes is checked in the lab, not on the host.

## 8. Day-2 operations

| Task | How |
|---|---|
| Change an app or setting | Git commit, Flux applies |
| Change host settings | edit vars, `./deploy` (idempotent) |
| Upgrade k3s | bump pinned version, `./deploy upgrade` |
| OS patches | unattended-upgrades; reboot inside the configured window |
| Chart and image updates | Renovate PRs against pinned versions (Flux, Helm, Ansible collections), Dependabot for GitHub Actions |
| Backup | automatic (timers); check with `./deploy restore-drill` |
| Restore, move to new hardware | by hand: RUNBOOKS.md |

## 9. Installing Ubuntu (the manual part)

Done once, from the USB stick. Menu names may differ slightly [A]: check in the
installer.

1. Update the Supermicro BIOS first; boot in UEFI mode.
2. Install Ubuntu Server 26.04 LTS (minimal, no extra snaps).
3. Storage: **custom layout on the NVMe only**: 1 GB ESP, about 100 GB ext4 `/`,
   and **leave the rest unpartitioned**. Do not select or touch the four HDDs.
4. Enable OpenSSH and import your SSH key. Use DHCP with a reservation or a
   static address.
5. Log in and run:

```
git clone https://github.com/realsystem/homelab && cd homelab
sudo TS_AUTHKEY=... TS_OAUTH_CLIENT_ID=... TS_OAUTH_CLIENT_SECRET=... ./deploy
```

Optional later: a cloud-init `autoinstall.yaml` on a second USB (volume label
`CIDATA`) makes step 2 to 4 zero-touch, including the exact partition layout.
The installer supports autoinstall; not needed for the first deploy.

## 10. Testing the automation

| Layer | Tool | Where it runs |
|---|---|---|
| Ansible quality | `ansible-lint`, `yamllint`, `--syntax-check` | CI `lint` |
| Shell | `shellcheck` | CI `lint` |
| Proxmox layer | `proxmox/tests/run.sh` with a stub `qm` | CI `lint` |
| Backup shelf | `proxmox/tests/shelf.sh` with a stub TrueNAS and PDU | CI `lint` |
| k3s beside TrueNAS (`rebuild.sh k3s`) | `proxmox/tests/k3s.sh` with a stub node | CI `lint` |
| TrueNAS VM and setup | `proxmox/tests/truenas.sh` with a stub `qm` and TrueNAS | CI `lint` |
| Manifests | `kubectl kustomize`, `flux envsubst`, `kubeconform` | CI `manifests` |
| Alert rules | `vmalert-tool unittest` | CI `manifests` |
| Cluster behaviour | `lab/lab.sh`: k3s and Flux in Docker | CI `e2e` |
| Ingest contract, outage and replay | Hurl and vmagent | CI `conformance` |
| Docs | link check; ADR index and sections | CI `docs` |
| Secrets and specifics | gitleaks, Autonomy's secret scan, SOPS check | CI `secrets` |
| Host layer end to end | not automated: the real server; a VM job is planned (section 12) | |

ADR 0009 also planned `flux-local`, `kube-linter` and Chainsaw on k3d; the lab and `kubeconform` cover
that ground, so they were not added.

ZFS, NVMe and the real firewall cannot be proven in containers. The host layer
is therefore verified on the real machine first, and in a VM in CI later.
Docker or cluster tests are marked "verified in CI only" until a daemon is
available to the build environment.

## 11. What stays hand-written

Only these, each small:
- the `deploy` shim;
- host utilities in `ansible/roles/base/files` (notifications, heartbeat, SMART hook);
- `lab/lab.sh` and the test runners;
- the scripts around `qm` in `proxmox/` (ADR 0025), with one Python inventory reader;
- Jinja templates, Kubernetes, Flux and Ansible YAML.

If a ready-made tool turns out not to exist for a job, a utility is added only with an ADR
saying why.

## 12. Implementation status

| Item | State |
|---|---|
| `deploy` shim, `ansible.cfg`, vendored collections (no Galaxy at deploy time) | shellcheck clean; CI checks vendored versions and checksums |
| Roles: preflight, base, power, storage, network, cluster, gitops, protect, pxe, verify | ansible-lint (production profile), yamllint, `--syntax-check` pass |
| Playbooks: site, check, status, upgrade (with rollback), drift (check mode), restore-drill | syntax-checked; drift and drill run on the host only; the drill has not been run there |
| Disk planning, age key, production guard, firewall for all modes | exercised against simulated inputs; `nft -c` passes |
| Notifier and heartbeat utilities | notifier tested against a local listener; heartbeat logic reviewed, runs on the host only |
| systemd units (backups, heartbeat, mirror, drift, drill, notify) | rendered; `systemd-analyze verify` passes |
| Flux layers (all variants) and components | rendered and schema-validated in CI |
| **Lab / e2e (`lab/lab.sh`, Autonomy lab contract)**: k3s + Flux in Docker from the working tree; HTTPS via the Gateway and internal CA, redirect, fixed Gateway IP, WireGuard pool, ingress and egress network policy, registry cache pull-through, priority classes | CI job `e2e` |
| **Telemetry ingest contract** (auth, line protocol, 12 h backfill, out of order, outage replay with a disk queue) | CI job `conformance` against VictoriaMetrics + vmauth |
| ZFS pools, k3s, Flux layers, LAN Gateway and the telemetry sink with alerts, on the server | deployed and running (README; fixes from the first real deploy are in #6) |
| Upgrade with rollback, restore drill, a rebuild, off-site backup, UPS, hardware watchdog, external heartbeat, signed tags | **not run on hardware** |
| Proxmox layer (`proxmox/`) | offline tests with stubs; on 2026-12-25 `rebuild.sh k3s` made and validated one server VM beside TrueNAS on real Proxmox VE 9.3. **Not run:** worker VMs, NFS, physical bulk disks, migration |
| Physical worker (`proxmox/rebuild/worker.sh`) | offline tests with stubs; CI `pxe` hands an armed machine the installer. On 2026-12-25 with the real Ubuntu 26.04 installer, in a VM and on one physical machine (legacy BIOS, IPMI): install, join, a pod on it, `off` and `on`, the guard's shutdown without a cluster and the server's cleaner; details in [VALIDATION](proxmox/VALIDATION.md#what-has-been-tested). **Not run:** UEFI |
| Backup server (`proxmox/rebuild/pbs.sh`, `proxmox/pbs/server.sh`) | offline tests with stubs; CI `pxe` hands an armed machine the installer. CI `pbs-install` runs the `pxe-server` playbook, then installs the real Proxmox Backup Server 4.2-1 in a virtual machine (BIOS, 2010 processor model, 8 GB of memory): repositories, updates, ext4 and ZFS mirror datastores, a backup and restore with the new token, a second installation that keeps both datastores. Run by hand (2026-12-28) in a VM on real Proxmox VE (BIOS, 8 GB) with a real boot server and LAN: install, setup, ext4 and ZFS mirror datastores, `connect`, a VM backed up and restored, prune, garbage collection and verify, a reinstall that keeps the backups, a restart. **Not run**: on hardware, with a real BMC, with a RAID controller, with a network card whose boot ROM is not iPXE |
| TrueNAS VM, pool, tasks and timer (`proxmox/truenas/vm.sh`, `setup.sh`, `install.sh`) | offline tests with stubs; on 2026-12-24 on real hardware: `vm.sh` found the existing VM and controllers and changed nothing, `setup.sh pool` made a mirror and refused a disk with partitions; **not run**: `vm.sh create`, `setup.sh tasks` and `install.sh` beyond `--dry-run` |
| Unattended rebuild (`proxmox/rebuild/rebuild.sh`, armed network boot) | offline tests with stubs; CI `pxe` boots armed machines (BIOS and UEFI). On 2026-12-25 with the real installers (Proxmox VE 9.3-1, TrueNAS 25.10.10): twice in a VM, the second time with a boot disk and two data disks that differed only in their serial numbers, then on the real node, from power-on to imported pool in 18 minutes. Partitions, datasets, file list and sample checksums of the existing pool were the same before and after. The `shelf` step ran with stubs only |
| Backup shelf (`proxmox/truenas/shelf.sh`) | offline tests with a stub TrueNAS API and PDU; on 2026-12-24 and 25 on a real TrueNAS 25.10.10 with a DS2246, two SSDs, an AP7930 PDU and 1 GB of test data: power on and off, import, snapshot, replication, export, refusal with an open file, restore with matching checksums; scrub; **not run**: a full-size backup, timer, notification |
| Backup of settings (collection role `backup`) | `tests/backup/run.sh` (CI): collector with real databases, stand-in switches and SNMP; store with real restic and an append-only second copy. Run by hand (2027-01-01) on virtual machines: a server, a cluster and the machine with the second copy wiped and restored, power cut, full disks, killed run, deletion refused; read from a real Proxmox VE and TrueNAS 25.10. **Not run**: a real switch or PDU through this role |
| Telemetry sink layer (VictoriaMetrics, vmauth with per-site tokens, exposure variants) | manifests validated in CI; lab `verify` runs the conformance suite in the cluster, checks route lockdown and persistence; the token and Secret tasks of the gitops role ran in a local playbook test; deployed on the server |
| Stale-source alerts (vmalert, Alertmanager to ntfy; offline windows, per-source overrides) | rule unit tests with vmalert-tool in CI (6 cases); lab `verify` fires an alert for a 2 h old source and not for a live one; sandbox run of VictoriaMetrics + vmalert + Alertmanager + ntfy delivered the message; deployed on the server |
| Grafana (provisioned datasource and "Source health" dashboard, Gateway route) | manifests validated in CI; lab `verify` checks health, the datasource, the dashboard, login required, and the Gateway route; not run on the server |
| Network boot (pxe role) | CI job `pxe` renders the role's dnsmasq, nginx, menu and firewall files and boots QEMU machines from them (BIOS and UEFI, server with two network cards) with stand-in Ubuntu, Proxmox and TrueNAS ISOs; an untouched machine reaches its own disk; by hand on 2026-12-23: `./deploy pxe-server` on a real host (second run changed nothing), and the real Proxmox VE 9.3 installer up to its license screen, on a VM and on a physical UEFI server (entry `c`); on 2026-12-24 a complete interactive Proxmox VE 9.3 install on that server (entry `c`), and a complete TrueNAS 25.10.10 install in a UEFI Proxmox VM over the serial console, with a hand-written script holding the same kernel options and hook as the menu; then entry `r` of the deployed menu up to the real installer's first screen (VM with 8 GB); **not run**: entries `p` and `t`, TrueNAS on a physical machine, the real Ubuntu installer |
| Standby network boot (collection role `pxe_standby`) | `tests/pxe/standby.sh` (CI `pxe-standby`): install over SSH, takeover and return with real dnsmasq and nginx, a QEMU machine boots from each server. Not yet on hardware |
| Telemetry: MQTT, client templates | not implemented yet |

**Placeholder: host-layer test in a VM.** Planned: a CI job that boots an Ubuntu 26.04
cloud image under QEMU/KVM with four extra virtual disks and runs `./deploy` against it.
Blocked on: a runner with KVM and time budget (about 30 min per run).

## 13. Open items

- The host-layer VM test above.
- Decide Renovate hosting (GitHub app or self-hosted).
- Tailscale: confirm the ACL and tag the operator needs; document in the runbook.
