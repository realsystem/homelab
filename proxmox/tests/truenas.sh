#!/usr/bin/env bash
# Offline checks of truenas/vm.sh, setup.sh and install.sh against a stub qm and TrueNAS. The rules that
# matter: only the listed, unused disks are erased, and nothing that exists is changed. Needs bash and jq.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/tree/host" "$work/bin" "$work/units"
cp -R "$root/lib" "$root/truenas" "$work/tree/" # no .env here
# shellcheck disable=SC2016  # expanded when the stubs run
printf '#!/bin/sh\necho "$(basename "$0") $*" >> "$MOCK_STATE/calls"\n' | tee "$work/bin/systemctl" "$work/bin/systemd-analyze" \
  > "$work/tree/host/20-passthrough.sh"
chmod +x "$work/bin/"* "$work/tree/host/20-passthrough.sh"
export PATH="$work/bin:$here/mock:$PATH" MOCK_STATE="$work/state" SYSTEMD_DIR="$work/units"
export TRUENAS_VMID=100 TRUENAS_HOSTPCI="0000:00:11.4 0000:01:00.0,rombar=0"
export SHELF_TRUENAS_SSH=admin@truenas.invalid SHELF_POOL=shelf SHELF_DISKS="A B C D" SHELF_SOURCES="tank/data tank/a/b"
s="$MOCK_STATE/nas" vm="$MOCK_STATE/100.conf"
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; cat "$work/out" "$MOCK_STATE/calls"; exit 1; }
t() { bash "$work/tree/truenas/$1.sh" "${@:2}" > "$work/out" 2>&1; }
called() { grep -q "^$1" "$MOCK_STATE/calls"; }
disk() { printf '{"name":"%s","serial":"%s","size":4000,"sectorsize":%s,"imported_zpool":null,"exported_zpool":%s,"partitions":%s}' "$1" "$2" "${3:-512}" "${4:-null}" "${5:-[]}"; }
reset() {
  rm -rf "$MOCK_STATE"; mkdir -p "$s"; : > "$MOCK_STATE/calls"; echo '[]' > "$s/tasks.json"; echo null > "$s/scan.json"
  echo "{\"used\":[{\"name\":\"sdz\",\"serial\":\"M\",\"sectorsize\":512,\"imported_zpool\":\"tank\"}],\"unused\":[$(disk sda A),$(disk sdb B),$(disk sdc C),$(disk sdd D),$(disk sde E)]}" > "$s/disks.json"
}
refused() { t setup pool --yes && fail "$1"; if called pool.create; then fail "$1"; fi; }

reset; t vm --dry-run create || fail "dry run"; [ ! -e "$vm" ] || fail "a dry run created the VM"
t vm create || fail "create"; t vm create || fail "second create"
[ "$(grep -c '^qm create' "$MOCK_STATE/calls")" = 1 ] || fail "created twice"
grep -q hostpci "$vm" && fail "controllers attached before the installation"
qm start 100; t vm attach && fail "attached to a running VM"; called 20-passthrough && fail "bound with the VM running"
qm shutdown 100; t vm attach || fail "attach"; t vm attach || fail "second attach"
grep -qx 'hostpci0: 0000:00:11.4,pcie=1' "$vm" || fail "hostpci0"
grep -qx 'hostpci1: 0000:01:00.0,pcie=1,rombar=0' "$vm" || fail "hostpci1"
[ "$(grep -c '^20-passthrough.sh bind' "$MOCK_STATE/calls")" = 2 ] || fail "bound twice"
sed -i 's/^name:.*/name: other/' "$vm"; t vm attach && fail "touched another VM"
pass "the VM is made once, controllers are attached once, only while it is off"

reset; t setup pool && fail "pool without --yes"; called pool.create && fail "pool without --yes"
t setup --dry-run pool || fail "dry run"; called pool.create && fail "a dry run created the pool"
t setup pool --yes || fail "pool"
grep -qF 'pool.create {"name":"shelf","topology":{"data":[{"type":"RAIDZ2","disks":["sda","sdb","sdc","sdd"]}]}}' "$MOCK_STATE/calls" || fail "topology"
t setup pool --yes || fail "second pool"; [ "$(grep -c '^pool.create' "$MOCK_STATE/calls")" = 1 ] || fail "created twice"
reset; SHELF_LAYOUT=MIRROR SHELF_VDEVS=2 t setup pool --yes || fail "mirrors"
grep -qF '[{"type":"MIRROR","disks":["sda","sdb"]},{"type":"MIRROR","disks":["sdc","sdd"]}]' "$MOCK_STATE/calls" || fail "groups"
pass "the pool is made once, from the listed disks, only with --yes"

