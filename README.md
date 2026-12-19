# homelab

Software side of a single-node, bare-metal Kubernetes home lab (k3s on Ubuntu
Server 26.04 LTS), including a reusable telemetry ingest module.

Status: host layer and platform written, **not yet run on hardware**. See
[AUTOMATION.md](docs/AUTOMATION.md) section 12 for exactly what is verified.

## Quickstart

1. On your other machine: `age-keygen -pq=false -o age.key` (classic key; newer age versions default to post-quantum keys, which this setup does not accept). Keep it there; copy it to the server.
2. Install Ubuntu Server 26.04 LTS in UEFI mode on the NVMe only: 1 GB ESP, about
   100 GB root, **leave the rest unpartitioned**. With the LVM option, leave at least 100 GB
   unallocated in the volume group instead; the deploy then puts the fast pool on a logical volume. Do not touch the HDDs. Enable
   OpenSSH with your key.
3. On the server:

```
git clone https://github.com/realsystem/homelab && cd homelab
sudo install -d -m 0700 /etc/homelab
sudo install -m 0600 docs/instance.example.yml /etc/homelab/instance.yml
sudoedit /etc/homelab/instance.yml          # exposure mode, LAN range, gateway IP, watchdog
sudo HOMELAB_AGE_KEY_FILE=~/age.key TS_AUTHKEY=... TS_OAUTH_CLIENT_ID=... TS_OAUTH_CLIENT_SECRET=... ./deploy check
sudo HOMELAB_AGE_KEY_FILE=~/age.key TS_AUTHKEY=... TS_OAUTH_CLIENT_ID=... TS_OAUTH_CLIENT_SECRET=... ./deploy
```

The `TS_*` variables are needed only with `homelab_exposure: tailscale`. If the
HDDs hold old data, preflight stops and tells you; add `HOMELAB_ALLOW_WIPE=yes`
only if you intend to erase them. Keep a copy of `instance.yml` next to your age key.

The deploy summary lists what is still off: watchdog, alerts, UPS and off-site backup
stay as placeholders in `instance.yml` until you have the hardware (docs/HARDWARE.md).

| Command | Does |
|---|---|
| `./deploy check` | read-only preflight |
| `./deploy` | full bootstrap, idempotent |
| `./deploy status` | health report |
| `./deploy upgrade` | upgrade k3s to the pinned version; rolls back and alerts on failure |
| `./deploy drift` | read-only check that the host matches the repo (also nightly) |
| `./deploy restore-drill` | restore every backup into scratch space and check it (also quarterly) |
| `lab/lab.sh up \| verify \| down` | the platform in Docker on a laptop (Autonomy lab contract) |

## Docs

- [Design](docs/DESIGN.md), [Automation](docs/AUTOMATION.md), [Config reference](docs/CONFIG.md), [Runbooks](docs/RUNBOOKS.md)
- [Hardware to buy](docs/HARDWARE.md): UPS, NVMe with power-loss protection, off-site box, spare disk
- [Requirements](docs/REQUIREMENTS.md), [Telemetry ingest contract](docs/contracts/telemetry-ingest.md), [Conformance suite](tests/conformance/README.md)
- This host is the home hub of [Autonomy](https://github.com/realsystem/autonomy) (ADR 0020)
- [Telemetry ingest requirements](docs/requirements/telemetry-ingest.md)
- [Decision records](docs/adr/)

Rules in short: generic core in Git, instance values on the host
(`/etc/homelab/instance.yml`); nothing exposed by accident; no SaaS required;
secrets only as SOPS-encrypted files; pinned versions.
