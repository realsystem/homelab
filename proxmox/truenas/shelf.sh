#!/usr/bin/env bash
# Backup shelf: a disk shelf that is powered through a PDU and holds one pool of the TrueNAS VM.
# Run on an always-on machine that reaches TrueNAS (SSH) and the PDU, normally the Proxmox node.
# Usage: shelf.sh [--dry-run] status | on | backup | off | run
#   on      power on, wait until every disk is there, import the pool
#   backup  run the replication tasks that write to the pool, scrub when one is due
#   off     export the pool, check that it is gone, cut the power
#   run     on, backup, off: what the timer calls
# Power is cut only after TrueNAS confirmed the export. Settings: SHELF_* in proxmox/.env.
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
if [ "${1:-}" = "--dry-run" ]; then DRY_RUN=1; shift; fi
export DRY_RUN
log() { printf '[shelf] %s\n' "$*" >&2; }

pool="${SHELF_POOL:?set SHELF_POOL in proxmox/.env}"
online_timeout="${SHELF_ONLINE_TIMEOUT:-600}"
poll="${SHELF_POLL_SECONDS:-15}"
scrub_days="${SHELF_SCRUB_DAYS:-35}"
off_delay="${SHELF_OFF_DELAY:-15}"
nas_timeout="${SHELF_NAS_TIMEOUT:-900}"
[[ "$pool" =~ ^[A-Za-z][A-Za-z0-9_.-]*$ ]] || die "SHELF_POOL is not a pool name: $pool"
for n in "$online_timeout" "$poll" "$scrub_days" "$off_delay" "$nas_timeout"; do
  [[ "$n" =~ ^[0-9]+$ ]] || die "SHELF_*_TIMEOUT, _SECONDS, _DAYS and _DELAY must be whole numbers"
done

# --- TrueNAS ------------------------------------------------------------------
# shellcheck source-path=SCRIPTDIR source=../lib/truenas.sh
. "$PVE_DIR/lib/truenas.sh"

pool_entry() { api pool.query "[[\"name\",\"=\",\"$pool\"]]"; } # [] when exported
# Prints the state: absent, OFFLINE (known to TrueNAS, not imported), SUSPENDED, ONLINE, DEGRADED...
# Fails when TrueNAS does not answer: "no answer" must never look like "exported".
pool_state() {
  local entry imported
  entry="$(pool_entry)" || return 1
  imported="$(nas /usr/sbin/zpool list -H -o name)" || return 1
  # The boot pool is always listed; without it the answer is not to be trusted.
  [ -n "$imported" ] || return 1
  if jq -e 'type == "array" and length == 0' <<<"$entry" >/dev/null; then
    if grep -qxF "$pool" <<<"$imported"; then echo UNMANAGED; else echo absent; fi
  else
    jq -er '.[0].status' <<<"$entry"
  fi
}
state_or_die() { pool_state || die "TrueNAS does not answer; nothing changed, power left as it is"; }

# --- PDU ----------------------------------------------------------------------
pdu() { # pdu on|off
  local cmd
  if [ "$1" = on ]; then cmd="${SHELF_PDU_ON:?set SHELF_PDU_ON in proxmox/.env}"
  else cmd="${SHELF_PDU_OFF:?set SHELF_PDU_OFF in proxmox/.env}"; fi
  log "PDU: $1"
  if [ "$DRY_RUN" = 1 ]; then echo "+ (SHELF_PDU_${1^^} command)"; return; fi
  bash -c "$cmd" >/dev/null || die "the PDU command for '$1' failed"
  [ -n "${SHELF_PDU_STATE:-}" ] || return 0
  local _
  for _ in 1 2 3 4 5 6; do
    if [ "$(pdu_state)" = "$1" ]; then return 0; fi
    sleep "${SHELF_PDU_POLL_SECONDS:-5}"
  done
  die "the PDU does not report '$1' (it says '$(pdu_state)')"
}
pdu_state() { # on, off or unknown. Several outlets: one line each, all must agree.
  local out
  out="$(bash -c "${SHELF_PDU_STATE:-echo unknown}" 2>/dev/null | sort -u)" || out=unknown
  case "$out" in on | off) echo "$out" ;; *) echo unknown ;; esac
}

# --- verbs --------------------------------------------------------------------
status() {
  local state
  state="$(pool_state)" || state="unknown (TrueNAS does not answer)"
  echo "power: $(pdu_state)"
  echo "pool $pool: $state"
}

forget_stale() { # the shelf lost power without an export, then TrueNAS restarted
  log "$pool is known to TrueNAS but not imported; dropping the stale entry (settings are kept)"
  local id
  id="$(pool_entry | jq -er '.[0].id')" || die "cannot read the pool's id"
  change pool.export "$id" '{"cascade":false,"restart_services":false,"destroy":false}'
}

