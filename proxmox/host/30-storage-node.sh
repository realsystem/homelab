#!/usr/bin/env bash
# Run as root on the storage node. Creates datasets and NFS exports on an EXISTING pool.
# It never creates or destroys a pool. Usage: 30-storage-node.sh [--dry-run]
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
if [ "${1:-}" = "--dry-run" ]; then DRY_RUN=1; fi
pool="${NAS_POOL:?set NAS_POOL in proxmox/.env}"
[ "$DRY_RUN" = 1 ] || zpool list -H "$pool" >/dev/null || die "pool $pool not imported"

ensure() { # ensure DATASET key=value...
  local ds="$1" kv
  shift
  zfs list -H "$ds" >/dev/null 2>&1 || run zfs create -p "$ds"
  for kv in "$@"; do
    [ "$(zfs get -H -o value "${kv%%=*}" "$ds" 2>/dev/null || true)" = "${kv#*=}" ] || run zfs set "$kv" "$ds"
  done
}
share() { # share "client client" options
  local c out=""
  for c in $1; do out="${out:+$out }rw=$c"; done
  printf '%s,%s' "${out// /,}" "$2"
}

dpkg -s nfs-kernel-server >/dev/null 2>&1 || run apt-get install -y -qq nfs-kernel-server

ensure "$pool/iso" compression=zstd recordsize=1M          # ISOs and cloud images
ensure "$pool/vmdata" compression=zstd                     # zvols for VMs on this node
ensure "$pool/backups" compression=zstd recordsize=1M
ensure "$pool/backups/vzdump" recordsize=1M
ensure "$pool/k8s-nfs" compression=zstd recordsize=128K atime=off

# The CSI driver creates one directory per volume as root, hence no_root_squash:
# keep the client list to the exact nodes.
if [ -n "${NAS_NFS_CLIENTS:-}" ]; then
  ensure "$pool/k8s-nfs" "sharenfs=$(share "$NAS_NFS_CLIENTS" no_root_squash,no_subtree_check)"
fi
if [ -n "${NAS_BACKUP_CLIENTS:-}" ]; then
  ensure "$pool/backups/vzdump" "sharenfs=$(share "$NAS_BACKUP_CLIENTS" no_root_squash,no_subtree_check)"
fi
run systemctl enable --now nfs-server
