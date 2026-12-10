# 0014: LAN names, HTTPS from an internal CA, SSO at the Gateway

Status: accepted (SSO is a placeholder until an identity provider exists)
Relates to: 0003

## Decision
- **Names:** one wildcard DNS record `*.<homelab_lan_domain>` pointing at the Gateway's
  fixed IP, kept on your router or local DNS. Automating it (external-dns) would need
  write access to the router, which varies by model; a single static wildcard record
  never changes, so it is documented rather than automated. Verify warns when it is missing.
- **HTTPS:** cert-manager runs an internal CA (self-signed root, 10 years) and issues a
  wildcard certificate for the Gateway (90 days, auto-renewed). Plain HTTP redirects to
  HTTPS. Setting `homelab_lan_domain` switches the LAN layer from `http` to `https`.
  Public CAs (Let's Encrypt) would need a public domain and DNS API credentials; that is
  a possible later option, not the default.
- **SSO:** Envoy Gateway's built-in OIDC (`SecurityPolicy`) in front of an app's route,
  packaged as `platform/components/sso-oidc`. The identity provider itself (Pocket ID or
  Authentik) is an app to add later; until then the component is a template.

## Consequences
- Devices must trust the internal root once (RUNBOOKS.md).
- Apps attach HTTPRoutes to the `https` listener; the `http` listener only redirects.

## Revisit when
A public domain with a DNS API (use a public CA), or an identity provider in place (turn the SSO component on).
