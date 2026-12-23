#!/usr/bin/env bash
# Create, inspect and remove the K3s VMs described in the inventory.
# Usage: vm.sh [--dry-run] create|status <host|all>
#        vm.sh [--dry-run] destroy|rebuild <host> --yes [--unprotect]
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"

yes=0 unprotect=0 verb="" target=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --yes) yes=1 ;;
    --unprotect) unprotect=1 ;;
    -*) die "unknown option $arg" ;;
    *) if [ -z "$verb" ]; then verb="$arg"; else target="$arg"; fi ;;
  esac
done
if [ -z "$verb" ] || [ -z "$target" ]; then die "usage: $0 [--dry-run] create|status|destroy|rebuild <host|all>"; fi
need python3

exists() { on_node qm status "$VM_ID" >/dev/null 2>&1; }
config() { on_node qm config "$VM_ID" 2>/dev/null || true; }
# attached PATTERN: whether a config line of this VM matches (extended regex).
attached() { grep -qE "$1" <<<"$(config)"; }
# next_slot KIND: the first free scsiN/hostpciN. Remembers what this run handed out, so a dry
# run, where nothing is really attached, prints distinct slots too.
taken=""
next_slot() {
  local n=0
  if [ "$1" = scsi ]; then n=1; fi # scsi0 is the OS disk
  while has_key "$1$n" || [[ "$taken" == *" $1$n "* ]]; do n=$((n + 1)); done
  slot="$1$n" taken="$taken $1$n "
}
has_key() { grep -q "^$1:" <<<"$(config)"; }

create() {
  local cfg="" keyfile remote_key entry size serial path slot=""
  taken=""
  if exists; then
    cfg="$(config)"
    grep -qx "name: $VM_HOST" <<<"$cfg" || die "VMID $VM_ID on $VM_NODE belongs to another VM"
    log "$VM_HOST exists; reapplying settings"
  else
    change_node qm clone "$C_TEMPLATE_VMID" "$VM_ID" --name "$VM_HOST" --full 1 --storage "$C_VM_STORAGE"
  fi

  keyfile="${C_SSH_PUBLIC_KEY_FILE/#\~/$HOME}"
  [ -r "$keyfile" ] || die "SSH public key not readable: $keyfile"
  remote_key="/root/.homelab-$VM_ID.pub"
  if [ "$DRY_RUN" = 1 ]; then
    log "would copy $keyfile to $VM_NODE:$remote_key"
  elif [ "$(hostname -s)" = "$VM_NODE" ]; then
    install -m 0600 "$keyfile" "$remote_key"
  else
    ssh -o BatchMode=yes "$NODE_SSH" "cat > $remote_key" < "$keyfile"
  fi

  # balloon=0: PCI passthrough pins guest memory, and etcd dislikes reclaim.
  change_node qm set "$VM_ID" --cores "$VM_CORES" --memory "$VM_MEMORY" --balloon 0 --cpu host \
    --onboot 1 ${VM_STARTUP:+--startup "$VM_STARTUP"} --tags "homelab;k3s-$VM_ROLE" --watchdog model=i6300esb,action=reset
  change_node qm set "$VM_ID" --ciuser "$C_ADMIN_USER" --sshkeys "$remote_key" --ciupgrade 0 \
    --cicustom "vendor=$C_SNIPPET_STORAGE:snippets/homelab-vendor.yaml" \
    --nameserver "$C_NAMESERVERS" ${C_SEARCHDOMAIN:+--searchdomain "$C_SEARCHDOMAIN"} \
    --ipconfig0 "ip=$VM_IP,gw=$C_GATEWAY"
  # Keep an existing NIC (and its MAC address); add only what is missing.
  if [ -z "$cfg" ]; then
    change_node qm set "$VM_ID" --net0 "virtio,bridge=$C_MGMT_BRIDGE"
  fi
  if [ -n "$VM_STORAGE_IP" ]; then
    has_key net1 || change_node qm set "$VM_ID" --net1 \
      "virtio,bridge=$C_STORAGE_BRIDGE${VM_STORAGE_VLAN:+,tag=$VM_STORAGE_VLAN},mtu=$C_STORAGE_MTU"
    change_node qm set "$VM_ID" --ipconfig1 "ip=$VM_STORAGE_IP"
  fi

  # Grow only: shrinking is not possible, and Proxmox refuses it.
  if ! grep -q "^scsi0:.*size=${VM_OS_GIB}G" <<<"$cfg"; then
    change_node qm disk resize "$VM_ID" scsi0 "${VM_OS_GIB}G"
  fi

  # Found by serial or path, not by position: reordering or adding to the inventory must never
  # attach the same physical disk twice. Nothing is detached here; do that by hand.
  for entry in $VM_EXTRA_DISKS; do
    size="${entry%%:*}" serial="${entry#*:}"
    attached "^scsi[0-9]+:.*,serial=$serial(,|\$)" && continue
    next_slot scsi
    change_node qm set "$VM_ID" "--$slot" "$C_VM_STORAGE:$size,serial=$serial,discard=on,iothread=1,ssd=1"
  done
  for path in $VM_PASSTHROUGH; do
    attached "^scsi[0-9]+: ${path//./\\.}(,|\$)" && continue
    next_slot scsi
    change_node qm set "$VM_ID" "--$slot" "$path,backup=0"
  done
  for path in $VM_HOSTPCI; do
    attached "^hostpci[0-9]+: ${path//./\\.}(,|\$)" && continue
    next_slot hostpci
    change_node qm set "$VM_ID" "--$slot" "$path,pcie=1"
  done

  # Pinning: never an HA resource (we do not add one); protect the stateful VM.
  if [ "$VM_ROLE" = server ]; then
    change_node qm set "$VM_ID" --protection 1
  fi
  if ! grep -q running <<<"$(on_node qm status "$VM_ID" 2>/dev/null || true)"; then
    change_node qm start "$VM_ID"
  fi
}

destroy() {
  [ "$yes" = 1 ] || [ "$DRY_RUN" = 1 ] || die "destroy needs --yes: the VM's virtual disks (fast pool, etcd) are deleted"
  if ! exists; then
    log "$VM_HOST does not exist"
    return 0
  fi
  grep -qx "name: $VM_HOST" <<<"$(config)" || die "VMID $VM_ID is not $VM_HOST; refusing"
  if grep -qx 'protection: 1' <<<"$(config)"; then
    [ "$unprotect" = 1 ] || die "$VM_HOST is protected; add --unprotect"
    change_node qm set "$VM_ID" --protection 0
  fi
  change_node qm shutdown "$VM_ID" --timeout 240 --forceStop 1
  change_node qm destroy "$VM_ID" --purge --destroy-unreferenced-disks 0
  log "a rebuilt VM has new SSH host keys: ssh-keygen -R ${VM_IP%/*}"
}

if [ "$target" = all ]; then
  [ "$verb" = create ] || [ "$verb" = status ] || die "'all' works with create and status only"
  hosts="$(inv hosts)"
else
  hosts="$target"
fi

for h in $hosts; do
  load_vm "$h"
  case "$verb" in
    create) create ;;
    status) printf '%s (%s/%s): ' "$h" "$VM_NODE" "$VM_ID"; on_node qm status "$VM_ID" 2>/dev/null || echo absent ;;
    destroy) destroy ;;
    rebuild) destroy; create ;;
    *) die "unknown verb $verb" ;;
  esac
done
