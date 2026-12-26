# A physical worker, on demand

`proxmox/rebuild/worker.sh` turns a machine into a k3s worker without questions: it installs Ubuntu over the network,
joins it to the server, and later switches it on and off ([ADR 0035](../adr/0035-bare-metal-worker.md)). It runs on your
computer with the settings directory of [`rebuild.sh`](REBUILD.md), and needs `ansible-core`, `python3-netaddr`, `python3-yaml` and `ipmitool`.

## Prepare once

1. Boot server: `homelab_pxe_auto_operator` and `homelab_pxe_ubuntu_enabled` ([CONFIG](../CONFIG.md)). Deploy.
2. The machine: a BMC, network boot on the card in `boot_mac`, and at least 8 GB of memory (the installer keeps its ISO there).
3. `inventory.yml`, next to `vms`:

   ```yaml
   machines:
     - host: k3s-worker-1
       ip: 192.0.2.11/24
       boot_mac: "52:54:00:12:34:56"
       disk_serial: WD-EXAMPLE1            # udevadm info /dev/sda | grep ID_SERIAL_SHORT. It is ERASED
       firmware: uefi                      # or bios, for a machine that boots the old way
       labels: {homelab.io/pool: worker}
       taints: ["homelab.io/worker=true:NoSchedule"]
   ```
4. `$REBUILD_DIR/machines/k3s-worker-1.env`, readable only by you: `MACHINE_BMC_HOST`, `MACHINE_BMC_USER`, `MACHINE_BMC_PASSWORD`
   (`MACHINE_BMC_LEVEL` if not `OPERATOR`), or a function `machine_bmc` with `pxe`, `on`, `off`, `status`.

## Commands

```sh
proxmox/rebuild/worker.sh check k3s-worker-1                         # changes nothing
proxmox/rebuild/worker.sh --dry-run install k3s-worker-1 --erase WD-EXAMPLE1
proxmox/rebuild/worker.sh all k3s-worker-1 --erase WD-EXAMPLE1       # install and join; the machine must be off
proxmox/rebuild/worker.sh off k3s-worker-1
proxmox/rebuild/worker.sh on k3s-worker-1
```

| Command | What it does |
|---|---|
| `install` | offers the installer for one boot, starts the machine, waits for the new system. **Erases the disk with that serial number** |
| `join` | runs the server's deploy if its firewall does not admit the machine yet, prepares the machine, joins it, and tests DNS and API from a pod on it. Repeat it to upgrade k3s |
| `off` | drains it, removes it from the cluster, shuts it down. If it cannot be drained it stays on |
| `on` | starts it and waits until it is `Ready` |

After `install`, `join` can be repeated. `orchestrate.sh` and `validate.sh` do not wait for a machine that is off.

## It shuts down without its cluster

A worker that is not a `Ready` member of the cluster for 10 minutes powers itself off: after a start without the k3s server, and
when the server goes away later ([ADR 0036](../adr/0036-on-demand.md)). It warns on the screen and to everybody logged in. To debug, on the worker:

```sh
sudo homelab-worker-guard hold      # stay on until the next start
sudo homelab-worker-guard status    # joined or not, time left
sudo homelab-worker-guard release   # watch again
```

The server removes a worker that has been away for 3 minutes, so power it off as you like; only `worker.sh off` moves its
pods away first. Both are installed by `join`; for a worker from before, run `join` once more. Another wait:
`systemctl edit homelab-worker-guard` with `Environment=GUARD_MINUTES=20`.

## Run a pod there

Volumes live on the server, so the worker takes only pods that ask for it:

```yaml
spec:
  nodeSelector: {homelab.io/pool: worker}
  tolerations: [{key: homelab.io/worker, operator: Exists, effect: NoSchedule}]
```

Its pods are gone while it is off: a Deployment with this selector waits as `Pending` and starts again with the machine.

## When it fails

| It stops with | Do |
|---|---|
| "no Ubuntu at ..." | look at the machine's console. "disks with serial number ...: 0" means a wrong `disk_serial`; nothing was erased |
| the boot menu, or the old system, appears | the BMC's network boot did not work: `firmware` must match, and the BIOS must allow network boot on that card |
| "does not reach the cluster" | on the server `sudo nft list set inet homelab cluster_v4`; the pod `probe-<name>` is kept |
| "could not be emptied" | a pod without a controller, or a disruption budget: the message names it |
