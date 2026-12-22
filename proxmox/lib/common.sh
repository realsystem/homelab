# shellcheck shell=bash
# Shared helpers. Source it; do not run it.
PVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC2034  # read by the scripts that source this file
REPO_DIR="$(dirname "$PVE_DIR")"
DRY_RUN="${DRY_RUN:-0}"

if [ -f "$PVE_DIR/.env" ]; then
  set -a
  # shellcheck source=/dev/null
  . "$PVE_DIR/.env"
  set +a
fi
export INVENTORY="${INVENTORY:-$PVE_DIR/inventory.yml}"

log() { printf '[proxmox] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
need() { local c; for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "missing command: $c"; done; }
inv() { python3 "$PVE_DIR/lib/inventory.py" "$@"; }

# run CMD...: a change. Printed, not executed, under --dry-run.
run() {
  if [ "$DRY_RUN" = 1 ]; then
    printf '+ %s\n' "$(printf '%q ' "$@")"
  else
    "$@"
  fi
}

# load_vm HOST: sets the VM_*, C_* and NODE_SSH variables from the inventory.
load_vm() {
  local out
  out="$(inv vars "$1")" || exit 1
  eval "$out"
}

# on_node CMD...: run on the VM's Proxmox node (locally when we are on it).
on_node() {
  if [ "$(hostname -s)" = "$VM_NODE" ]; then
    "$@"
  else
    ssh -o BatchMode=yes "$NODE_SSH" "$(printf '%q ' "$@")"
  fi
}
change_node() {
  if [ "$DRY_RUN" = 1 ]; then
    printf '+ [%s] %s\n' "$VM_NODE" "$(printf '%q ' "$@")"
  else
    on_node "$@"
  fi
}
