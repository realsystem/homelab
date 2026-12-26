#!/usr/bin/env bash
# Offline checks of rebuild/worker.sh with a stub machine, boot server and k3s server. The rules that matter:
# only the named disk can be erased, only on a machine that is off, and a machine leaves the cluster empty.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export W="$work" HOME="$work" REBUILD_DIR="$work/settings" ALLOW_DOC_ADDRESSES=1
mkdir -p "$work/bin" "$work/auto" "$REBUILD_DIR/machines"
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; cat "$work/out" "$work/calls" 2>/dev/null || true; exit 1; }
stub() { cat > "$work/bin/$1"; chmod +x "$work/bin/$1"; }
unset SSH_AUTH_SOCK
ssh-keygen -q -t ed25519 -N '' -C test -f "$work/key"

stub ssh <<'STUB'
#!/usr/bin/env bash
c="${*: -1}"
case "$*" in
  *" ops@192.0.2.30 "*) # the k3s server
    echo "server: $c" >> "$W/calls"
    case "$c" in
      true) [ "${SERVER:-ok}" = ok ] ;;
      *"list set"*) [ ! -e "$W/open" ] || echo "elements = { 192.0.2.41, 192.0.2.40 }" ;;
      *" drain "*) [ "${DRAIN:-ok}" = ok ] ;;
      *" logs "*) echo "${POD:-reached}" ;;
    esac ;;
  *" ops@192.0.2.40 "*) # the machine
    echo "machine: $c" >> "$W/calls"
    case "$c" in
      *poweroff*) echo off > "$W/power" ;;
      *hostname*)
        [ "${INSTALL:-ok}" = ok ] || exit 255
        f="$(grep -o 'UserKnownHostsFile="[^"]*"' <<<"$*" | cut -d'"' -f2)"; echo "192.0.2.40 ssh-ed25519 NEW" > "$f" ;;
    esac ;;
  *) exec bash -c "$c" ;;
esac
STUB
stub ansible-playbook <<<$'#!/bin/sh\necho "play $*" >> "$W/calls"\ncase "$*" in *deploy.yml*) [ -n "${STAYS_CLOSED:-}" ] || touch "$W/open" ;; esac'
stub ansible <<<$'#!/bin/sh\n[ -z "${NO_NETADDR:-}" ]'
export PATH="$work/bin:$PATH"

cat > "$REBUILD_DIR/rebuild.env" <<'SETTINGS'
HOST_GATEWAY=192.0.2.1 HOST_DNS=192.0.2.1 HOST_KEY="$W/key" PXE_URL=http://192.0.2.10 PXE_AUTO_DIR="$W/auto"
boot() { bash -c "$1"; }
SETTINGS
cat > "$REBUILD_DIR/machines/w1.env" <<'SETTINGS'
machine_bmc() {
  echo "bmc $1" >> "$W/calls"
  case "$1" in status) echo "Chassis Power is $(cat "$W/power")" ;; on) echo on > "$W/power"; ls "$W/auto" > "$W/offered" ;; esac
}
SETTINGS
cat > "$work/inventory.yml" <<SETTINGS
cluster: {template_vmid: 9000, image_url: "https://example.org/i.img", vm_storage: local-lvm, snippet_storage: local,
  mgmt_bridge: vmbr0, storage_bridge: vmbr10, gateway: 192.0.2.1, nameservers: [192.0.2.1], admin_user: ops,
  ssh_public_key_file: "$work/key.pub", repo_url: "https://example.org/r", repo_ref: main}
proxmox_nodes:
  n: {ssh: root@192.0.2.20}
vms:
  - {host: cp, proxmox_node: n, vmid: 110, role: server, ip: 192.0.2.30/24, cores: 4, memory_mb: 32768, os_disk_gib: 40,
     extra_disks: [{purpose: fast, size_gib: 45, serial: hl-fast}, {purpose: bulk, size_gib: 20, serial: hl-bulk}]}