on() {
  local state found seen="" guid="" deadline
  state="$(state_or_die)"
  case "$state" in
    ONLINE) log "$pool is already imported"; return ;;
    absent | OFFLINE) ;;
    *) die "$pool is $state; look at it in TrueNAS first" ;;
  esac
  [ "$state" != OFFLINE ] || forget_stale
  pdu on
  if [ "$DRY_RUN" = 1 ]; then echo "+ (wait until $pool is complete, then import it)"; return; fi

  # A shelf starts its disks one after the other. Every disk is there when the pool reports ONLINE.
  log "waiting up to ${online_timeout}s for all disks of $pool"
  deadline=$((SECONDS + online_timeout))
  while [ "$SECONDS" -lt "$deadline" ]; do
    found="$(api_job pool.import_find | tail -n 1 | jq -c --arg p "$pool" '[.[] | select(.name == $p)]')" || found="[]"
    [ "$(jq length <<<"$found")" -le 1 ] || die "two pools are called $pool; import the right one by hand"
    seen="$(jq -r '.[0].status // empty' <<<"$found")"
    if [ "$seen" = ONLINE ]; then guid="$(jq -r '.[0].guid' <<<"$found")"; break; fi
    sleep "$poll"
  done
  if [ -z "$guid" ]; then
    [ "$seen" = DEGRADED ] || die "$pool did not appear; check cable, power and disks"
    [ "${SHELF_ALLOW_DEGRADED:-0}" = 1 ] || die "$pool is missing disks (DEGRADED); fix it, or set SHELF_ALLOW_DEGRADED=1"
    log "importing $pool although it is DEGRADED"
    guid="$(jq -r '.[0].guid' <<<"$found")"
  fi
  api_job pool.import_pool "{\"guid\":\"$guid\"}" >/dev/null || die "the import failed"
  state="$(state_or_die)"
  case "$state" in
    ONLINE | DEGRADED) log "$pool is imported ($state)" ;;
    *) die "$pool is $state after the import" ;;
  esac
}

tasks() { # replication tasks that write to the pool, as compact JSON lines
  api replication.query | jq -c --arg p "$pool" '.[]
    | select(.transport == "LOCAL" or .direction == "PULL")
    | select(.target_dataset == $p or (.target_dataset | startswith($p + "/")))'
}

snapshot() { # snapshot TASK-ID: run a snapshot task and wait for its result
  # TrueNAS remembers only the last "run now": a replication started at once would replace this one.
  local before state deadline=$((SECONDS + 120)) q="[[\"id\",\"=\",$1]]"
  before="$(api pool.snapshottask.query "$q" | jq -c '.[0].state.datetime')" || return 1
  change_now pool.snapshottask.run "$1" || return 1
  [ "$DRY_RUN" != 1 ] || return 0
  while [ "$SECONDS" -lt "$deadline" ]; do
    state="$(api pool.snapshottask.query "$q" | jq -c '.[0].state')" || return 1
    if [ "$(jq -c .datetime <<<"$state")" != "$before" ]; then
      case "$(jq -r .state <<<"$state")" in
        FINISHED) return 0 ;;
        # Names go down to the minute: one from this same minute is as good.
        ERROR) if grep -q 'already exists' <<<"$state"; then return 0; fi; log "$(jq -r .error <<<"$state")"; return 1 ;;
      esac
    fi
    sleep 1
  done
  return 1
}

backup() {
  local list task name id snap failed=0 state age
  state="$(state_or_die)"
  if [ "$DRY_RUN" = 1 ] && [ "$state" = absent ]; then
    echo "+ (run these replication tasks, then a scrub if one is due)"
    tasks | jq -r '"    " + .name'
    return
  fi
  case "$state" in ONLINE | DEGRADED) ;; *) die "$pool is $state; run 'on' first" ;; esac
  list="$(tasks)" || die "cannot read the replication tasks"
  [ -n "$list" ] || die "no replication task writes to $pool; create one in TrueNAS (docs/proxmox/SHELF.md)"
  while IFS= read -r task; do
    id="$(jq -r .id <<<"$task")"; name="$(jq -r .name <<<"$task")"
    if [ "$(jq -r .enabled <<<"$task")" != true ]; then log "ERROR: replication '$name' is disabled"; failed=1; continue; fi
    [ "$(jq -r .auto <<<"$task")" != true ] || log "WARNING: '$name' also starts by itself; untick 'Run Automatically'"
    # A snapshot now: the machine may have been off when the periodic one was due.
    for snap in $(jq -r '.periodic_snapshot_tasks[]? | .id? // .' <<<"$task"); do
      snapshot "$snap" || { log "ERROR: snapshot task $snap of '$name' failed"; failed=1; }
    done
    log "replication '$name'"
    # One failed task does not stop the others.
    change replication.run "$id" || { log "ERROR: replication '$name' failed"; failed=1; }
  done <<<"$list"

  if [ "$scrub_days" -gt 0 ]; then
    age="$(pool_entry | jq -er '.[0].scan
      | if . != null and .function == "SCRUB" and .state == "FINISHED" and .end_time != null
        then ((now - .end_time["$date"] / 1000) / 86400 | floor) else 99999 end')" || die "cannot read the last scrub"
    if [ "$age" -ge "$scrub_days" ]; then
      log "scrub (the last one is $([ "$age" = 99999 ] && echo unknown || echo "$age days old")); this can take hours"
      change pool.scrub.scrub "$pool" START || { log "ERROR: the scrub failed"; failed=1; }
    fi
  fi
  if [ "$DRY_RUN" != 1 ] && ! pool_entry | jq -e '.[0] | .status == "ONLINE" and .healthy' >/dev/null; then
    log "ERROR: $pool is not healthy; see TrueNAS"; failed=1
  fi
  [ "$failed" = 0 ] || die "the backup is not complete"
  log "backup complete"
}

