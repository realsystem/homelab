# shellcheck shell=bash
# Talking to TrueNAS. Source it after common.sh; do not run it.
# Only through its API (midclt): TrueNAS does not support pool changes made with zpool.
ssh_target="${SHELF_TRUENAS_SSH:?set SHELF_TRUENAS_SSH in proxmox/.env}"
midclt="${SHELF_MIDCLT:-midclt}"
nas() {
  # shellcheck disable=SC2029  # quoted here, for the remote shell
  ssh -n -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=30 "$ssh_target" "$*"
}
api() { nas "$midclt call $(printf '%q ' "$@")"; }
api_job() { nas "$midclt call -j -jp description $(printf '%q ' "$@")"; } # waits; fails if the job fails
change() { # an API job that changes something; only printed under --dry-run
  if [ "$DRY_RUN" = 1 ]; then echo "+ midclt call -j $*"; else api_job "$@" >/dev/null; fi
}
change_now() { # the same for a call that is not a job
  if [ "$DRY_RUN" = 1 ]; then echo "+ midclt call $*"; else api "$@" >/dev/null; fi
}
