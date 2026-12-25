#!/usr/bin/env bash
# Offline checks of rebuild/rebuild.sh and truenas/unattended.py. The rules that matter: a machine is erased
# only when its disk is named, the answer file names exactly that disk, no secret reaches the boot server,
# and TrueNAS is installed only when the VM has a single empty disk. Needs bash, openssl, ssh-keygen and Python 3.11.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export REBUILD_DIR="$work/settings" W="$work"
mkdir -p "$work/bin" "$work/auto" "$REBUILD_DIR"
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; cat "$work/out" "$work/calls" 2>/dev/null || true; exit 1; }
printf '#!/bin/sh\nexit 0\n' > "$work/bin/curl"; chmod +x "$work/bin/curl"
export PATH="$work/bin:$PATH"
unset SSH_AUTH_SOCK # not the keys of whoever runs this
ssh-keygen -q -t ed25519 -N '' -C test -f "$work/key"
cat > "$REBUILD_DIR/rebuild.env" <<'E'
HOST_FQDN=n.test HOST_CIDR=192.0.2.20/24 HOST_GATEWAY=192.0.2.1 HOST_DNS=192.0.2.1 HOST_COUNTRY=us HOST_TIMEZONE=UTC
HOST_BOOT_MAC=52:54:00:AA:00:01 HOST_NIC_MACS="${NICS:-52:54:00:aa:00:02 52:54:00:aa:00:01}" HOST_DISK_SERIAL=BOOT1
HOST_KEY="$W/key" PXE_URL=http://192.0.2.10:8069 PXE_AUTO_DIR="$W/auto" TRUENAS_PASSWORD=TOPSECRET HOST_INSTALL_TIMEOUT=0
boot() { echo "boot $1" >> "$W/calls"; case "$1" in "test -w"*) ;; *) sh -c "$1" ;; esac; }
bmc() { echo "bmc $1" >> "$W/calls"; [ "${POWER:-}" != dead ] || return 1; [ "$1" != status ] || echo "Chassis Power is ${POWER:-off}"; }
ssh() { return 1; }
E
r() { bash "$root/rebuild/rebuild.sh" "$@" > "$work/out" 2>&1; }
no() { : > "$work/calls"; if r "${@:2}"; then fail "$1"; fi; if grep -q 'bmc on\|bmc pxe\|> .*auto' "$work/calls"; then fail "$1"; fi; }

no "host without the serial" host
no "all without the serial" all
no "another serial" host --erase DATA1
POWER=on no "a running node" host --erase BOOT1
POWER=dead no "a BMC that does not answer" check
POWER=dead no "a BMC that does not answer" host --erase BOOT1
grep -q 'BMC does not answer' "$work/out" || fail "the message about the BMC"
POWER=unknown no "a BMC that does not know" host --erase BOOT1
NICS="not-a-mac" no "a bad address" host --erase BOOT1
r --dry-run host --erase BOOT1 || fail "dry run"; if [ -n "$(ls "$work/auto")" ]; then fail "a dry run armed"; fi
pass "nothing is armed or switched on unless the node is off and its disk is named"

cp "$work/key" "$work/key.ok"; cp "$work/key.pub" "$work/key.pub.ok"
badkey() { no "$1" check; no "$1" host --erase BOOT1; cp -p "$work/key.ok" "$work/key"; cp "$work/key.pub.ok" "$work/key.pub"; }
rm "$work/key.pub"; badkey "no public key"
: > "$work/key.pub"; badkey "an empty public key"
echo "ssh-ed25519 AAAA test" > "$work/key.pub"; badkey "a broken public key"
cat "$work/key.pub.ok" >> "$work/key.pub"; badkey "two public keys"
rm "$work/key"; badkey "no private key"
ssh-keygen -q -p -P '' -N secret -f "$work/key" >/dev/null
eval "$(ssh-agent -s)" >/dev/null; trap 'kill "$SSH_AGENT_PID" 2>/dev/null || true; rm -rf "$work"' EXIT
ssh-add -q "$work/key.ok"; r check || fail "a key with a passphrase in the agent"
ssh-add -q -D 2>/dev/null; badkey "a key with a passphrase, not in the agent"
ssh-keygen -q -t ed25519 -N '' -f "$work/other"; cp "$work/other.pub" "$work/key.pub"; badkey "a public key of another pair"
r check || fail "a good key"
pass "nothing is erased unless the SSH key will work afterwards"