off() {
  local state entry id busy
  state="$(state_or_die)"
  case "$state" in
    absent) log "$pool is not imported" ;;
    OFFLINE) forget_stale ;;
    ONLINE | DEGRADED)
      busy="$(tasks | jq -r 'select(.state.state == "RUNNING") | .name')" || die "cannot read the replication tasks"
      [ -z "$busy" ] || die "replication is still running: $busy"
      entry="$(pool_entry)" || die "cannot read the pool"
      ! jq -e '.[0].scan.state == "SCANNING"' <<<"$entry" >/dev/null || die "a scrub or resilver is still running"
      id="$(jq -er '.[0].id' <<<"$entry")" || die "cannot read the pool's id"
      log "exporting $pool"
      # Never cascade (deletes shares and tasks) and never destroy (erases the disks).
      # With restart_services=false the export fails when a service has open files.
      change pool.export "$id" '{"cascade":false,"restart_services":false,"destroy":false}' \
        || die "the export failed, something may be using $pool; the shelf stays on"
      ;;
    *) die "$pool is $state; the shelf stays on, look at it in TrueNAS" ;;
  esac
  if [ "$DRY_RUN" != 1 ]; then
    state="$(state_or_die)"
    [ "$state" = absent ] || die "$pool is still $state; the shelf stays on"
    sleep "$off_delay" # let the disks finish their caches
  fi
  pdu off
  log "the shelf is off"
}

notify() { # notify MESSAGE
  if [ -z "${SHELF_NTFY_URL:-}" ] || [ "$DRY_RUN" = 1 ]; then return 0; fi
  curl -fsS -m 15 --retry 3 -o /dev/null -H "Title: $(hostname): backup shelf" -H "Priority: high" \
    -H "Tags: warning" --data-binary "$1" "$SHELF_NTFY_URL" || log "could not send the notification"
}

wait_nas() { # sets "before". After a power-on the timer fires while TrueNAS is still booting.
  local deadline=$((SECONDS + nas_timeout))
  until [[ "$(api system.ready 2>/dev/null)" =~ ^[Tt]rue$ ]] && before="$(pool_state 2>/dev/null)"; do
    if [ "$SECONDS" -ge "$deadline" ]; then return 1; fi
    sleep "$poll"
  done
}

run_all() {
  local before failed=""
  # Steps run as processes of their own: each one stops at its first error, and "off" always gets its turn.
  export SHELF_LOCKED=1
  wait_nas || { notify "TrueNAS does not answer; no backup was made"; die "TrueNAS does not answer"; }
  if ! bash "$0" on; then failed="could not switch the shelf on"
  elif ! bash "$0" backup; then failed="backup incomplete"; fi
  if [ "$before" = ONLINE ] || [ "$before" = DEGRADED ]; then
    log "the shelf was already on: left on"
    notify "The shelf was already on before the backup and was left on. Switch it off with shelf.sh off."
  elif ! bash "$0" off; then
    failed="${failed:+$failed; }could not switch the shelf off, IT IS STILL ON"
  fi
  if [ -n "$failed" ]; then notify "$failed. See: journalctl -u homelab-shelf"; die "$failed"; fi
  if [ -n "${SHELF_HEARTBEAT_URL:-}" ] && [ "$DRY_RUN" != 1 ]; then
    curl -fsS -m 15 --retry 3 -o /dev/null "$SHELF_HEARTBEAT_URL" || log "could not send the heartbeat"
  fi
}

need ssh jq flock curl
verb="${1:-}"
case "$verb" in
  status) status; exit ;;
  on | backup | off | run) ;;
  *) die "usage: $0 [--dry-run] status | on | backup | off | run" ;;
esac
if [ "${SHELF_LOCKED:-0}" != 1 ]; then # one run at a time
  exec 9> "${SHELF_LOCK:-/run/lock/homelab-shelf.lock}"
  flock -n 9 || die "another shelf.sh is running"
fi
if [ "$verb" = run ]; then run_all; else "$verb"; fi
