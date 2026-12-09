# homelab

Software side of a single-node, bare-metal Kubernetes home lab (k3s on Ubuntu
Server 26.04 LTS), including a reusable telemetry ingest module.

Status: host layer and platform written, **not yet run on hardware**. See
[AUTOMATION.md](docs/AUTOMATION.md) section 12 for exactly what is verified.

## Quickstart

1. Install Ubuntu Server 26.04 LTS on the NVMe only: 1 GB ESP, about 100 GB root,
   **leave the rest unpartitioned**. Do not touch the HDDs. Enable OpenSSH with your key.
2. On the server:

```
git clone https://github.com/realsystem/homelab && cd homelab
sudo TS_AUTHKEY=... TS_OAUTH_CLIENT_ID=... TS_OAUTH_CLIENT_SECRET=... ./deploy check   # read-only preflight
sudo TS_AUTHKEY=... TS_OAUTH_CLIENT_ID=... TS_OAUTH_CLIENT_SECRET=... ./deploy         # full deploy
```

If the HDDs hold old data, preflight stops and tells you; add
`HOMELAB_ALLOW_WIPE=yes` only if you intend to erase them. When it finishes,
copy `/etc/homelab/age.key` off the machine.

| Command | Does |
|---|---|
| `./deploy check` | read-only preflight |
| `./deploy` | full bootstrap, idempotent |
| `./deploy status` | health report |
| `./deploy upgrade` | upgrade k3s to the pinned version |

## Docs

- [Design](docs/DESIGN.md), [Automation](docs/AUTOMATION.md), [Config reference](docs/CONFIG.md)
- [Telemetry ingest requirements](docs/requirements/telemetry-ingest.md)
- [Decision records](docs/adr/)

Rules in short: generic core, specifics only in `ansible/inventory`, `clusters/`
and `examples/`; nothing exposed by accident; secrets only as SOPS-encrypted
files; pinned versions.
