# backup

Encrypted, checked backups of settings: pulled from Linux machines, switches (serial or telnet) and SNMP devices into one
[restic](https://restic.net) store on the controller, with a second copy that the backup cannot delete.
Why it is built this way: [ADR 0040](../../../../docs/adr/0040-pull-backups.md).

| `tasks_from` | Where | Does |
|---|---|---|
| `store` | controller, once, first | opens the store; makes it if the folder is empty |
| `wake` | each machine | switches on what is off and has `backup_power` |
| (none) | each machine | collects, fetches and stores its items |
| `sleep` | each machine | switches off again what `wake` switched on |
| `finish` | controller, once, last | retention, second copy, report, message; fails if anything is not as it must be |
| `target` | machine with the second copy | account, folder, and a key that can only add |
| `check` | controller | reads every byte of both copies back |
| `restore` | controller | unpacks one item into a folder, never onto a machine |

A complete play is in [ansible/examples/backup.yml](../../../examples/backup.yml). The controller needs `restic`, the second machine gets `rclone` from its distribution.

## What counts as saved

An item is stored only if the collector could read everything, found every file in `required` with content, and every text in `contains`.
SQLite databases are copied through SQLite and pass its integrity check, also while the program writes. A switch listing must end at the prompt, without a page notice in it.
The report looks at what the store holds, not at what the run says about itself:

| State | Means |
|---|---|
| saved | the newest backup is young enough |
| off | the machine may be off (`on_demand`) and is; its last backup is young enough |
| failed | this run could not save it; the reason is in the report |
| too old, never saved | as it says, also if the machine is off |

Everything but "saved" and "off" makes the run fail. So does an incomplete second copy.

## Items

```yaml
backup_items:
  app: {paths: [/opt/app], exclude: ['*.log'], required: [/opt/app/settings.yml]}
  cluster: {prepare: 'dump-tool > $OUT/dump', required: [dump]}
  switch: {cli: {serial: '/dev/serial/by-id/*ABC*', enter: [enable], commands: {running.txt: show running-config}, leave: [disable]}, required: [running.txt]}
  pdu: {snmp: {host: 192.0.2.9, community: "{{ secret }}", roots: [1.3.6.1.2.1.1]}}   # to look things up, cannot be loaded back
```

Only commands that show something are sent to a switch. A serial port that somebody uses is left alone.

## More than one controller

Two computers may run the backup, each with a store of its own, the same password and the same second copy. A run fetches what the other one saved later.
Give the controller's own entry a `backup_name` that differs, or their keys would be mixed up.

## Limits

- The second copy protects against a lost or taken-over controller only as far as its login goes: whoever also has administrator rights on that machine can delete it.
- The second copy is never thinned out by a backup, because it cannot delete. Do that on the machine itself, with the store's password.
- A backup holds passwords and keys of everything. The store is encrypted; a restored folder is not.
