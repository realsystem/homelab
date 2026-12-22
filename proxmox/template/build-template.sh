#!/usr/bin/env bash
# Build the cloud-init template on one Proxmox node, and install the vendor snippet there.
# Usage: build-template.sh [--dry-run] [--force] <vm-host-on-that-node>
# Safe to re-run: an existing template is kept unless --force.
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"

force=0 host=""
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --force) force=1 ;;
    -*) die "unknown option $arg" ;;
    *) host="$arg" ;;
  esac
done
[ -n "$host" ] || die "usage: $0 [--dry-run] [--force] <vm-host>"
need python3
load_vm "$host"

id="$C_TEMPLATE_VMID"
file="${C_IMAGE_URL##*/}"
cache=/var/lib/vz/template/cache
snippet_path="$(on_node pvesm path "${C_SNIPPET_STORAGE}:snippets/homelab-vendor.yaml" 2>/dev/null || true)"
snippet_path="${snippet_path:-/var/lib/vz/snippets/homelab-vendor.yaml}"

# Snippets must be an enabled content type on the storage (added, never replaced).
# shellcheck disable=SC2016  # awk fields, not shell variables
content="$(on_node awk -v s="$C_SNIPPET_STORAGE" \
  '$1 ~ /:$/ {cur=$2} cur==s && $1=="content" {print $2}' /etc/pve/storage.cfg 2>/dev/null || true)"
case ",$content," in
  *,snippets,*) ;;
  *) change_node pvesm set "$C_SNIPPET_STORAGE" --content "${content:+$content,}snippets" ;;
esac
change_node mkdir -p "$(dirname "$snippet_path")" "$cache"
if [ "$DRY_RUN" = 1 ]; then
  log "would install the vendor snippet at $snippet_path"
elif [ "$(hostname -s)" = "$VM_NODE" ]; then
  install -m 0644 "$PVE_DIR/template/vendor-data.cfg" "$snippet_path"
else
  ssh -o BatchMode=yes "$NODE_SSH" "cat > $(printf '%q' "$snippet_path")" < "$PVE_DIR/template/vendor-data.cfg"
fi

if on_node qm status "$id" >/dev/null 2>&1; then
  if [ "$force" != 1 ]; then
    log "template $id already exists on $VM_NODE; keeping it (--force rebuilds)"
    exit 0
  fi
  grep -qx 'template: 1' <<<"$(on_node qm config "$id")" || die "VMID $id is not a template; refusing to destroy it"
  change_node qm destroy "$id" --purge
fi

# Download and verify against the checksum list published beside the image.
change_node curl -fsSL --retry 3 -o "$cache/$file" "$C_IMAGE_URL"
change_node curl -fsSL --retry 3 -o "$cache/$file.SHA256SUMS" "${C_IMAGE_URL%/*}/SHA256SUMS"
change_node sh -c "cd '$cache' && grep -E '[ *]$file\$' '$file.SHA256SUMS' | sha256sum -c -"

change_node qm create "$id" --name ubuntu-cloudinit-template --ostype l26 --machine q35 \
  --cpu host --cores 2 --memory 2048 --scsihw virtio-scsi-single \
  --net0 "virtio,bridge=$C_MGMT_BRIDGE" --serial0 socket --vga serial0 \
  --agent enabled=1,fstrim_cloned_disks=1
change_node qm set "$id" --scsi0 "$C_VM_STORAGE:0,import-from=$cache/$file,discard=on,iothread=1,ssd=1"
change_node qm set "$id" --ide2 "$C_VM_STORAGE:cloudinit" --boot order=scsi0
change_node qm template "$id"
log "template $id ready on $VM_NODE"