reset; SHELF_DISKS="A B C M" refused "a disk of the main pool"
reset; SHELF_DISKS="A B C X" refused "an unknown disk"
reset; SHELF_DISKS="A B C C" refused "a disk listed twice"
reset; SHELF_DISKS="A B C" refused "too few disks"
reset; SHELF_DISKS="A B C D E" SHELF_VDEVS=2 refused "unequal groups"
reset; echo boot-pool > "$s/sysds"; refused "the shelf as first pool"
reset; echo "{\"used\":[],\"unused\":[$(disk sda A),$(disk sdb B),$(disk sdc C),$(disk sdd D 520)]}" > "$s/disks.json"; refused "520-byte sectors"
reset; echo "{\"used\":[],\"unused\":[$(disk sda A),$(disk sdb B),$(disk sdc C),$(disk sdd D 512 '"old"')]}" > "$s/disks.json"; refused "a disk with an exported pool"
reset; echo "{\"used\":[],\"unused\":[$(disk sda A),$(disk sdb B),$(disk sdc C),$(disk sdd D),$(disk sdx D)]}" > "$s/disks.json"; refused "a disk seen twice"
reset; echo "{\"used\":[],\"unused\":[$(disk sda A),$(disk sdb B),$(disk sdc C),$(disk sdd D 512 null '[{"name":"sdd1"}]')]}" > "$s/disks.json"; refused "a disk with partitions"
t setup pool --yes --wipe || fail "--wipe"; called pool.create || fail "--wipe"
pass "a disk with partitions needs --wipe"
pass "disks that are in use, unknown, doubled or unsuitable are refused"

reset; t setup tasks && fail "tasks without the pool"
echo ONLINE > "$s/db"; t setup --dry-run tasks || fail "dry run"
grep -qE '^(pool.snapshottask|replication).create' "$MOCK_STATE/calls" && fail "a dry run created tasks"
SHELF_SOURCES=tank/data t setup tasks || fail "tasks"
jq -e '.[0] | .target_dataset == "shelf/data" and .auto == false and .periodic_snapshot_tasks == [5] and .transport == "LOCAL"' "$s/tasks.json" >/dev/null || fail "replication task"
jq -e '.[0] | .lifetime_value == 8 and .lifetime_unit == "WEEK"' "$s/snaps.json" >/dev/null || fail "snapshot task"
SHELF_SOURCES=tank/data t setup tasks || fail "second tasks"
[ "$(grep -cE '^(pool.snapshottask|replication).create' "$MOCK_STATE/calls")" = 2 ] || fail "tasks created twice"
SHELF_SOURCES=tank/a/b t setup tasks || fail "nested dataset"; grep -q '"shelf/a-b"' "$s/tasks.json" || fail "nested dataset"
SHELF_SOURCES=shelf/x t setup tasks && fail "the shelf as its own source"; SHELF_SOURCES=tank t setup tasks && fail "a whole pool as source"
pass "snapshot and replication tasks are made once and never start by themselves"

export TRUENAS_POOL=tank SHELF_POLL=0
p() { printf '{"name":"%s","guid":"%s","status":"%s"}' "$1" "$2" "$3"; }
reset; echo boot-pool > "$s/sysds"; : > "$s/starting"; echo "[$(p shelf 1 ONLINE),$(p tank 2 ONLINE)]" > "$s/pools.json"
t setup --dry-run import || fail "dry run"; called pool.import_pool && fail "a dry run imported"
t setup import || fail "import"; grep -qxF 'pool.import_pool {"guid":"2"}' "$MOCK_STATE/calls" || fail "imported the wrong pool"
[ "$(cat "$s/sysds")" = tank ] || fail "system dataset"
t setup import || fail "second import"; [ "$(grep -c '^pool.import_pool' "$MOCK_STATE/calls")" = 1 ] || fail "imported twice"
noimport() { reset; echo "$2" > "$s/pools.json"; t setup import && fail "$1"; if called pool.import_pool || called pool.create; then fail "$1"; fi; }
noimport "no pool" '[]'; noimport "only another pool" "[$(p shelf 1 ONLINE)]"
noimport "two pools of that name" "[$(p tank 2 ONLINE),$(p tank 3 ONLINE)]"; noimport "a missing disk" "[$(p tank 2 DEGRADED)]"
TRUENAS_POOL_GUID=9 noimport "another GUID" "[$(p tank 2 ONLINE)]"
unset TRUENAS_POOL SHELF_POLL
pass "the main pool is imported once, only when it is the right one and complete; never created"

reset; export SHELF_PDU_ON=true SHELF_PDU_OFF=true SHELF_PDU_STATE='echo on' SHELF_SCHEDULE='Sun *-*-* 03:00'
t install || fail "install"
grep -qx "ExecStart=$work/tree/truenas/shelf.sh run" "$work/units/homelab-shelf.service" || fail "path of the service"
grep -qx 'OnCalendar=Sun \*-\*-\* 03:00' "$work/units/homelab-shelf.timer" || fail "schedule"
called 'systemctl enable' && fail "timer enabled without --enable"
t install --enable || fail "enable"; called 'systemctl enable --now homelab-shelf.timer' || fail "not enabled"
SHELF_PDU_STATE="" t install && fail "installed without a way to check the PDU"
: > "$s/down"; t install && fail "installed without a login to TrueNAS"
pass "the timer uses this checkout and is switched on only when asked"
