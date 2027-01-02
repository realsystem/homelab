# 0041: A standby network boot server that is silent while the main one answers

Status: proposed
Relates to: 0028, 0029, 0033, 0039

## Context

The installers for every machine come from one network boot server (ADR 0029). If that machine is the one that broke, there is nothing to
reinstall it from. Two servers that both answer are no solution: a machine takes whichever answer comes first, and one that is armed for an
unattended install (ADR 0033) could get the menu of the other.

## Decision

- A role of the collection, `pxe_standby`, sets up a second machine: the same menu with its own address, the same loaders and installers.
- **Silent by default.** The web server with the files always runs, as nobody is sent to it. The part that answers booting machines (proxy
  DHCP and TFTP) is not enabled at boot; only a watcher starts and stops it.
- **The watcher asks both things a booting machine needs,** the menu and a boot answer on UDP 4011. Nine failures in a row start the
  standby, one success stops it. The pause is there so that a restart or a deploy of the main server does not count.
- **Files are compared, not trusted.** They come over plain HTTP, and each must match the checksum read over the main server's SSH connection.
- **No unattended installs from the standby.** Their files carry the main server's address and the answers of one machine.
- The role does not wrap `./deploy`, unlike the others: that needs Ubuntu and unpacks the ISOs, which a small computer should not have to do.

## Consequences

- For up to about 20 seconds after the main server returns, both answer. Both menus boot the local disk by default, so the worst case is
  that an armed machine boots its disk and has to be armed again.
- If the standby loses the network it takes over and finds nobody to answer.
- The templates exist twice; CI `pxe-standby` compares their results.

## Revisit when

- Unattended installs are needed while the main server is down.
- There is a third boot server, or one on another network segment.
