#!/usr/bin/env bash
# Run as root on each Proxmox node. Packages, storage bridge, VPI port type, BMC policy.
# Does not edit vmbr0 (the installer made it) and does not touch the boot loader.
# Without STORAGE_NIC (one bond under vmbr0) it leaves the network alone.
# Usage: 10-host-prep.sh [--dry-run]
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
if [ "${1:-}" = "--dry-run" ]; then DRY_RUN=1; fi
[ "$DRY_RUN" = 1 ] || [ "$(id -u)" = 0 ] || die "run as root on the Proxmox node"

STORAGE_BRIDGE="${STORAGE_BRIDGE:-vmbr10}"
STORAGE_MTU="${STORAGE_MTU:-9000}"

# write_file PATH CONTENT: only when different. Returns 1 if nothing changed.
write_file() {
  if [ -f "$1" ] && [ "$(cat "$1")" = "$2" ]; then return 1; fi
  if [ "$DRY_RUN" = 1 ]; then
    printf '+ write %s:\n%s\n' "$1" "$2"
  else
    printf '%s\n' "$2" > "$1"
  fi
}

missing=""
for p in ipmitool ethtool driverctl python3-yaml jq snmp; do
  dpkg -s "$p" >/dev/null 2>&1 || missing="$missing $p"
done
if [ -n "$missing" ]; then
  run apt-get update -qq
  # shellcheck disable=SC2086
  run env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $missing
fi

if [ "${MLX4_FORCE_ETH:-0}" = 1 ]; then
  if write_file /etc/modprobe.d/mlx4-homelab.conf "options mlx4_core port_type_array=2"; then
    run update-initramfs -u
    log "reboot this node for the port type to apply"
  fi
fi

storage_bridge() {
local driver method iface
driver="$(ethtool -i "$STORAGE_NIC" 2>/dev/null | awk '/^driver:/{print $2}' || true)"
case "$driver" in
  "") log "warning: could not read the driver of $STORAGE_NIC; check the name with: ip -br link" ;;
  *) log "$STORAGE_NIC uses driver $driver" ;;
esac

method=manual
[ -z "${STORAGE_HOST_CIDR:-}" ] || method=static
iface="auto $STORAGE_NIC
iface $STORAGE_NIC inet manual
    mtu $STORAGE_MTU

auto $STORAGE_BRIDGE
iface $STORAGE_BRIDGE inet $method
${STORAGE_HOST_CIDR:+    address $STORAGE_HOST_CIDR
}    bridge-ports $STORAGE_NIC
    bridge-stp off
    bridge-fd 0
    bridge-vlan-aware yes
    bridge-vids 2-4094
    mtu $STORAGE_MTU"

if grep -qE "^iface $STORAGE_NIC " /etc/network/interfaces 2>/dev/null; then
  log "$STORAGE_NIC is already defined in /etc/network/interfaces; remove that stanza first"
  [ "$DRY_RUN" = 1 ] || exit 1
fi
grep -qE '^source /etc/network/interfaces.d/\*' /etc/network/interfaces 2>/dev/null \
  || log "warning: /etc/network/interfaces does not source interfaces.d; add: source /etc/network/interfaces.d/*"
if write_file "/etc/network/interfaces.d/$STORAGE_BRIDGE" "$iface"; then
  run ifreload -a
fi
}
if [ -n "${STORAGE_NIC:-}" ]; then storage_bridge; else log "STORAGE_NIC is empty: no storage bridge"; fi

if [ "${MANAGE_BMC_POWER_POLICY:-1}" = 1 ] && [ -e /dev/ipmi0 ]; then
  grep -q 'Power Restore Policy *: *always-on' <<<"$(ipmitool chassis status)" \
    || run ipmitool chassis policy always-on
fi

grep -qw 'iommu=pt' /proc/cmdline || log "note: add iommu=pt to the kernel command line (docs/proxmox/HOST.md)"
[ -z "${STORAGE_NIC:-}" ] || log "check jumbo frames from here: ping -M do -s $((STORAGE_MTU - 28)) <peer>"
log "done"
