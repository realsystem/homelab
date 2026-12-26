#!/usr/bin/env bash
# The TrueNAS VM. Run as root on its Proxmox node. Settings: TRUENAS_* in proxmox/.env.
# Usage: vm.sh [--dry-run] create | attach
#   create  make the VM with an empty boot disk; it starts from the network boot menu
#   attach  hand the controllers in TRUENAS_HOSTPCI to the VM. The VM must be off.
#           Do this after the installation, so that the installer sees only the boot disk.
# Both can be repeated: what is already there is left alone.
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
if [ "${1:-}" = "--dry-run" ]; then DRY_RUN=1; shift; fi
export DRY_RUN
id="${TRUENAS_VMID:?set TRUENAS_VMID in proxmox/.env}"
name="${TRUENAS_NAME:-truenas}"
storage="${TRUENAS_STORAGE:-local-lvm}"
need qm

exists() { qm status "$id" >/dev/null 2>&1; }
config() { qm config "$id" 2>/dev/null || true; }
ours() { grep -qx "name: $name" <<<"$(config)" || die "VM $id is not called $name; check TRUENAS_VMID"; }

create() {
  if exists; then ours; log "VM $id exists; left as it is"; return; fi
  run qm create "$id" --name "$name" --ostype l26 --machine q35 --bios ovmf \
    --efidisk0 "$storage:1,efitype=4m,pre-enrolled-keys=0" --cpu host --cores "${TRUENAS_CORES:-4}" \
    --memory "${TRUENAS_MEMORY_MB:-16384}" --balloon 0 --scsihw virtio-scsi-single \
    --scsi0 "$storage:${TRUENAS_DISK_GIB:-32},discard=on,iothread=1,ssd=1,serial=truenas-boot" \
    --net0 "virtio${TRUENAS_MAC:+=$TRUENAS_MAC},bridge=${TRUENAS_BRIDGE:-vmbr0}" --serial0 socket --agent 1 --boot 'order=scsi0;net0' \
    --onboot "${TRUENAS_ONBOOT:-1}" --startup order=1,up=120,down=180
  log "next: qm start $id, install TrueNAS from the network boot menu, then: $0 attach"
}

attach() {
  local entry addr cfg slot n=0
  [ -n "${TRUENAS_HOSTPCI:-}" ] || die "set TRUENAS_HOSTPCI in proxmox/.env (see: host/20-passthrough.sh report)"
  exists || die "VM $id does not exist; run 'create' first"
  ours
  cfg="$(config)"
  for entry in $TRUENAS_HOSTPCI; do # address[,option=value...]
    addr="${entry%%,*}"
    [[ "$addr" =~ ^[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]$ ]] || die "not a full PCI address: $addr"
    if grep -qE "^hostpci[0-9]+: ${addr//./\\.}(,|\$)" <<<"$cfg"; then log "$addr is already attached"; continue; fi
    [ "$(qm status "$id")" = "status: stopped" ] || die "shut VM $id down first: qm shutdown $id"
    "$PVE_DIR/host/20-passthrough.sh" bind "$addr" # refuses a controller that the host needs
    while grep -q "^hostpci$n:" <<<"$cfg"; do n=$((n + 1)); done
    slot="hostpci$n"
    run qm set "$id" "--$slot" "$addr,pcie=1${entry#"$addr"}"
    cfg+=$'\n'"$slot: $addr"
  done
}

case "${1:-}" in
  create | attach) "$1" ;;
  *) die "usage: $0 [--dry-run] create | attach" ;;
esac
