#!/usr/bin/env bash
# Everything the backup shelf needs inside TrueNAS, through its API. Settings: SHELF_* in proxmox/.env.
# Usage: setup.sh [--dry-run] import | disks | pool --yes [--wipe] | tasks
#   import find the existing main pool TRUENAS_POOL on the attached disks and import it. Never creates one.
#   disks  list the disks TrueNAS sees and what holds them (read-only)
#   pool   create SHELF_POOL from the serials in SHELF_DISKS. ERASES THOSE DISKS.
#          Disks with partitions, for example an old system disk, are refused without --wipe.
#   tasks  for each dataset in SHELF_SOURCES: a snapshot task and a replication task to the shelf
# "pool" and "tasks" can be repeated: what already exists is never changed.
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$(dirname "$0")/../lib/common.sh"
verb="" yes=0 wipe=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    --yes) yes=1 ;;
    --wipe) wipe=1 ;;
    -*) die "unknown option $arg" ;;
    *) verb="$arg" ;;
  esac
done
export DRY_RUN
# shellcheck source-path=SCRIPTDIR source=../lib/truenas.sh
. "$PVE_DIR/lib/truenas.sh"
pool="${SHELF_POOL:?set SHELF_POOL in proxmox/.env}"
[[ "$pool" =~ ^[A-Za-z][A-Za-z0-9_.-]*$ ]] || die "SHELF_POOL is not a pool name: $pool"
need ssh jq

