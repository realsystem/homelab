#!/usr/bin/env bash
# Offline checks of truenas/shelf.sh against a stub TrueNAS and PDU. The rule that matters:
# the power is cut only when the pool is exported. Needs bash and jq.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/tree/truenas"
cp -R "$root/lib" "$work/tree/"; cp "$root/truenas/shelf.sh" "$work/tree/truenas/" # no .env here
export PATH="$here/mock:$PATH" MOCK_STATE="$work/state" SHELF_LOCK="$work/lock"
export SHELF_TRUENAS_SSH=admin@truenas.invalid SHELF_POOL=shelf SHELF_POLL_SECONDS=0 SHELF_OFF_DELAY=0
export SHELF_NAS_TIMEOUT=1 SHELF_ONLINE_TIMEOUT=3 SHELF_PDU_POLL_SECONDS=0
# shellcheck disable=SC2016  # expanded when the script runs the command
export SHELF_PDU_ON='echo on > "$MOCK_STATE/power"' SHELF_PDU_OFF='echo off > "$MOCK_STATE/power"'
# shellcheck disable=SC2016
export SHELF_PDU_STATE='cat "$MOCK_STATE/power"'
s="$MOCK_STATE/nas"
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; cat "$work/out" "$MOCK_STATE/calls"; exit 1; }
task() { # task ID TARGET ENABLED STATE
  printf '{"id":%s,"name":"t%s","transport":"LOCAL","direction":"PUSH","target_dataset":"%s","enabled":%s,"auto":false,"periodic_snapshot_tasks":[{"id":30}],"state":{"state":"%s"}}' "$1" "$@"
}
reset() { # shelf off, exported
  rm -rf "$MOCK_STATE"; mkdir -p "$s"; : > "$MOCK_STATE/calls"; echo off > "$MOCK_STATE/power"
  echo ONLINE > "$s/found"; echo '[{"id":30,"state":{"state":"PENDING"}}]' > "$s/snaps.json"
  echo "{\"function\":\"SCRUB\",\"state\":\"FINISHED\",\"end_time\":{\"\$date\":$(date +%s)000}}" > "$s/scan.json"
  echo "[$(task 1 shelf/main true FINISHED),$(task 2 tank/other true FINISHED)]" > "$s/tasks.json"
}
imported() { reset; echo "$1" > "$s/db"; : > "$s/imported"; echo on > "$MOCK_STATE/power"; }
shelf() { bash "$work/tree/truenas/shelf.sh" "$@" > "$work/out" 2>&1; }
power() { cat "$MOCK_STATE/power"; }
called() { grep -q "^$1" "$MOCK_STATE/calls"; }

reset; shelf --dry-run run || fail "dry run"
{ [ "$(power)" = off ] && ! grep -qE 'import_pool|export|replication.run' "$MOCK_STATE/calls"; } || fail "dry run changed something"
pass "a dry run changes nothing"

reset; printf 'none\nDEGRADED\nDEGRADED\nONLINE\n' > "$s/found"; shelf run || fail "full run"
[ "$(grep -nE '^(pool.import_pool|pool.snapshottask.run|replication.run|pool.export)' "$MOCK_STATE/calls" | cut -d: -f2 | cut -d' ' -f1 | tr '\n' ' ')" \
  = "pool.import_pool pool.snapshottask.run replication.run pool.export " ] || fail "wrong order of steps"
{ [ "$(power)" = off ] && [ ! -e "$s/imported" ]; } || fail "shelf not off after a run"
[ "$(grep -c '^pool.import_find' "$MOCK_STATE/calls")" = 4 ] || fail "did not wait for all disks"
pass "a run waits for all disks, takes a snapshot, replicates, exports, then cuts the power"
grep -q '^pool.export 7 {"cascade":false,"restart_services":false,"destroy":false}$' "$MOCK_STATE/calls" || fail "export options"
grep -q '"cascade":true\|"destroy":true' "$MOCK_STATE/calls" && fail "destructive export"
grep -q '^replication.run 2' "$MOCK_STATE/calls" && fail "ran a task of another pool"
called pool.scrub.scrub && fail "scrub although a recent one exists"
pass "export keeps settings and data; other pools' tasks are not run"

