# 0038: blindvault delivers secrets to hosts, outside the k3s core

Status: proposed
Relates to: 0004, 0010

## Context

0010 decided against a secrets server in the core: it starts sealed, and it must be healthy before everything that
needs secrets. Hosts outside k3s now also need secrets that can be changed and withdrawn centrally, and SOPS with
Flux does not reach them. [blindvault](https://github.com/realsystem/blindvault) stores only ciphertext, so its
server has nothing to unseal.

## Decision

- 0010 stands for the core: SOPS with age, decrypted by Flux. Nothing in k3s, Flux or the host layer may need
  blindvault in order to start.
- blindvault may deliver secrets to services on hosts outside the core. It runs outside k3s, on two always-on
  machines: a primary and a standby that agents switch to by themselves.
- Every secret in blindvault also has a copy in SOPS or the offline vault.
- What blindvault needs to start (TLS keys, host keys) and its admin, CA and recovery keys are never stored in it.

## Alternatives

- *SOPS files copied to each host*: no central withdrawal, and no record of who fetched what.
- *OpenBao*: starts sealed, the reason given in 0010.

## Consequences

- blindvault has had no independent security audit. The SOPS copy also covers the case that it must be dropped.
- After a power cut, services that use it wait until one of the two servers is up.
- Certificates last a year and need renewing; the programs warn 30 days ahead.

## Revisit when

- A workload inside k3s should take its secrets from blindvault.
- The week-long trial with a test secret fails, or an outside review finds a design fault.