import() {
  local main="${TRUENAS_POOL:?set TRUENAS_POOL in proxmox/.env}" guid="${TRUENAS_POOL_GUID:-}" found end=$((SECONDS + ${SHELF_NAS_TIMEOUT:-900}))
  [ "$main" != "$pool" ] || die "TRUENAS_POOL and SHELF_POOL are the same"
  until [[ "$(api system.ready 2>/dev/null)" =~ ^[Tt]rue$ ]]; do # it may still be booting
    [ "$SECONDS" -lt "$end" ] || die "TrueNAS does not answer"; sleep "${SHELF_POLL:-5}"
  done
  if [ "$(api pool.query "[[\"name\",\"=\",\"$main\"]]" | jq length)" != 0 ]; then log "$main is already imported"
  else
    found="$(api_job pool.import_find | tail -n 1 | jq -c --arg n "$main" --arg g "$guid" \
      '[.[] | select(.name == $n and ($g == "" or .guid == $g))]')" || die "cannot search the disks"
    [ "$(jq length <<<"$found")" = 1 ] || die "expected one pool $main${guid:+ with GUID $guid}, found $(jq length <<<"$found")"
    # A pool with a missing disk could be imported, but on a new machine it more likely means a missing cable.
    [ "$(jq -r '.[0].status' <<<"$found")" = ONLINE ] || die "$main is $(jq -r '.[0].status' <<<"$found"): check the disks; import it in TrueNAS by hand if that is right"
    log "importing $main"
    change pool.import_pool "$(jq -c '{guid: .[0].guid}' <<<"$found")" || die "the import failed"
  fi
  # Before the shelf: TrueNAS keeps its system dataset on a data pool, and that must be the main one.
  if [ "$(api systemdataset.config | jq -r .pool)" != "$main" ]; then
    change systemdataset.update "{\"pool\":\"$main\"}" || die "the system dataset did not move to $main"
  fi
}

disks() {
  api disk.details '{"join_partitions":true}' | jq -r '["SERIAL","GB","SECTOR","TYPE","MODEL","PARTITIONS","POOL"],
    ([.used[], .unused[]] | sort_by(.serial)[] | [.serial, ((.size // 0) / 1e9 | floor), .sectorsize, .type, .model, (.partitions | length),
      (.imported_zpool // (if .exported_zpool then .exported_zpool + " (exported)" else "-" end))]) | @tsv'
}

pool() {
  local details entry serial names="" n=0 width vdevs="${SHELF_VDEVS:-1}" layout="${SHELF_LAYOUT:-RAIDZ2}" min topology sysds
  [ -n "${SHELF_DISKS:-}" ] || die "set SHELF_DISKS in proxmox/.env to the serials of the shelf's disks (see: $0 disks)"
  case "$layout" in MIRROR) min=2 ;; RAIDZ1) min=3 ;; RAIDZ2) min=4 ;; RAIDZ3) min=5 ;; *) die "SHELF_LAYOUT: MIRROR, RAIDZ1, RAIDZ2 or RAIDZ3" ;; esac
  [[ "$vdevs" =~ ^[1-9][0-9]*$ ]] || die "SHELF_VDEVS must be a whole number"
  entry="$(api pool.query "[[\"name\",\"=\",\"$pool\"]]")" || die "TrueNAS does not answer"
  if [ "$(jq length <<<"$entry")" != 0 ]; then log "pool $pool exists; left as it is"; return; fi
  sysds="$(api systemdataset.config | jq -er .pool)" || die "cannot read where the system dataset is"
  # TrueNAS would move its system dataset to the first data pool, and the shelf could not be exported.
  [ "$sysds" != boot-pool ] || die "create the main pool first: the system dataset must not land on the shelf"
  details="$(api disk.details '{"join_partitions":true}')" || die "cannot read the disks"
  for serial in $SHELF_DISKS; do
    entry="$(jq -c --arg s "$serial" '[(.used + .unused)[] | select(.serial == $s)]' <<<"$details")"
    [ "$(jq length <<<"$entry")" = 1 ] || die "$serial: found $(jq length <<<"$entry") times, expected once (two cables to one shelf show each disk twice)"
    # An exported pool counts as used as well: it may be somebody's only copy.
    jq -e --arg s "$serial" '[.unused[] | select(.serial == $s and .imported_zpool == null and .exported_zpool == null)] | length == 1' \
      <<<"$details" >/dev/null || die "$serial is in use or holds a pool; nothing was changed"
    jq -e '.[0].sectorsize | . == 512 or . == 4096' <<<"$entry" >/dev/null \
      || die "$serial has $(jq '.[0].sectorsize' <<<"$entry")-byte sectors; reformat it first (docs/proxmox/SHELF.md)"
    [ "$wipe" = 1 ] || jq -e '.[0].partitions | length == 0' <<<"$entry" >/dev/null \
      || die "$serial has partitions, so it may hold data. Look at it first; to erase it anyway: --wipe"
    names+="$(jq -r '.[0].name' <<<"$entry") "; n=$((n + 1))
  done
  [ "$(tr ' ' '\n' <<<"$names" | sort | uniq -d | grep -c .)" = 0 ] || die "a serial is listed twice in SHELF_DISKS"
  [ $((n % vdevs)) = 0 ] || die "$n disks cannot be split into $vdevs equal groups"
  width=$((n / vdevs))
  [ "$width" -ge "$min" ] || die "$layout needs at least $min disks in each group, not $width"
  topology="$(jq -cn --arg d "$names" --arg t "$layout" --argjson w "$width" \
    '($d | split(" ") | map(select(. != ""))) as $a | {data: [range(0; $a | length; $w) as $i | {type: $t, disks: $a[$i:$i + $w]}]}')"
  log "$pool: $vdevs x $layout of $width disks: $SHELF_DISKS"
  if [ "$DRY_RUN" != 1 ] && [ "$yes" != 1 ]; then die "this ERASES these $n disks; repeat with --yes"; fi
  change pool.create "$(jq -cn --arg n "$pool" --argjson t "$topology" '{name: $n, topology: $t}')" || die "the pool was not created"
}

tasks() {
  local source label snaps reps id keep="${SHELF_SNAPSHOT_WEEKS:-8}"
  [ -n "${SHELF_SOURCES:-}" ] || die "set SHELF_SOURCES in proxmox/.env, e.g. \"tank/data\""
  [[ "$keep" =~ ^[1-9][0-9]*$ ]] || die "SHELF_SNAPSHOT_WEEKS must be a whole number"
  [ "$(api pool.query "[[\"name\",\"=\",\"$pool\"]]" | jq -r '.[0].status // "absent"')" = ONLINE ] \
    || [ "$DRY_RUN" = 1 ] || die "$pool is not ONLINE; run 'shelf.sh on' first"
  for source in $SHELF_SOURCES; do
    [[ "$source" =~ ^[A-Za-z][A-Za-z0-9_.:-]*(/[A-Za-z0-9_.:-]+)+$ ]] || die "not a dataset below a pool: $source"
    [ "${source%%/*}" != "$pool" ] || die "$source is on the shelf itself"
    label="${source#*/}"; label="${label//\//-}" # tank/a/b -> a-b
    snaps="$(api pool.snapshottask.query "[[\"dataset\",\"=\",\"$source\"]]")" || die "cannot read the snapshot tasks"
    if [ "$(jq length <<<"$snaps")" = 0 ]; then
      # Daily at 23:00; shelf.sh also takes one before each backup, so a machine that is off then loses nothing.
      change_now pool.snapshottask.create "$(jq -cn --arg d "$source" --argjson k "$keep" '{dataset: $d, recursive: true,
        lifetime_value: $k, lifetime_unit: "WEEK", naming_schema: "auto-%Y-%m-%d_%H-%M", schedule: {minute: "0", hour: "23"}}')" \
        || die "the snapshot task for $source was not created"
      log "snapshot task for $source: daily, kept $keep weeks"
      snaps="$(api pool.snapshottask.query "[[\"dataset\",\"=\",\"$source\"]]")"
    else
      log "$source already has a snapshot task, left as it is: keeps $(jq -r '.[0] | "\(.lifetime_value) \(.lifetime_unit)"' <<<"$snaps")"
    fi
    id="$(jq -r '.[0].id // 0' <<<"$snaps")" # 0 only in a dry run
    [ "$id" != 0 ] || [ "$DRY_RUN" = 1 ] || die "the new snapshot task for $source is not listed"
    reps="$(api replication.query "[[\"target_dataset\",\"=\",\"$pool/$label\"]]")" || die "cannot read the replication tasks"
    if [ "$(jq length <<<"$reps")" != 0 ]; then log "a replication task to $pool/$label exists; left as it is"; continue; fi
    # auto=false: only shelf.sh starts it. SOURCE: snapshots leave the shelf when they leave the main pool.
    change_now replication.create "$(jq -cn --arg s "$source" --arg t "$pool/$label" --arg n "shelf-$label" --argjson i "$id" '{name: $n,
      direction: "PUSH", transport: "LOCAL", source_datasets: [$s], target_dataset: $t, recursive: true, auto: false,
      periodic_snapshot_tasks: [$i], retention_policy: "SOURCE", readonly: "SET"}')" || die "the replication task for $source was not created"
    log "replication task shelf-$label: $source -> $pool/$label"
  done
}

case "$verb" in
  import | disks | pool | tasks) "$verb" ;;
  *) die "usage: $0 [--dry-run] import | disks | pool --yes [--wipe] | tasks" ;;
esac