reset; shelf on || fail "on"; : > "$MOCK_STATE/calls"
shelf on || fail "second on"; called pool.import_pool && fail "imported twice"
shelf off || fail "off"; shelf off || fail "second off"
pass "on and off can be repeated"

imported ONLINE; echo pool.export > "$s/fail"; shelf off && fail "off succeeds although the export failed"
[ "$(power)" = on ] || fail "POWER CUT after a failed export"
imported ONLINE; : > "$s/stuck"; shelf off && fail "off succeeds although the pool is still there"
[ "$(power)" = on ] || fail "POWER CUT with the pool imported"
imported ONLINE; : > "$s/down"; shelf off && fail "off succeeds without TrueNAS"
[ "$(power)" = on ] || fail "POWER CUT without an answer from TrueNAS"
imported SUSPENDED; shelf off && fail "off succeeds with a suspended pool"
[ "$(power)" = on ] || fail "POWER CUT with a suspended pool"
reset; : > "$s/imported"; echo on > "$MOCK_STATE/power"; shelf off && fail "off with a pool imported by hand"
[ "$(power)" = on ] || fail "POWER CUT with a pool imported by hand"
pass "no power cut when the export fails, does nothing, or cannot be checked"

imported ONLINE; task 1 shelf true RUNNING | sed 's/.*/[&]/' > "$s/tasks.json"; shelf off && fail "off during replication"
[ "$(power)" = on ] || fail "POWER CUT during replication"
imported ONLINE; echo '{"function":"RESILVER","state":"SCANNING"}' > "$s/scan.json"; shelf off && fail "off during a resilver"
[ "$(power)" = on ] || fail "POWER CUT during a resilver"
pass "no power cut during replication, scrub or resilver"

reset; echo DEGRADED > "$s/found"; shelf on && fail "imported with missing disks"
called pool.import_pool && fail "imported with missing disks"
SHELF_ALLOW_DEGRADED=1 shelf on || fail "degraded import not possible"
pass "missing disks stop the import unless allowed"

reset; echo replication.run > "$s/fail"; shelf run && fail "run succeeds although replication failed"
[ "$(power)" = off ] || fail "shelf left on after a failed replication"
reset; echo none > "$s/found"; shelf run && fail "run succeeds without a pool"
[ "$(power)" = off ] || fail "shelf left on without a pool"
reset; sed -i 's/"enabled":true/"enabled":false/g' "$s/tasks.json"; shelf run && fail "a disabled task counts as a backup"
reset; echo '[]' > "$s/tasks.json"; shelf run && fail "no task counts as a backup"
reset; echo '{"state":"ERROR","error":"no space"}' > "$s/snapresult"; shelf run && fail "a failed snapshot counts as a backup"
called replication.run || fail "older snapshots not replicated after a failed one"
reset; echo '{"state":"ERROR","error":"dataset already exists"}' > "$s/snapresult"; shelf run || fail "a snapshot from the same minute is an error"
pass "a snapshot is finished before the replication starts; its failure is reported"
pass "a failed backup is reported, and the shelf is still switched off"

imported ONLINE; shelf run || fail "run with the shelf already on"
[ "$(power)" = on ] || fail "switched off a shelf that was in use"
pass "a shelf that was already on stays on"

reset; echo OFFLINE > "$s/db"; shelf on || fail "on after a power loss"
[ "$(cat "$s/db")" = ONLINE ] || fail "stale entry not replaced"
pass "recovers after the shelf lost power without an export"

reset; : > "$s/starting"; shelf run || fail "run while TrueNAS is still booting"
reset; : > "$s/down"; shelf run && fail "run succeeds without TrueNAS"
[ "$(power)" = off ] || fail "shelf switched on without TrueNAS"
pass "a run waits for TrueNAS to start, and gives up without switching anything"

reset; echo null > "$s/scan.json"; shelf run || fail "run with a scrub"
called 'pool.scrub.scrub shelf START' || fail "no scrub although none was ever done"
pass "a scrub runs when one is due"

reset; SHELF_PDU_ON=true shelf on && fail "a PDU that does not switch is not noticed"
pass "a PDU that does not switch is noticed"
exec 8> "$SHELF_LOCK"; flock -n 8; shelf status || fail "status needs the lock"
shelf off && fail "two at a time"
pass "only one at a time"
