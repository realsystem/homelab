# Runbooks

Status: written from the design; not yet exercised on hardware. Commands assume
the default pool names (`fast`, `bulk`).

## Where backups are

| What | Where | How often | Alert if it stops |
|---|---|---|---|
| Fast-pool volumes (replica) | `bulk/replica/fast-k8s` | hourly | heartbeat withheld after 3 h; ntfy on failure |
| Snapshots of both pools | on each dataset (sanoid) | 36 hourly, 30 daily, 3 monthly | ntfy on failure |
| etcd (cluster state) | `/bulk/backups/etcd` | every 6 h | heartbeat withheld after 8 h |
| Host config, age key, k3s token, instance.yml | `/bulk/backups/host` | daily | heartbeat withheld after 26 h; ntfy on failure |
| Off-site (restic, when enabled) | your target | daily 01:30, read-back check Sundays | heartbeat withheld after 26 h; ntfy on failure |
| Desired state | this Git repo | every commit | |

Keep off the box: the age key, `instance.yml`, and the off-site password.

Check status any time: `systemctl list-timers 'homelab-*'` and
`ls -l /var/lib/homelab/` (success stamps).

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

1. Replace the NVMe, reinstall Ubuntu (same layout as the README), clone the repo.
2. Put `instance.yml` back in `/etc/homelab/` (from your other machine, or from
   `/bulk/backups/host/etc/homelab/` once the bulk pool is imported).
3. `sudo zpool import bulk` (the bulk pool survives on the HDDs).
4. `sudo HOMELAB_AGE_KEY_FILE=/path/to/age.key ./deploy`. This recreates the fast
   pool and the cluster, and Flux redeploys everything from Git. Volumes come up
   empty.
5. Restore each app's data: for the TSDB use `vmrestore` from its backup; for
   others, scale the app to zero and copy from the newest replica snapshot into
   the app's new volume dataset, e.g.
   `zfs send bulk/replica/fast-k8s/<old-pvc>@<snap> | zfs receive -F fast/k8s/<new-pvc>`
   (new volumes get new names; match them by namespace and claim name).

## The whole box is gone (fire, theft, ransomware)

Needs the off-site backup and the three things you keep elsewhere (age key,
`instance.yml`, off-site password).
1. Build a new box as in the README.
2. Restore the backups: `restic -r <repo> snapshots`, then
   `restic -r <repo> restore latest --target /` (restores `/bulk/backups`, `/bulk/archive`).
3. Run `./deploy`; Flux redeploys from Git; restore app data from `/bulk/backups`
   (app-level backups such as vmbackup write there).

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

## Nothing is arriving (no-data triage)

To be written with the telemetry module.
