# pxe_standby

A second network boot server for the day the main one (role [pxe_server](../pxe_server/README.md)) is gone ([ADR 0041](../../../../docs/adr/0041-standby-boot-server.md)).
It holds a copy of the menu, the loaders and the installers, and **stays silent while the main server answers**.

```yaml
- hosts: homelab_boot_standby
  become: true
  roles:
    - role: realsystem.homelab.pxe_standby
      homelab_pxe_standby_primary: boot-1        # inventory host with the role pxe_server
```

All options: [`meta/argument_specs.yml`](meta/argument_specs.yml).

- **Machine:** Ubuntu or Debian with systemd, any architecture, on the same network segment as the main server, not a k3s server.
  Disk: as much as the main server's installers need, plus 1 GB.
- **Taking over:** every 20 seconds it asks the main server for the menu and for a boot answer, as a machine's firmware would. After
  9 failures in a row (about 3 to 5 minutes) it answers itself. One good answer, and it is silent again.
- **The copy:** each run compares the list of files with the main server and fetches what changed over HTTP. Each file must have the
  SHA-256 that the main server names over its SSH connection. Without the main server a run keeps the copy it has.
- **Not copied:** unattended installs (ADR 0033). Arming a machine is possible on the main server only.
- **Ports:** UDP 67, 69 and 4011, TCP as on the main server (8069). This role does not touch the firewall; on the main server UDP 4011
  and the TCP port must be open for this machine.
- **On the machine:** `homelab-pxe-standby status` says who answers, `sudo homelab-pxe-standby check` reads the whole copy and compares it.
  Log: `journalctl -u homelab-pxe-standby`.
- **Switching the main server's network boot off on purpose** makes the standby answer. Stop it too: `sudo systemctl disable --now homelab-pxe-standby`, then `sudo systemctl stop homelab-pxe-standby-answer`.
