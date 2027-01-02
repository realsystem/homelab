# Runbooks

Status: the platform is deployed on the server, but the recovery procedures here (rebuild,
upgrade rollback, off-site restore, disk replacement) have **not been exercised on it**. Commands
assume the default pool names (`fast`, `bulk`).

## Where backups are

| What | Where | How often | Alert if it stops |
|---|---|---|---|
| Fast-pool volumes (replica) | `bulk/replica/fast-k8s` | hourly | heartbeat withheld after 3 h; ntfy on failure |
| Snapshots of both pools | on each dataset (sanoid) | 36 hourly, 30 daily, 3 monthly | ntfy on failure |
| etcd (cluster state) | `/bulk/backups/etcd` | every 6 h | heartbeat withheld after 8 h |
| Host config, age key, k3s token, instance.yml | `/bulk/backups/host` | daily | heartbeat withheld after 26 h; ntfy on failure |
| Off-site (restic, when enabled): the rows above, archives, git mirrors and app volumes | your target | daily 01:30, read-back check Sundays | heartbeat withheld after 26 h; ntfy on failure |
| Git mirrors (this repo and listed ones) | `/bulk/mirror/*.git` | hourly | ntfy on failure |
| Deploy manifest (commit, versions, modes) | `/var/lib/homelab/deployed.json`, copied into host and off-site backups | every deploy | |
| Desired state | this Git repo | every commit | |

Which claim owns which volume: `/var/lib/homelab/volumes.txt` (also in the host backup).
Keep off the box: the age key, `instance.yml`, and the off-site password.

Check status any time: `systemctl list-timers 'homelab-*'` and
`ls -l /var/lib/homelab/` (success stamps).

## Recovery targets (ADR 0018)

| Scenario | Target | Proven by |
|---|---|---|
| A bulk-pool disk fails | no data loss; swap in under 1 h with a cold spare | ZED alert; this runbook |
| The NVMe dies | rebuilt in under 2 h; data back to the last hourly replica | this runbook; quarterly drill checks the replica |
| The whole box is gone | rebuilt on new hardware in under 4 h from off-site copies and owner-held keys | yearly full drill (below) |
| A bad change | rolled back in minutes (Git revert, ZFS rollback, upgrade rescue) | upgrade rollback path |

## Set up the heartbeat (edge_server's off-site monitor)