# The stub node never answers, so this run ends by withdrawing the offer; keep a copy of it first.
# shellcheck disable=SC2016  # expanded when the settings are read
echo 'disarm_copy() { cp -r "$W/auto" "$W/armed"; }; sleep() { :; }; bmc() { case "$1" in status) echo off ;; on) disarm_copy ;; esac; }' >> "$REBUILD_DIR/rebuild.env"
if r host --erase BOOT1; then fail "success without an answer"; fi
[ -z "$(ls "$work/auto")" ] || fail "the offer stays after a failure"
grep -qx 'chain http://192.0.2.10:8069/auto-proxmox.ipxe' "$work/armed/52-54-00-aa-00-01.ipxe" || fail "boot script"
if grep -rq TOPSECRET "$work/armed"; then fail "a secret on the boot server"; fi
python3 - "$work/armed/answer.toml" "$work/key.pub" <<'P' || fail "answer file"
import sys, tomllib
a = tomllib.load(open(sys.argv[1], "rb"))
assert a["disk-setup"] == {"filesystem": "ext4", "filter-match": "all", "filter": {"ID_SERIAL_SHORT": "BOOT1"}}, a
assert a["network"]["bond"] == {"mode": "active-backup", "members": ["52:54:00:aa:00:02", "52:54:00:aa:00:01"], "primary-interface": "52:54:00:aa:00:02"}, a
assert a["network"]["interface-name-pinning"] == {"enabled": True}, a
assert a["global"]["root-ssh-keys"] == [open(sys.argv[2]).read().strip()] and a["global"]["root-password-hashed"].startswith("$6$"), a
P
pass "the answer file names one disk, holds no secret, and is withdrawn after a failure"

# shellcheck disable=SC2016  # expanded when the settings are read
echo 'ssh() { local c="${*: -1}"; echo "node $c" >> "$W/calls"; case "$c" in *"$FAIL"*) return 1 ;; esac; }' >> "$REBUILD_DIR/rebuild.env"
sh_() { : > "$work/calls"; FAIL="$1" r "${@:2}"; }
sh_ none shelf && fail "shelf without --power-on"; if grep -q shelf.sh "$work/calls"; then fail "shelf without --power-on"; fi
sh_ none shelf --power-on || fail "shelf"
[ "$(grep -oE 'shelf.sh (on|off)|setup.sh tasks|install.sh --enable' "$work/calls" | tr '\n' ' ')" = "shelf.sh on setup.sh tasks shelf.sh off install.sh --enable " ] || fail "shelf: order"
for f in "shelf.sh on" "setup.sh tasks" "shelf.sh off"; do
  sh_ "$f" shelf --power-on && fail "shelf: $f failed unnoticed"
  grep -q 'shelf.sh off' "$work/calls" || fail "shelf left on after: $f"; if grep -q enable "$work/calls"; then fail "timer on after: $f"; fi
done
sh_ SHELF_SOURCES shelf --power-on && fail "shelf without sources"; if grep -q 'shelf.sh on' "$work/calls"; then fail "shelf without sources"; fi
sh_ none storage || fail "storage"; if grep -qE 'shelf.sh|--enable' "$work/calls"; then fail "storage touches the shelf"; fi
pass "the shelf is switched on only on request, always switched off again, and its timer comes last"

cat > "$work/websocket.py" <<'P'
# Stand-in for python3-websocket with a TrueNAS installer behind it.
import json, os
class WebSocketException(Exception): pass
class create_connection:
    def __init__(self, *a, **k): pass
    def settimeout(self, t): pass
    def send(self, text):
        m = json.loads(text)
        d = {"name": "sda", "size": 34359738368, "zfs_members": []}
        disks = {"one": [d], "two": [d, dict(d, name="sdb")], "used": [dict(d, zfs_members=["tank"])], "again": [dict(d, zfs_members=["boot-pool"])]}[os.environ["DISKS"]]
        r = {"system_info": {"version": "1", "efi": True}, "list_disks": disks, "list_network_interfaces": [{"name": "e0"}]}.get(m["method"])
        if m["method"] == "install": print(json.dumps(m["params"][0]))
        self.r = json.dumps({"id": m["id"], "result": r})
    def recv(self): return self.r
P
# shellcheck disable=SC2016  # expanded when the stub runs
printf '#!/bin/sh\n[ "$1" != -j ] || echo %s\n' "'[{\"dst\":\"192.0.2.9\",\"lladdr\":\"52:54:00:aa:00:09\"}]'" > "$work/bin/ip"
printf '#!/bin/sh\n' > "$work/bin/ping"; chmod +x "$work/bin/"*
u() { echo '{"mac":"52:54:00:AA:00:09","address":"192.0.2.22/28","password":"TOPSECRET"}' |
  DISKS="$1" PYTHONPATH="$work" PYTHONDONTWRITEBYTECODE=1 python3 "$root/truenas/unattended.py" install > "$work/out" 2>"$work/err"; }
u one || { cat "$work/err"; fail "install"; }
grep -q '"disks": \["sda"\]' "$work/out" || fail "disk"
u again || { cat "$work/err"; fail "repeat after a broken installation"; }
for d in two used; do if u "$d"; then fail "installed with disks: $d"; fi; [ ! -s "$work/out" ] || fail "installed with disks: $d"; done
if grep -q TOPSECRET "$work/err"; then fail "the password is in the log"; fi
pass "TrueNAS is installed only on a single disk that holds no data pool"
