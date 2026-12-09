# Runbooks

Status: written from the design; not yet exercised on hardware.

## Where backups are

| What | Where | How often |
|---|---|---|
| Fast-pool volumes (replica) | `bulk/replica/fast-k8s` | hourly |
| Snapshots of both pools | on each dataset (sanoid) | 36 hourly, 30 daily, 3 monthly |
| etcd (cluster state) | `/bulk/backups/etcd` | every 6 h |
| Host config, age key, k3s token, instance.yml | `/bulk/backups/host` | daily |
| Desired state | this Git repo | every commit |

Keep off the box: the age key and `instance.yml` (on your other machine).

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

## A bad change broke an app

Roll back the commit in Git; Flux reapplies. For data, roll the volume back:
scale the app to zero, `zfs rollback fast/k8s/<pvc>@<snapshot>`, scale up.

## Phase 2: move bulk data to a NAS

StorageClasses cannot be edited in place and volumes do not move with a class.
1. Add a class for the NAS (e.g. `bulk-nfs`, NFS CSI driver) as a new platform layer.
2. Per app: back up, scale to zero, create a new claim on `bulk-nfs`, restore or
   copy the data into it, point the app at the new claim, scale up, verify.
3. Delete the old claims once verified.

## Nothing is arriving (no-data triage)

To be written with the telemetry module.