The receiver is the Uptime Kuma from `edge_server/ops/monitor` (no second monitor needed).
1. On the monitor VM, add a push monitor for this host with `ops/monitor/kuma-provision.sh`
   (or in Kuma's UI); copy its push URL.
2. Put it in `/etc/homelab/instance.yml` as `homelab_heartbeat_url`, run `sudo ./deploy`.
3. Check: `sudo /usr/local/sbin/homelab-heartbeat --dry-run` prints `status=up msg=ok | ...`.
4. Prove it: stop the timer (`sudo systemctl stop homelab-heartbeat.timer`), wait for Kuma's
   window, confirm the Down message on your phone, start the timer again. An alarm never seen
   to fire is not an alarm (edge_server's rule).

## Switch to signed deploys (ADR 0017)

1. On your own machine: create or pick an OpenPGP key, export the public part:
   `gpg --armor --export <key id> > owner.asc`, copy `owner.asc` to the server.
2. In `/etc/homelab/instance.yml`: `homelab_repo_mode: signed-tag`.
3. Tag what you want deployed, signed, from your machine: `git tag -s v0.1.0 -m "deploy"`,
   `git push origin v0.1.0`.
4. `sudo HOMELAB_GIT_SIGNING_KEY_FILE=owner.asc ./deploy`. From now on Flux applies only the
   highest signed `vX.Y.Z` tag; merged PRs wait until you sign a new tag.
5. Check: `kubectl -n flux-system get gitrepository homelab` shows the tag and "verified".

## Deploy from an orchestrator (ADR 0039)

The collection in [`ansible/collection`](../ansible/collection/README.md) runs `./deploy` over SSH. An example is in
`ansible/examples/`.

**Take over a server that was deployed by hand.**
1. Put everything from its `/etc/homelab/instance.yml` into `homelab_deploy_instance`, and `homelab_offsite_password` and `homelab_registry_configs` into `homelab_deploy_instance_secrets`. Leave out `homelab_repo_ref`, and
   `homelab_repo_mode` unless it is `signed-tag`. List the workers in `homelab_deploy_workers_v4`.
2. Run with `--check --diff`. It names settings and workers you forgot, and the settings that will change.
3. Run it. The age key on the server stays as it is. The new checkout is `/opt/realsystem/homelab`, and the timers use it
   from now on. Remove the old checkout, so that nobody deploys from it.

**New version.** Set `homelab_deploy_version` to a newer commit on `main`. Host and Flux move together. If it pins a newer
k3s, `./deploy upgrade` runs first.

**Go back.** Set the earlier commit. If it pins an older k3s than the one running, the role refuses: k3s cannot go back.

**It failed.** The message has the failed task. On the server: `sudo journalctl -u homelab-deploy`. If the connection was
lost, the deploy went on; the next run waits for it. Fix the cause and run it again.

**"This machine is a network boot server".** `/etc/homelab/pxe-server-only` says so; `./deploy pxe-server` wrote it. Remove
it, and `/etc/systemd/system/homelab-pxe.service`, only if the machine is really to become the k3s server.

## An upgrade went wrong

`./deploy upgrade` rolls k3s back by itself and alerts ("k3s UPGRADE ROLLED BACK"). Then:
1. Set `k3s_version` back to the running version (the alert names it) before the next deploy.
2. If cluster data is damaged too: the upgrade took `fast/k8s@pre-upgrade-<time>` snapshots and
   an etcd snapshot `pre-upgrade-<time>` in `/bulk/backups/etcd`. Roll a volume back with
   `zfs rollback fast/k8s/<pvc>@pre-upgrade-<time>` (app scaled to zero). Restore etcd with
   `k3s server --cluster-reset --cluster-reset-restore-path=<snapshot>` (k3s stopped first).

## When GitHub or a registry is unreachable (ADR 0016, 0026)

**Re-deploying the running host works.** Preflight reports what it cannot reach and goes on; the
Flux manifest is kept in `/bulk/mirror/artifacts/`. A new `k3s_version` still needs a download.

**A new or wiped machine cannot be built without them.** It downloads the k3s installer and
binary, the Flux manifest, Helm charts and container images. The mirror keeps your repository
safe, not those. If GitHub is gone for good:
1. Get the repo from the mirror: from the old bulk pool (`zpool import bulk`, then
   `git clone /bulk/mirror/homelab.git`) or from the off-site backup
   (`restic restore latest --target /root/restore --include /bulk/mirror`).
2. Push it to any https git host you can reach and set `homelab_repo_url` to it.

## Yearly full restore drill (manual)

Proves the 4-hour target. On spare hardware (or a VM with four extra disks):
1. Start a timer. Install Ubuntu as in the README.
2. Follow "The whole box is gone" below, with `instance.yml` and the age key from your
   other machine. Use a copy of the off-site repository, or set `homelab_offsite_enabled: false`,
   so the drill does not write to the real one.
3. Check: Flux layers Ready, apps answer, the heartbeat arrives at the monitor.
4. Note the time taken and anything missing here.

## A disk in the bulk pool failed

Signs: ntfy alert from ZED or smartd, heartbeat stopped, `zpool status bulk` shows
`DEGRADED`. The pool keeps working on the other disk of the mirror pair.

1. Identify the disk: `zpool status -P bulk` shows the failed `/dev/disk/by-id/...`
   path; the serial is part of the name. Match it to the label on the drive tray.
2. `sudo zpool offline bulk /dev/disk/by-id/<failed>`
3. Power down (`sudo poweroff`) unless your backplane supports hot swap; swap the disk.
4. Find the new disk: `ls -l /dev/disk/by-id/ | grep -v part` (new serial).
   Check it first: `sudo smartctl -H /dev/disk/by-id/<new>`.
5. `sudo zpool replace bulk /dev/disk/by-id/<failed> /dev/disk/by-id/<new>`
6. Watch the resilver: `watch zpool status bulk`. Do not pull the other disk of that pair.
7. When `ONLINE` again, re-run `sudo ./deploy` (it leaves the existing pool alone) and
   confirm the heartbeat resumes.

Do not set `HOMELAB_ALLOW_WIPE` for this: the deploy never touches an existing pool.

## Grow the bulk pool

Replace both disks of one mirror pair with larger ones, one at a time (as above, wait for
each resilver). With `autoexpand=on` the pair grows after the second replacement.

## The NVMe died

The bulk pool survives on the HDDs, with a replica at most an hour old.
1. Replace the NVMe, reinstall Ubuntu (same layout as the README), clone the repo.
2. `sudo apt install zfsutils-linux rsync && sudo zpool import bulk` (add `-f` if it says the pool
   was last used by another system).
3. **Put the old host configuration back before deploying.** It holds the age key, instance
   values, site tokens and WireGuard key; without it the deploy makes new ones:
   `sudo rsync -a /bulk/backups/host/etc/homelab/ /etc/homelab/`
   Give the machine its old hostname.
4. `sudo ./deploy`. It recreates the fast pool and the cluster, and Flux redeploys everything.
   It first sets the old backups aside, with the date: `bulk/replica/fast-k8s-before-<date>`,
   `/bulk/backups/host-before-<date>` and `etcd-before-<date>`. Volumes come up empty, **on both
   pools**, under new names.
5. Put the data back, one volume at a time (next section). The replica is the source for `fast`
   volumes. The old `bulk` volumes are still in `bulk/k8s`.
6. When everything is back, delete what was set aside and the old `bulk/k8s` volumes.

## Put a volume's data back

Works for every app, including VictoriaMetrics and Grafana.
1. Old name: `grep <claim> /bulk/backups/host-before-<date>/var/lib/homelab/volumes.txt`.
   New name: `sudo k3s kubectl get pv | grep <claim>`.
2. Stop the app and keep Flux from starting it:
   `sudo k3s kubectl -n flux-system patch kustomization <layer> --type=merge -p '{"spec":{"suspend":true}}'`,
   then `sudo k3s kubectl -n <namespace> scale deploy/<app> --replicas=0`.
   For telemetry the layer is `telemetry` and the app `victoria-metrics`.
3. From a ZFS replica or snapshot:
   ```
   sudo zfs list -t snapshot -d 1 -s creation <old-dataset>          # the last one is the newest
   sudo zfs list -H -t snapshot -o name -d 1 fast/k8s/<new> | xargs -r -n1 sudo zfs destroy
   sudo zfs send <old-dataset>@<newest> | sudo zfs receive -F fast/k8s/<new>
   ```
   The second line removes snapshots of the *new, empty* volume; check the name twice.
   From files restored by restic:
   ```
   sudo mkdir -p /mnt/new && sudo mount -t zfs fast/k8s/<new> /mnt/new
   sudo rsync -aHAX --delete <restore-dir>/run/homelab-volumes/fast/<old>/ /mnt/new/
   sudo umount /mnt/new
   ```
4. Resume: the same patch with `"suspend":false`. Flux scales the app up again.

## The whole box is gone (fire, theft, ransomware)

Needs the off-site backup and the three things you keep elsewhere (age key,
`instance.yml`, off-site password). In `instance.yml` set `homelab_offsite_enabled: false`
until the restore is done, so the new box does not add snapshots meanwhile.
1. Build a new box as in the README, up to and including the clone. Do not deploy yet.
2. `sudo apt install restic`, set `RESTIC_REPOSITORY` and `RESTIC_PASSWORD` in a root shell, run
   `restic snapshots` and note the **id** of the last good one.
3. Host configuration first (the bulk pool does not exist yet, so not into `/bulk`):
   ```
   restic restore <id> --target /root/restore --include /bulk/backups/host
   rsync -a /root/restore/bulk/backups/host/etc/homelab/ /etc/homelab/
   ```
   Then put your edited `instance.yml` in `/etc/homelab/`.
4. `./deploy`. This creates both pools and the cluster.
5. Everything else, now that there is room: `restic restore <id> --target /bulk/archive/restore`.
   Move back what belongs in `/bulk/archive`; put app data back as in "Put a volume's data back".
6. Set `homelab_offsite_enabled: true`, `./deploy`, then `./deploy restore-drill`.

## Off-site: prune an append-only target

An append-only `rest-server` refuses deletes, which is the point: this box cannot destroy its own
backups. Set `homelab_offsite_prune: false` and run on the target now and then, against the
repository directory:
`restic -r /path/to/repo forget --prune --group-by host,tags --tag homelab --keep-daily 7 --keep-weekly 5 --keep-monthly 12`

## Turn a feature off

- **Telemetry, alerts, Grafana:** set the variable to `false` and run `./deploy`. The programs go,
  the volumes stay, and turning it on again picks them up. To delete the data for good:
  `sudo k3s kubectl -n telemetry delete pvc victoria-metrics grafana`.
  **Run one deploy with a version that has ADR 0026 before turning telemetry off;** older
  versions delete the data.
- **Heartbeat, off-site backup, WireGuard:** `./deploy` removes their timers, stored credentials
  or interface (the WireGuard key stays). If you are connected over WireGuard, this cuts you off.
- **Tailscale:** the deploy only reminds you, because it may be your way in.

## A bad change broke an app

Roll back the commit in Git; Flux reapplies. For data, roll the volume back:
scale the app to zero, `zfs rollback fast/k8s/<pvc>@<snapshot>`, scale up.

## Power and the UPS

- On battery: ntfy alert ("ONBATT"). On low battery the host shuts down cleanly; pods get
  `homelab_shutdown_grace` to stop.
- When power returns the BMC powers the box on (`homelab_power_restore_always_on`).
  Check once in the BMC web UI or with `sudo ipmitool chassis status`.
- Check the UPS: `upsc ups@localhost`. Test the full path only when you can afford a
  shutdown: `sudo upsmon -c fsd`.

## Hung kernel

With a hardware watchdog, systemd reboots a hung box after `homelab_hw_watchdog_sec`.
Check it is armed: `wdctl` (shows the timeout) and
`systemctl show -p RuntimeWatchdogUSec`.

## LAN names (wildcard DNS)

The Gateway serves `*.<homelab_lan_domain>`. Add one wildcard record pointing at
`homelab_lan_gateway_ip` on your local DNS, for example:
- dnsmasq / OpenWrt / Pi-hole (custom dnsmasq): `address=/lab.home.arpa/<gateway-ip>`
- AdGuard Home: DNS rewrite `*.lab.home.arpa` -> `<gateway-ip>`
- Router without wildcard support: add one record per app.
`home.arpa` is reserved for home networks and never conflicts with public names.

## Network boot: install another machine

**Turn it on.** Set `homelab_pxe_enabled: true` in `/etc/homelab/instance.yml`, then `sudo ./deploy`
(the whole deploy: `--tags pxe` alone does not open the firewall). The first run downloads about 3 GB.
Leave your router's DHCP settings alone.

**Install a machine.**
1. It needs an x86-64 CPU, a wired connection on the same network segment as the server, and at least
   8 GB of RAM (the installer keeps the whole ISO in memory).
2. In its firmware, turn Secure Boot off and enable network boot (IPv4 PXE).
3. Start it once from the network (often F12) and press `u` in the menu within 15 seconds. Nothing is
   erased until you confirm the disk in the Ubuntu installer. Otherwise it boots its own disk.
4. Turn Secure Boot back on after the install if you use it.

**It does not boot.** Run `journalctl -fu homelab-pxe` on the server and start the machine:

| What you see | Cause |
|---|---|
| Nothing in the log | Different VLAN or subnet, wrong `homelab_pxe_interface`, or network boot is off in the firmware |
| DHCP lines, no `sent ... ipxe.efi` or `undionly.kpxe` | Another device also sends boot information: remove next-server / options 66 and 67 on the router |
| Left alone, a UEFI machine takes minutes to reach its disk | The firmware tries its other network entries first (IPv6, HTTP boot). Turn those off, or put the disk first and use the one-time boot menu to install |
| File sent, then a security error on the machine | Secure Boot is on |
| iPXE starts, no menu | `curl http://<server>:8069/boot.ipxe` from another machine; check `/var/log/nginx/homelab-pxe.log` |
| Installer starts, then cannot find the ISO or runs out of memory | Not enough RAM |

**New Ubuntu release.** Change `homelab_pxe_iso_url` and deploy, then delete the old ISO in
`/srv/homelab-pxe/http/ubuntu/`.

**Turn it off.** Set it to `false` and run `sudo ./deploy`. To free the space: `sudo rm -r /srv/homelab-pxe`.

**A second server for the day this one is gone.** The role [pxe_standby](../ansible/collection/roles/pxe_standby/README.md) copies it to
another machine, which takes over after 3 to 5 minutes without an answer. Who answers now: `homelab-pxe-standby status` there.

### From a machine that is not the homelab server

Needed when the homelab servers themselves are to be installed (ADR 0029). The machine runs Ubuntu
26.04 and stays on. It gets network boot and nothing else.

1. Put a checkout of this repository on it, and the settings in `/etc/homelab/instance.yml`:

   ```
   homelab_pxe_enabled: true
   homelab_pxe_ubuntu_enabled: false
   homelab_pxe_proxmox_iso_url: https://enterprise.proxmox.com/iso/proxmox-ve_9.3-1.iso
   homelab_pxe_proxmox_iso_sha256: cc4fc97b9ac3a5712ad5b665195753571923a18e11f5c2ebb113fdc29a50bd36
   ```
2. **`sudo ./deploy pxe-server`**. It also marks the machine, so that plain `./deploy`, which builds the k3s server, refuses to
   run there. On a machine set up by an older version, the existing `homelab-pxe.service` without k3s has the same effect.
3. In its own firewall open UDP 67, 69 and 4011 and TCP 8069 on that interface. Rules by source address
   are not enough for port 67: a client asks before it has an address.

**Install Proxmox.** As above, but press `p` (screen) or `c` (serial console) in the menu, and follow
[INSTALL](proxmox/INSTALL.md) from section 2. Pull the trays of all data disks first. The machine needs
more than 8 GB of RAM: with 7 GB the installer stops with "No space left on device".

With a BMC nobody has to stand at the server: `ipmitool ... chassis bootdev pxe options=efiboot`, then
`chassis power on`, boots it from the network once. The menu and entry `c` appear on the serial console.

**Install TrueNAS.** Set `homelab_pxe_truenas_iso_url` and `homelab_pxe_truenas_iso_sha256` ([CONFIG](CONFIG.md)), deploy, then press
`t` (screen) or `r` (serial console) in the menu. The installer erases the disk you select: pull the trays of data disks first, and in a VM
attach only its own disk. 8 GB of RAM was enough for 25.10.10. After changing the release, try it in a VM before you rely on it (ADR 0030). In a Proxmox VM use UEFI without
Secure Boot keys (`pre-enrolled-keys=0`), and `net0` after the disk in the boot order: an empty disk then falls through to the network.

**Install Proxmox Backup Server.** Set `homelab_pxe_pbs_iso_url` and `homelab_pxe_pbs_iso_sha256` ([CONFIG](CONFIG.md)), deploy, then press
`b` (screen) or `n` (serial console) in the menu. Without questions, with datastore and schedules: [PBS](proxmox/PBS.md).

**Without questions.** Set `homelab_pxe_auto_operator` to your user on the boot server and deploy. The menu does
not change. A machine is installed unattended only after `proxmox/rebuild/rebuild.sh` armed it for one boot:
[REBUILD](proxmox/REBUILD.md), `worker.sh` for a k3s worker: [WORKER](proxmox/WORKER.md), or `pbs.sh` for a backup server: [PBS](proxmox/PBS.md). To see what is armed: `ls /srv/homelab-pxe/http/auto` (normally empty) and
`journalctl -u homelab-pxe-oneshot`.

## Trust the internal CA on your devices

Export the root certificate:
`kubectl -n cert-manager get secret homelab-root-ca -o jsonpath='{.data.ca\.crt}' | base64 -d > homelab-root-ca.crt`
Then install it as a trusted root on each device (macOS Keychain, Windows "Trusted Root
Certification Authorities", Linux `update-ca-certificates`, iOS/Android profile).
The root is valid for 10 years; the Gateway certificate renews itself every 90 days.

## Single sign-on (placeholder)

Run an identity provider as an app (Pocket ID for passkeys, or Authentik), then add the
`platform/components/sso-oidc` component to apps that should require login. Details in
the component's kustomization file.

## The quarterly restore drill failed

The ntfy alert names the failed step. Run it by hand to see details:
`sudo ./deploy restore-drill`. The drill touches only `bulk/drill` and cleans up after itself.

## Nothing is arriving (no-data triage)

See "Telemetry sink: connect a site, rotate a token, check data", last paragraph.

## Stale-source alert: "stopped reporting"

An ntfy message "SourceStopped" names `site/node/source` and how old its newest sample is.
1. Check the site first: power, uplink, its vmagent queue (`curl localhost:8429/metrics | grep remotewrite_pending`).
2. Check the sink: the token (401 in `sudo k3s kubectl -n telemetry logs deploy/vmauth`), then the exposure path.
3. Expected silence (a site that is off at night)? Add an offline window:
   `homelab_telemetry_offline` for all sources, or `homelab_telemetry_sources[].offline` for one;
   then `sudo ./deploy`.
4. Too noisy or too slow? Raise or lower `homelab_telemetry_stale_after`, globally or per source.
5. See what is firing: `sudo k3s kubectl -n telemetry exec deploy/vmalert -- wget -qO- localhost:8880/api/v1/alerts`.
The alert resolves by itself when data returns, and ntfy gets a resolved notice.

## Test the telemetry path locally (no remote access)

Everything runs on the server (`homelab_exposure: none` is enough). Needs the sink, and for
steps 4 and 5 `homelab_telemetry_alerts_enabled` and `homelab_telemetry_grafana_enabled`.

1. **Find the ingest address** (the deploy summary shows it, or):
   `sudo k3s kubectl -n telemetry get svc ingest -o jsonpath='{.spec.clusterIP}'`; it is
   `http://<that-address>:8427`. It works from the server only.
2. **Send fake data** for a site you listed in `homelab_telemetry_sites`, from the repository:
   ```
   sudo tests/local/simulate.sh --url http://<ingest-address>:8427 \
     --token-file /etc/homelab/secrets/telemetry/site-a.token --site site-a \
     --sources 3 --interval 30 --silent-after 300
   ```
   Three sources report every 30 s; the last one goes silent after 5 minutes. Each line must say
   `HTTP 204`. Leave it running in a second terminal (or `tmux`).
3. **Read it back.** New samples show up about 30 s after they arrive (VictoriaMetrics hides the
   newest 30 s on purpose), so wait, then:
   ```
   TOKEN=$(sudo cat /etc/homelab/secrets/telemetry/site-a.token)
   curl -sG -H "Authorization: Bearer $TOKEN" http://<ingest-address>:8427/api/v1/query \
     --data-urlencode 'query=sim_temperature_value{site="site-a"}'
   ```
   Expect three series (two once the third is silent for a while: the value is not returned
   after 5 minutes without a sample).
4. **Grafana.** Open it (see "Grafana: log in", with the SSH tunnel). "Source health" lists
   `site-a/n1/sensor1..3` with their age; the silent one turns orange after an hour, red after 6.
5. **The alert, quickly.** In `instance.yml` set `homelab_telemetry_stale_after: 10m` and
   `homelab_telemetry_stale_for: 2m`, run `sudo ./deploy site`, and let the simulator's silent
   source pass 10 minutes. Then:
   `sudo k3s kubectl -n telemetry exec deploy/vmalert -- wget -qO- localhost:8880/api/v1/alerts`
   shows `SourceStopped` for `site-a/n1/sensor3`. With ntfy configured, a message arrives, and
   a "resolved" message after you send that source again (run the simulator without
   `--silent-after`). Put the values back afterwards.
6. **Wrong credentials are refused.** `curl -s -o /dev/null -w '%{http_code}\n' -X POST
   http://<ingest-address>:8427/write --data-binary 'x value=1'` prints `401`.
7. **Survives a restart.** `sudo k3s kubectl -n telemetry rollout restart deploy/victoria-metrics`,
   wait for it, repeat step 3: the older data is still there. Then `sudo reboot` and check the
   dashboard again.
8. **Clean up.** The fake series stay for the retention period. To delete them, from the server:
   `sudo k3s kubectl -n telemetry exec deploy/victoria-metrics -- wget -qO- --post-data='' 'localhost:8428/api/v1/admin/tsdb/delete_series?match[]={__name__=~"sim_.*"}'`.

## Grafana: log in, reset the password

Set `homelab_telemetry_grafana_enabled: true`, run `sudo ./deploy site`. The summary shows the address.
- **Log in:** user `admin`, password `sudo cat /etc/homelab/secrets/telemetry/_grafana.password`.
  With a LAN domain and wildcard DNS (see "LAN names") open `https://grafana.<homelab_lan_domain>`.
  Without, from the server: `sudo k3s kubectl -n telemetry port-forward svc/grafana 3000`, then
  open `http://localhost:3000` (through an SSH tunnel if you are remote).
- **Reset the password:** `sudo rm /etc/homelab/secrets/telemetry/_grafana.password`, `sudo ./deploy site`,
  then `sudo k3s kubectl -n telemetry rollout restart deploy/grafana`. The environment variable only
  sets the password the first time Grafana creates its database, so also run
  `sudo k3s kubectl -n telemetry exec deploy/grafana -- grafana cli admin reset-admin-password "$(sudo cat /etc/homelab/secrets/telemetry/_grafana.password)"`.
- **Change a dashboard:** edit `platform/telemetry-grafana/base/dashboards/source-health.json` in Git
  (Grafana's own edits are not kept). Add dashboards as more files in that directory and in the
  ConfigMap generator.

## Telemetry sink: connect a site, rotate a token, check data

Setup: set `homelab_telemetry_enabled: true` and `homelab_telemetry_sites: [<site>]` in
`/etc/homelab/instance.yml`, then `sudo ./deploy`. The summary shows the ingest address.

**Connect a site.** Read its token on the server: `sudo cat /etc/homelab/secrets/telemetry/<site>.token`.
On the site, run vmagent with a disk queue so it survives outages, and the contract labels:

```
vmagent -remoteWrite.url=http://<ingest-address>:8427/api/v1/write \
  -remoteWrite.bearerToken=<token> -remoteWrite.tmpDataPath=/var/lib/vmagent \
  -remoteWrite.label=site=<site> -remoteWrite.label=node=<node> -remoteWrite.label=source=<source>
```
Several `-remoteWrite.url` flags send to a second sink in parallel (for the Phase 2 move).

**Rotate a token.** `sudo rm /etc/homelab/secrets/telemetry/<site>.token && sudo ./deploy`, then
give the site the new token. vmauth picks up the change within about a minute.

**Remove a site.** Take it out of `homelab_telemetry_sites`, re-run `./deploy`; its token stops working.

**Check data.**
```
TOKEN=$(sudo cat /etc/homelab/secrets/telemetry/<site>.token)
curl -sG -H "Authorization: Bearer $TOKEN" http://<ingest-address>:8427/api/v1/query --data-urlencode 'query=count({site="<site>"})'
```
"No data" triage: token (401), the `homelab_exposure` path from the site, the site's vmagent queue
(`curl localhost:8429/metrics | grep remotewrite_pending`), then `sudo k3s kubectl -n telemetry logs deploy/vmauth`.
