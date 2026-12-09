# 0003: Private-by-default exposure

Status: proposed

## Decision
- Host firewall (nftables, own table) is default-deny inbound. Services we publish are bound
  to a private interface only. k3s's API and kubelet ports bind all addresses by design and are
  protected by the firewall, not by their bind address.
- k3s `servicelb` and Traefik disabled; NodePort addresses restricted.
- Ingest and Grafana are published only on the tailnet (Tailscale operator) or
  a WireGuard interface, behind vmauth bearer auth, with TLS.
- LAN exposure of other services is a separate, explicit opt-in gateway.

## Reasons
Sites always dial out and the server never connects in, so no public listener
is needed. A single private interface is easy to audit.

## Alternatives
- Generic ingress controller as the default front door: more surface for little
  gain. ingress-nginx was announced as retired in 2026; do not adopt it.
  Revisit with Gateway API only if a LAN gateway needs it.

## Consequences
Every service needs an explicit exposure decision in its module values.
