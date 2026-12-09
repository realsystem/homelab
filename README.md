# homelab

Software side of a single-node, bare-metal Kubernetes home lab (k3s on Ubuntu
Server 26.04 LTS), including a reusable telemetry ingest module.

Status: design only. No code yet.

- [Design](docs/DESIGN.md)
- [Automation](docs/AUTOMATION.md)
- [Telemetry ingest requirements](docs/requirements/telemetry-ingest.md)
- [Decision records](docs/adr/)

Rules in short: generic core, specifics only in `examples/` and `clusters/`;
nothing on `0.0.0.0`; secrets only as SOPS-encrypted files; pinned versions.
