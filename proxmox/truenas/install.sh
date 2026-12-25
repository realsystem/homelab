#!/usr/bin/env bash
# The backup timer on the Proxmox node. Run as root. Can be repeated.
# Usage: install.sh [--dry-run] [--enable]
# Checks the settings and the login to TrueNAS, then writes the two systemd units for this checkout.
# The timer stays off without --enable: test shelf.sh by hand first (docs/proxmox/SHELF.md).
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
enable=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --enable) enable=1 ;;
    *) die "usage: $0 [--dry-run] [--enable]" ;;
  esac
done
units="${SYSTEMD_DIR:-/etc/systemd/system}"
need ssh jq flock curl systemctl systemd-analyze
# shellcheck source-path=SCRIPTDIR source=../lib/truenas.sh
. "$PVE_DIR/lib/truenas.sh"
[ "$(stat -c %a "$PVE_DIR/.env" 2>/dev/null || echo 600)" = 600 ] || die "proxmox/.env holds secrets: chmod 600 $PVE_DIR/.env"
for v in SHELF_POOL SHELF_PDU_ON SHELF_PDU_OFF SHELF_PDU_STATE; do [ -n "${!v:-}" ] || die "set $v in proxmox/.env"; done
[ "$(api system.ready)" = True ] || [ "$(api system.ready)" = true ] \
  || die "no answer from TrueNAS: add this machine's key to the user in $ssh_target and connect once by hand"
schedule="${SHELF_SCHEDULE:-Sat *-*-* 10:00}"
systemd-analyze calendar "$schedule" >/dev/null || die "SHELF_SCHEDULE is not a systemd calendar: $schedule"

put() { # put UNIT CONTENT
  if [ "$DRY_RUN" = 1 ]; then printf '+ write %s/%s:\n%s\n' "$units" "$1" "$2"; return; fi
  if [ -L "$units/$1" ]; then rm "$units/$1"; fi # from "systemctl link"
  printf '%s\n' "$2" > "$units/$1"
}
put homelab-shelf.service "$(sed "s#^ExecStart=.*#ExecStart=$PVE_DIR/truenas/shelf.sh run#" "$PVE_DIR/truenas/homelab-shelf.service")"
put homelab-shelf.timer "$(sed "s#^OnCalendar=.*#OnCalendar=$schedule#" "$PVE_DIR/truenas/homelab-shelf.timer")"
run systemctl daemon-reload
if [ "$enable" = 1 ]; then
  run systemctl enable --now homelab-shelf.timer
else
  log "the timer was not switched on; after the tests: $0 --enable"
fi
