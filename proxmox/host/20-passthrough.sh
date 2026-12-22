#!/usr/bin/env bash
# Run as root on the Proxmox node that hosts the server VM.
# Usage: 20-passthrough.sh report
#        20-passthrough.sh [--dry-run] bind <pci-address>
# "report" lists storage controllers, their IOMMU group and the disks behind them.
# "bind" hands one controller to vfio-pci, only when that cannot hurt the host.
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
if [ "${1:-}" = "--dry-run" ]; then DRY_RUN=1; shift; fi
export DRY_RUN

group_of() { basename "$(readlink -f "/sys/bus/pci/devices/$1/iommu_group")"; }
disks_of() {
  local d
  for d in /sys/block/sd* /sys/block/nvme*; do
    [ -e "$d" ] || continue
    if [[ "$(readlink -f "$d/device")" == *"/$1/"* ]]; then basename "$d"; fi
  done
}

case "${1:-report}" in
  report)
    [ -d /sys/kernel/iommu_groups/0 ] || die "IOMMU is off: enable VT-d in the BIOS"
    for dev in /sys/bus/pci/devices/*; do
      class="$(cat "$dev/class")"
      case "$class" in 0x01*) ;; *) continue ;; esac
      a="$(basename "$dev")"
      printf '%s group=%s disks=[%s] group-members=[%s]\n' "$a" "$(group_of "$a")" \
        "$(disks_of "$a" | tr '\n' ' ')" "$(cd "$dev/iommu_group/devices" && echo *)"
    done
    ;;
  bind)
    addr="${2:?pci address, e.g. 0000:00:11.4}"
    need driverctl lsblk
    for other in "/sys/bus/pci/devices/$addr/iommu_group/devices/"*; do
      o="$(basename "$other")"
      [ "$o" = "$addr" ] && continue
      case "$(cat "$other/class")" in
        0x06*) ;; # bridges are fine
        *) die "$addr shares its IOMMU group with $o; use disk_passthrough instead (do not use ACS override)" ;;
      esac
    done
    for disk in $(disks_of "$addr"); do
      if [ -n "$(lsblk -nro MOUNTPOINTS "/dev/$disk" | tr -d '[:space:]')" ]; then die "/dev/$disk is mounted on this host"; fi
      if grep -q LVM2_member <<<"$(lsblk -nro FSTYPE "/dev/$disk")"; then die "/dev/$disk is an LVM volume of this host"; fi
      if grep -qE "/dev/${disk}p?[0-9]*[[:space:]]" <<<"$(zpool status -LP 2>/dev/null || true)"; then
        die "/dev/$disk belongs to a pool imported on this host; export it first"
      fi
    done
    run driverctl set-override "$addr" vfio-pci
    ;;
  *) die "usage: $0 report | [--dry-run] bind <pci-address>" ;;
esac
