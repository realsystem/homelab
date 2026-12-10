# Hardware to buy

Evidence tags (ADR 0021): [R] external source listed at the end, [A] not yet checked on
this hardware, [D] recommendation of this design.

What the software assumes, in priority order. Prices are rough (late 2026, USD) and
change; check before buying. Nothing here is required for the first deploy, but items
1 to 4 close real failure modes the software cannot fix alone.

## 1. UPS with a USB data port (highest value)

**Why:** power cuts are the most common cause of corruption and of a box that stays off.
With a UPS and NUT (`homelab_ups_enabled: true`) the host shuts down cleanly on low
battery, k3s stops pods gracefully, and you get ntfy alerts on power events.

- **Pick:** CyberPower CP1500PFCLCD (1500VA/1000W, pure sine, NUT `usbhid-ups`), about $240. [R]
- **Alternatives:** APC Back-UPS Pro BR1500MS2 (about $300); rack: CyberPower CP1500PFCRM2U (2U, about $360).
- **Must have:** pure sine output (server PSUs with active PFC can drop out on simulated
  sine), a USB data port. Size for about 2x the box's draw; an X10 with four HDDs is
  typically 80-150 W.
- After install: plug the USB cable into the server, set `homelab_ups_enabled: true`,
  run `./deploy`, then `upsc ups@localhost` should show `ups.status: OL`.

## 2. NVMe SSD with power-loss protection (boot + fast pool)

**Why:** the fast pool holds the TSDB and etcd. Consumer NVMe drives can lose or corrupt
recent writes on power loss; drives with power-loss protection (PLP) flush from
on-board capacitors.

- **Pick:** Kingston DC2000B, M.2 2280, PCIe 4.0, hardware PLP, 0.4 DWPD, 5-year warranty.
  480 GB is enough (OS ~100 GB + fast pool); 960 GB gives room for more apps. [R]
  On an X10 board it runs at PCIe 3.0 speed, which is plenty.
- Alternative with PLP: Micron 7450 PRO (M.2 22110; check the adapter fits 110 mm).
- **Second drive (later):** a second identical drive lets the fast pool become a mirror.
  The current automation uses one NVMe; mirror support is a planned change, so buy the
  second drive only when you want that.

## 3. PCIe adapter for the NVMe

- **One drive:** any passive M.2 NVMe to PCIe x4 adapter (no bifurcation needed). Put it in
  a CPU-attached slot.
- **Two drives:** two single adapters in two slots is the simplest. A dual card
  (Supermicro AOC-SLG3-2M2) needs the slot bifurcated (x4x4) in the BIOS, and some X10
  BIOS versions only enumerate the first drive on third-party cards [R]. Check your exact
  board's manual before buying a dual card. Whether this board boots from NVMe: [A].
- **Boot:** update the X10 BIOS first. If it still will not boot from NVMe, keep `/boot` and
  the ESP on a small USB stick or SATA SSD (see DESIGN section 2).

## 4. Off-site backup target (one small box, not at home)

**Why:** fire, theft, a PSU that kills every disk, or ransomware takes the server, its
replica and its backups together. And the heartbeat needs a receiver on *another* device;
if that device is off-site it also notices a home power or internet outage.

- **Pick:** a used mini PC (or Raspberry Pi 5 with a USB SSD) plus a 4-8 TB external CMR
  disk, at a friend's or family member's place, on your tailnet. About $150-300.
- **Run on it:** `rest-server --append-only` (restic target that the server cannot delete
  from, which protects against ransomware) and ntfy (for `homelab_ntfy_url`).
- **Heartbeat receiver: nothing to buy.** Use edge_server's off-site Uptime Kuma
  (`edge_server/ops/monitor`, a small cloud VM you already run) with one more push monitor
  for this host (ADR 0019, RUNBOOKS.md).
- Then set in `/etc/homelab/instance.yml`: `homelab_offsite_enabled: true`,
  `homelab_offsite_repository: rest:http://<box>:8000/homelab`, a long
  `homelab_offsite_password`, `homelab_ntfy_url`, `homelab_ntfy_topic`.

## 5. A cold-spare HDD

**Why:** with four used 2 TB disks, a disk failure is the most likely event. A spare on
the shelf turns it into a 10-minute swap instead of a week running degraded.

- 2 TB or larger, **CMR** (not SMR: SMR drives resilver extremely slowly in ZFS).
  Check your existing disks too; some WD Red 2-6 TB "EFAX" models are SMR.
- Burn it in before you need it: `smartctl -t long`, then `badblocks -wsv` (destroys data).
- Label each drive tray with the disk's serial so you pull the right one.

## 6. Optional

- **Managed switch with VLANs** to keep the BMC/IPMI port off the main LAN. Without it:
  leave the IPMI port unplugged except when you need it.
- **Larger HDDs later:** replace both disks of one mirror pair (one at a time) to grow
  the bulk pool; see RUNBOOKS.md.

## Sources

- UPS picks and NUT support: computingforgeeks.com/best-ups-for-homelab-nas,
  bitdoze.com/best-ups-for-home-server
- Kingston DC2000B: kingston.com/datasheets/SEDC2000B_us.pdf
- Supermicro bifurcation and AOC-SLG3-2M2: supermicro.com FAQ 25073, 26593, 45053
