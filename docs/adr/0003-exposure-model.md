# 0003: Exposure: pluggable private path, opt-in LAN gateway

Status: accepted (revised in design review)

## Context
The requirements forbid any third-party SaaS in the core. Tailscale's
coordination service is SaaS, and when peers cannot connect directly their
(encrypted) traffic is relayed through Tailscale's servers. The first draft made
Tailscale mandatory. Separately, the box will host LAN services for the home.

## Decision
Two independent paths, both off by default:

1. **Private services** (telemetry ingest and anything else sites or admins reach
   from outside): `homelab_exposure` = `tailscale` | `wireguard` | `none`.
   - `tailscale`: host joins the tailnet; the Tailscale operator publishes
     Services with `loadBalancerClass: tailscale`.
   - `wireguard`: plain WireGuard on the host (netplan). Services get addresses
     from a MetalLB pool `private` that is never announced on the LAN; the host
     firewall drops traffic to that pool unless it arrived on the WireGuard
     interface. No third party involved.
   - `none`: nothing is reachable from outside the host.
   Modules never name a mode. They label a Service `homelab.io/expose=private`;
   the instance overlay adds the matching component from
   `platform/components/expose-private/<mode>`.
2. **LAN services**: `homelab_lan_enabled`. MetalLB (layer 2) announces a pool
   `lan` (autoAssign off) and Envoy Gateway runs one shared Gateway `lan` on a
   fixed LAN address. Apps attach HTTPRoutes to it.

Always: the host firewall (nftables, own table) is default-deny inbound; k3s
servicelb and Traefik are disabled; NodePorts bind only the primary address.

## Reasons
- Keeps the core free of SaaS while letting this instance use Tailscale.
- One shared LAN Gateway keeps LAN exposure in one auditable place.
- MetalLB ignores Services with another load-balancer class, so the tailnet and
  LAN paths cannot collide.

## Alternatives
- ingress-nginx: retired upstream; not adopted.
- Headscale (self-hosted Tailscale coordination): possible later as a fourth
  mode; not needed now.
- Traefik in Gateway mode instead of Envoy Gateway: also fine; Envoy Gateway
  chosen for its EnvoyProxy resource, which sets the MetalLB address cleanly.

## Consequences
- The k3s API (6443) and kubelet (10250) bind all addresses by design; the host
  firewall is the control for them.
- WireGuard mode needs a UDP port forward on the router for sites to dial in.
- The LAN Gateway is plain HTTP until a certificate source is added
  (cert-manager with an internal CA is the planned follow-up).

## Revisit when
A service that must be reachable from the internet, a fourth exposure mode (Headscale), or a second LAN gateway.

## Revision history
- 2026-12-08: decision text edited in place during the design review, before the
  supersede-only rule (ADR 0021) existed. From now on, changes come as a new ADR.
