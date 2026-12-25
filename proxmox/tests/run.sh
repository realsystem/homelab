#!/usr/bin/env bash
# Offline checks for the Proxmox layer: inventory rules, dry runs, and VM create
# idempotency against a stub `qm`. Needs bash, python3 and python3-yaml only.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export MOCK_STATE="$work/state" PATH="$here/mock:$PATH" HOME="$work"
mkdir -p "$MOCK_STATE" "$work/.ssh"
echo "ssh-ed25519 AAAA test" > "$work/.ssh/id_ed25519.pub"
export INVENTORY="$work/inventory.yml"
cp "$root/examples/inventory.example.yml" "$INVENTORY"
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; exit 1; }

python3 "$root/lib/inventory.py" validate >/dev/null 2>&1 && fail "example addresses accepted"
pass "example addresses are rejected"
export ALLOW_DOC_ADDRESSES=1
python3 "$root/lib/inventory.py" validate >/dev/null && pass "inventory validates"
sed 's/role: server .*/role: agent/' "$INVENTORY" > "$work/noserver.yml"
INVENTORY="$work/noserver.yml" python3 "$root/lib/inventory.py" validate >/dev/null 2>&1 && fail "no server accepted"
pass "an inventory without exactly one server is rejected"

# The mock stands in for a node, so keys go somewhere writable instead of /root.
# shellcheck disable=SC2016  # literal $HOME for the generated script
sed 's#remote_key="/root/#remote_key="$HOME/#' "$root/vm/vm.sh" > "$work/vm.sh"
mkdir -p "$work/tree/vm"; cp -R "$root/lib" "$work/tree/"; mv "$work/vm.sh" "$work/tree/vm/vm.sh"
vm() { bash "$work/tree/vm/vm.sh" "$@"; }

"$root/orchestrate.sh" --dry-run >/dev/null 2>&1 || fail "orchestrate --dry-run"
pass "orchestrate --dry-run"
vm create all --dry-run >/dev/null 2>&1
[ ! -e "$MOCK_STATE/110.conf" ] || fail "dry run created a VM"
pass "dry run changes nothing"

vm create all >/dev/null 2>&1
grep -q '^protection: 1' "$MOCK_STATE/110.conf" || fail "server not protected"
grep -q '^scsi1: ssd-lvm:200,serial=hl-fast' "$MOCK_STATE/110.conf" || fail "fast disk missing"
grep -q '^scsi0: .*size=100G' "$MOCK_STATE/110.conf" || fail "OS disk not resized"
pass "create makes a protected server VM with the fast disk"
: > "$MOCK_STATE/calls"
vm create all >/dev/null 2>&1
grep -qE 'qm (clone|disk|start)|--scsi1|--net0' "$MOCK_STATE/calls" && fail "second create repeats one-time steps"
pass "second create is idempotent"

# Adding a disk later must not attach a passthrough disk a second time.
sed 's#^\( *\)- {purpose: fast.*#\1- {purpose: data, size_gib: 50, serial: hl-data}\n&#' "$INVENTORY" > "$work/more.yml"
INVENTORY="$work/more.yml" vm create all >/dev/null 2>&1
[ "$(grep -c 'ata-EXAMPLE_' "$MOCK_STATE/110.conf")" = 4 ] || fail "a passthrough disk is attached twice"
[ "$(grep -c 'serial=hl-fast' "$MOCK_STATE/110.conf")" = 1 ] || fail "the fast disk is attached twice"
[ "$(grep -c 'serial=hl-data' "$MOCK_STATE/110.conf")" = 1 ] || fail "the new disk is missing"
pass "adding a disk leaves the others alone"

invalid() { # invalid WHAT SED-EXPRESSION EXPECTED-TEXT
  sed "$2" "$INVENTORY" > "$work/bad.yml"
  local out
  out="$(INVENTORY="$work/bad.yml" python3 "$root/lib/inventory.py" validate 2>&1)" && fail "$1 accepted"
  grep -q "$3" <<<"$out" || fail "$1: wrong message: $out"
  pass "$1 is rejected"
}
invalid "a server without bulk disks" '/ata-EXAMPLE/d' "needs the bulk pool"
invalid "a disk listed twice" 's/EXAMPLE_2/EXAMPLE_1/' "listed twice"

bridge() { env STORAGE_NIC=eno9 MANAGE_BMC_POWER_POLICY=0 "$@" "$root/host/10-host-prep.sh" --dry-run 2>/dev/null; }
grep -qx 'iface vmbr10 inet static' <<<"$(bridge STORAGE_HOST_CIDR=10.0.0.1/24)" || fail "bridge with an address"
grep -qx '    address 10.0.0.1/24' <<<"$(bridge STORAGE_HOST_CIDR=10.0.0.1/24)" || fail "bridge address"
grep -qx 'iface vmbr10 inet manual' <<<"$(bridge)" || fail "bridge without an address"
pass "storage bridge stanza"
grep -q 'iface\|ifreload' <<<"$(bridge STORAGE_NIC=)" && fail "touches the network without STORAGE_NIC"
pass "host preparation without a storage NIC leaves the network alone"

vm destroy k3s-cp-1 >/dev/null 2>&1 && fail "destroy without --yes"
vm destroy k3s-cp-1 --yes >/dev/null 2>&1 && fail "destroy of a protected VM"
[ -e "$MOCK_STATE/110.conf" ] || fail "VM gone"
pass "destroy needs --yes and --unprotect"
vm rebuild k3s-cp-1 --yes --unprotect >/dev/null 2>&1
[ -e "$MOCK_STATE/110.conf" ] || fail "rebuild"
pass "rebuild"

"$root/validate.sh" --dry-run >/dev/null 2>&1 || fail "validate --dry-run"
pass "validate --dry-run"
