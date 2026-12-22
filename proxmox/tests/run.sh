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
vm() { INVENTORY="$INVENTORY" bash "$work/tree/vm/vm.sh" "$@"; }

"$root/orchestrate.sh" --dry-run >/dev/null 2>&1 || fail "orchestrate --dry-run"
pass "orchestrate --dry-run"
vm create all --dry-run >/dev/null 2>&1
[ ! -e "$MOCK_STATE/110.conf" ] || fail "dry run created a VM"
pass "dry run changes nothing"

vm create all >/dev/null 2>&1
grep -q '^protection: 1' "$MOCK_STATE/110.conf" || fail "server not protected"
grep -q '^scsi1: local-lvm:200,serial=hl-fast' "$MOCK_STATE/110.conf" || fail "fast disk missing"
grep -q '^scsi0: .*size=100G' "$MOCK_STATE/110.conf" || fail "OS disk not resized"
pass "create makes a protected server VM with the fast disk"
: > "$MOCK_STATE/calls"
vm create all >/dev/null 2>&1
grep -qE 'qm (clone|disk|start)|--scsi1|--net0' "$MOCK_STATE/calls" && fail "second create repeats one-time steps"
pass "second create is idempotent"

vm destroy k3s-cp-1 >/dev/null 2>&1 && fail "destroy without --yes"
vm destroy k3s-cp-1 --yes >/dev/null 2>&1 && fail "destroy of a protected VM"
[ -e "$MOCK_STATE/110.conf" ] || fail "VM gone"
pass "destroy needs --yes and --unprotect"
vm rebuild k3s-cp-1 --yes --unprotect >/dev/null 2>&1
[ -e "$MOCK_STATE/110.conf" ] || fail "rebuild"
pass "rebuild"

"$root/validate.sh" --dry-run >/dev/null 2>&1 || fail "validate --dry-run"
pass "validate --dry-run"
