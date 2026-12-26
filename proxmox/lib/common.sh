# shellcheck shell=bash
# Shared helpers. Source it; do not run it.
PVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC2034  # read by the scripts that source this file
REPO_DIR="$(dirname "$PVE_DIR")"
DRY_RUN="${DRY_RUN:-0}"

# PVE_ENV_FILE: another settings file; rebuild.sh brings its own settings.
PVE_ENV_FILE="${PVE_ENV_FILE:-$PVE_DIR/.env}"
if [ -f "$PVE_ENV_FILE" ]; then
  set -a
  # shellcheck source=/dev/null
  . "$PVE_ENV_FILE"
  set +a
fi
export INVENTORY="${INVENTORY:-$PVE_DIR/inventory.yml}"

log() { printf '[proxmox] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
need() { local c; for c in "$@"; do command -v "$c" >/dev/null 2>&1 || die "missing command: $c"; done; }
inv() { python3 "$PVE_DIR/lib/inventory.py" "$@"; }

# SSH to nodes and guests. Unset, your own SSH settings apply. rebuild.sh sets:
#   HOMELAB_SSH_KEY            the key for both
#   HOMELAB_KNOWN_HOSTS        nodes: only the keys pinned in this file
#   HOMELAB_GUEST_KNOWN_HOSTS  guests: a new key is accepted once, a changed one never
key_opts=()
[ -z "${HOMELAB_SSH_KEY:-}" ] || key_opts=(-i "$HOMELAB_SSH_KEY" -o IdentitiesOnly=yes)
node_opts=(-o BatchMode=yes "${key_opts[@]}")
[ -z "${HOMELAB_KNOWN_HOSTS:-}" ] || node_opts+=(-o StrictHostKeyChecking=yes -o "UserKnownHostsFile=\"$HOMELAB_KNOWN_HOSTS\"")
guest_opts=("${key_opts[@]}" -o StrictHostKeyChecking=accept-new)
[ -z "${HOMELAB_GUEST_KNOWN_HOSTS:-}" ] || guest_opts+=(-o "UserKnownHostsFile=\"$HOMELAB_GUEST_KNOWN_HOSTS\"")
# shellcheck disable=SC2029  # callers quote for the node
node_ssh() { ssh "${node_opts[@]}" "$@"; }
guest_ssh() { ssh -o BatchMode=yes -o ConnectTimeout=10 "${guest_opts[@]}" "$@"; }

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
    node_ssh "$NODE_SSH" "$(printf '%q ' "$@")"
  fi
}
change_node() {
  if [ "$DRY_RUN" = 1 ]; then
    printf '+ [%s] %s\n' "$VM_NODE" "$(printf '%q ' "$@")"
  else
    on_node "$@"
  fi
}
