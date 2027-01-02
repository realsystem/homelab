# 0040: Settings are pulled from every machine and device into one encrypted store

Status: proposed
Relates to: 0012, 0026, 0037, 0039

## Context

The cluster backs itself up (0012, 0026), and VMs have a backup server (0037). Nothing covered the rest of a home: other servers, the hypervisor
itself, the storage system's settings, switches, power distribution. Most of these cannot run a backup program. Copies were made by hand, in the
clear, and nobody noticed when one was missing.

## Decision

- Role `backup` in the collection `realsystem.homelab`. The controller **pulls** over SSH; a machine needs Python and nothing stays on it.
- **One collector** (`files/collect.py`, standard library only) for files, SQLite databases, the output of commands, switches and SNMP. What to save is data
  in the inventory, so a new device needs no new code.
- **Consistent or refused.** Databases are copied through SQLite. An item without its required files, with a damaged database, or with a switch listing that
  stops in the middle is not stored at all. An older good backup is worth more than a new bad one.
- **restic** holds the result: encrypted, deduplicated, already used here (0012). One snapshot for each item.
- **The second copy is append-only.** The other machine forces `rclone serve restic --append-only` on the key that fills it. A controller that is taken over
  cannot delete the history with that key.
- **The store decides what is saved**, not the run. Age is measured on the newest snapshot, so a backup that silently stopped is noticed. Off is an excuse
  only for machines that may be off, and only as long as their last backup is young enough.
- **Room is checked before anything is written**: on the machine, where files arrive, next to the store and next to the second copy. The machine with the second
  copy answers one more question, `space`; its key still can do nothing else. Each snapshot carries its size, so the report shows growth without another database.
- **Restoring writes into a folder**, never onto a machine. What goes where is a decision for a person, or for the deploy.
- Nothing is ever forced: no machine is cut off, no console in use is touched, and a switch receives only commands that show something.

## Alternatives

- *A backup agent on each machine* (restic, Borg): each would hold the password of a store, and switches cannot run one.
- *Oxidized or RANCID for switches*: a second tool, store and schedule for a few devices; serial consoles are not their strength.
- *Proxmox Backup Server for everything* (0037): saves whole VMs, not physical machines or switches. It stays the answer for VMs.
- *Kopia*: as good as restic for this. restic was here already.
- *Plain archives in git*: the files hold passwords.

## Consequences

- The password of the store opens the passwords of everything. It must exist on paper: without it both copies are unreadable.
- The second copy only grows. Thinning it out is a manual step on that machine. Settings are small: tens of MB a year.
- Whoever has administrator rights on the machine with the second copy can delete it. A copy in another building is still wanted.
- An SNMP dump is for looking things up, it cannot be loaded back.

## Revisit when

- Data, not only settings, should go the same way; then look at sizes and at application-consistent snapshots again.
- A second administrator needs to restore without the store's password.