machines:
  - {host: w1, ip: 192.0.2.40/24, boot_mac: "52:54:00:AA:00:40", disk_serial: WD-1, firmware: bios, taints: ["a=b:NoSchedule"], labels: {x: y}}
SETTINGS
echo 'homelab_exposure: none' > "$REBUILD_DIR/instance.yml"
touch "$work/auto-ubuntu.ipxe" "$REBUILD_DIR/known_hosts.guests"
reset() {
  cp "$work/inventory.yml" "$REBUILD_DIR/inventory.yml"; echo off > "$work/power"; : > "$work/calls"
  echo "192.0.2.40 ssh-ed25519 OLD" > "$REBUILD_DIR/known_hosts.guests"; rm -f "$work/open" "$work/offered" "$work"/auto/*
}
w() { bash "$root/rebuild/worker.sh" "$@" > "$work/out" 2>&1 </dev/null; }
touched() { grep -qE '^(bmc (pxe|on|off)|play|machine: .*poweroff)' "$work/calls" || [ -n "$(ls "$work/auto")" ]; }
no() { # WHAT MESSAGE COMMAND...
  local what="$1" message="$2"; shift 2
  if w "$@"; then fail "$what: accepted"; fi
  grep -q -- "$message" "$work/out" || fail "$what: wrong message"
  if touched; then fail "$what: something was changed"; fi
  reset
}
inv() { sed -i "$1" "$REBUILD_DIR/inventory.yml"; }
reset

no "no serial number" "ERASES" install w1
no "another serial number" "ERASES" install w1 --erase WD-2
no "all with another serial number" "ERASES" all w1 --erase WD-2
no "an unknown machine" "not listed under machines" install w2 --erase WD-1
echo on > "$work/power"; no "a running machine" "is on: shut it down" install w1 --erase WD-1
inv 's/WD-1/W*/'; no "a pattern as serial number" "disk_serial must be" install w1 --erase 'W*'
inv 's/52:54:00:AA:00:40/52:54/'; no "a bad MAC address" "boot_mac must be" install w1 --erase WD-1
inv 's#192.0.2.40/24#192.0.2.30/24#'; no "the server's address" "must be used once" install w1 --erase WD-1
export SERVER=down; no "no k3s server" "no answer from the k3s server" install w1 --erase WD-1
echo on > "$work/power"; no "off without the server" "nothing was changed" off w1; unset SERVER
export NO_NETADDR=1; no "an Ansible that cannot join" "netaddr" all w1 --erase WD-1; unset NO_NETADDR
pass "a wrong disk, machine or moment is refused before any change"

w --dry-run install w1 --erase WD-1 || fail "dry run"
if touched; then fail "a dry run changed something"; fi
grep -v '\[worker\]' "$work/out" > "$work/user-data"
python3 - "$work/user-data" "$work/guard" "$(cat "$work/key.pub")" <<'P' || fail "the installer's answers"
import sys, yaml
a = yaml.safe_load(open(sys.argv[1]))["autoinstall"]
assert a["storage"]["layout"] == {"name": "direct", "match": {"serial": "*WD-1"}}
assert a["ssh"] == {"install-server": True, "allow-pw": False, "authorized-keys": [sys.argv[3]]}
lan = a["network"]["ethernets"]["lan"]
assert lan["match"] == {"macaddress": "52:54:00:aa:00:40"} and lan["addresses"] == ["192.0.2.40/24"]
assert a["identity"]["hostname"] == "w1" and len(a["early-commands"]) == 1
open(sys.argv[2], "w").write(a["early-commands"][0])
P
# The installer runs this before it writes to a disk.
guard() { # DISK... as SERIAL_SHORT/SERIAL
  rm -rf "$work/sys"; mkdir -p "$work/sys/loop0"
  local d
  for d in "$@"; do mkdir -p "$work/sys/$((++n))"; printf 'ID_SERIAL=%s\nID_SERIAL_SHORT=%s\n' "${d#*/}" "${d%/*}" > "$work/sys/$n/p"; done
  # shellcheck disable=SC2317,SC2329  # called by the guard
  (udevadm() { cat "$work/sys/${5##*/}/p"; }; eval "$(sed "s#/sys/block#$work/sys#" "$work/guard")") >/dev/null 2>&1
}
n=0
guard WD-1/WDC_WD-1 S2/DISK_S2 || fail "the guard refuses the right disk"
if guard S2/DISK_S2; then fail "the guard accepts a machine without the disk"; fi
if guard WD-1/WDC_WD-1 WD-1/WDC_WD-1; then fail "the guard accepts two disks with the number"; fi
if guard WD-1/WDC_WD-1 XWD-1/WDC_XWD-1; then fail "the guard accepts a second disk that fits the pattern"; fi
pass "a dry run shows the answers, and the installer refuses a wrong or doubtful disk"

w install w1 --erase WD-1 || fail "install"
diff <(printf '%s\n' 52-54-00-aa-00-40.ipxe meta-data user-data) "$work/offered" || fail "what was offered"
[ "$(grep -n '^bmc pxe' "$work/calls" | cut -d: -f1)" -lt "$(grep -n '^bmc on' "$work/calls" | cut -d: -f1)" ] || fail "order"
[ -z "$(ls "$work/auto")" ] || fail "still armed"
[ "$(grep -c '192.0.2.40' "$REBUILD_DIR/known_hosts.guests")$(grep -c NEW "$REBUILD_DIR/known_hosts.guests")" = 11 ] || fail "the new host key is not pinned"
reset; touch "$work/auto/answer.toml"
if w install w1 --erase WD-1; then fail "took the place of another installation"; fi
[ "$(ls "$work/auto")$(grep -c 'bmc on' "$work/calls")" = answer.toml0 ] || fail "touched another machine's offer"
reset
if INSTALL=never MACHINE_INSTALL_TIMEOUT=1 w install w1 --erase WD-1; then fail "a failed installation reported as success"; fi
[ -z "$(ls "$work/auto")" ] || fail "still armed after a failure"
grep -q OLD "$REBUILD_DIR/known_hosts.guests" || fail "forgot the old key without need"
pass "an installation is offered once, withdrawn afterwards, and the new host key is pinned"

reset; echo on > "$work/power"
w join w1 || fail "join"
grep -q 'play.*deploy.yml' "$work/calls" || fail "did not open the firewall"
grep -q 'play.*guest-prep.yml --limit w1$' "$work/calls" || fail "prepared more than the machine"
grep -q 'play.*join-agents.yml --limit server:w1$' "$work/calls" || fail "join limit"
: > "$work/calls"; w join w1 || fail "second join"
if grep -q deploy.yml "$work/calls"; then fail "deployed again without need"; fi
if POD=nothing w join w1; then fail "a worker without cluster network reported as success"; fi
rm "$work/open"; if STAYS_CLOSED=1 w join w1; then fail "went on behind a closed firewall"; fi
HOMELAB_MACHINES="" INVENTORY="$work/inventory.yml" python3 "$root/lib/inventory.py" --list > "$work/list"
python3 -c "
import json; d = json.load(open('$work/list')); a = d['all']['vars']
assert d['agent']['hosts'] == [] and 'w1' not in d['_meta']['hostvars']
assert a['pve_workers_v4'] == ['192.0.2.40'] and a['pve_addresses']['w1'] == '192.0.2.40'" || fail "other playbooks would wait for a machine that is off"
pass "join opens the firewall once, tests the network from a pod, and leaves other playbooks alone"

reset; echo on > "$work/power"
if DRAIN=stuck w off w1; then fail "switched off a machine that is in use"; fi
if grep -qE 'poweroff|delete node' "$work/calls"; then fail "switched off a machine that is in use"; fi
grep -q 'uncordon w1' "$work/calls" || fail "left it closed for pods"
: > "$work/calls"; w off w1 || fail "off"
[ "$(grep -nE ' drain ' "$work/calls" | cut -d: -f1)" -lt "$(grep -n poweroff "$work/calls" | cut -d: -f1)" ] || fail "off before it was empty"
[ "$(tail -n 1 "$work/calls" | grep -c 'delete node w1')" = 1 ] || fail "the node stays in the cluster"
w off w1 || fail "off, repeated"
w on w1 || fail "on"
[ "$(cat "$work/power")" = on ] || fail "still off"
pass "off empties the machine first and removes it from the cluster; on brings it back"

# The guard, with a stub k3s that says what the test wants.
stub k3s <<<$'#!/bin/sh\necho "$*" >> "$W/k3s"\ncase "$(cat "$W/node")" in joined) echo True ;; away) echo refused >&2; exit 1 ;; removed) echo "(NotFound)" >&2; exit 1 ;; notready) echo False ;; esac'
stub systemctl <<<$'#!/bin/sh\necho "systemctl $*" >> "$W/calls"'
stub logger <<<$'#!/bin/sh\nexit 0'
stub wall <<<$'#!/bin/sh\nexit 0'
guard_run() { # NODE-STATE SECONDS
  echo "$1" > "$work/node"; : > "$work/calls"
  GUARD_RUN_DIR="$work/run" GUARD_CONSOLE="$work/console" GUARD_INTERVAL=0.2 GUARD_QUIET=0 GUARD_MINUTES="${MINUTES:-0}" \
    timeout "$2" bash "$root/ansible/files/homelab-worker-guard" "${3:-run}" > "$work/out" 2>&1 || [ $? = 124 ]
}
guard_run joined 1; if grep -q poweroff "$work/calls"; then fail "the guard switches off a worker that is in the cluster"; fi
for s in away notready; do guard_run "$s" 3; grep -q '^systemctl poweroff' "$work/calls" || fail "the guard leaves a worker on without a cluster ($s)"; done
MINUTES=10 guard_run away 1; if grep -q poweroff "$work/calls"; then fail "the guard does not wait"; fi
grep -q 'Shutdown in 10 min' "$work/console" || fail "no warning on the screen"
MINUTES=10 guard_run removed 1; [ "$(grep -c 'restart --no-block k3s-agent' "$work/calls")" = 1 ] || fail "a removed worker does not register again"
guard_run away 2 hold; guard_run away 1; if grep -q poweroff "$work/calls"; then fail "the guard ignores hold"; fi
guard_run away 2 release; guard_run away 3; grep -q '^systemctl poweroff' "$work/calls" || fail "release"
pass "the guard shuts down a worker without a cluster, after the wait, unless it is on hold"

ago() { date -u -d "-$1 seconds" +%Y-%m-%dT%H:%M:%SZ; }
stub k3s <<<$'#!/bin/sh\ncase "$*" in *"get nodes"*) echo "$*" | grep -q on-demand=true && cat "$W/nodes" ;; *) echo "$*" >> "$W/calls" ;; esac'
printf '%s\n' "here True $(ago 9000)" "gone Unknown $(ago 400)" "just Unknown $(ago 20)" "down False $(ago 400)" > "$work/nodes"; : > "$work/calls"
bash "$root/ansible/files/homelab-worker-reaper" > "$work/out" || fail "the cleaner"
[ "$(grep -oE 'delete node [a-z]+' "$work/calls" | tr '\n' ' ')" = "delete node gone delete node down " ] || fail "the cleaner removed the wrong nodes"
: > "$work/nodes"; bash "$root/ansible/files/homelab-worker-reaper" > "$work/out" || fail "the cleaner without workers"
pass "the server removes only on-demand workers that have been away for some minutes"

