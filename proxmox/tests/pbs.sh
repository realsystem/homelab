#!/usr/bin/env bash
# Offline checks of rebuild/pbs.sh and pbs/server.sh with a stub machine, boot server and Proxmox VE node. The rules
# that matter: only the named disk can be erased and only on a machine that is off, a datastore is made only on empty
# disks that are named, and no secret reaches the boot server or a log. The real installer: tests/pxe/pbs-install.sh.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export W="$work" HOME="$work" REBUILD_DIR="$work/settings"
mkdir -p "$work/bin" "$work/auto" "$REBUILD_DIR"
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; cat "$work/out" "$work/calls" 2>/dev/null || true; exit 1; }
stub() { cat > "$work/bin/$1"; chmod +x "$work/bin/$1"; }
unset SSH_AUTH_SOCK
ssh-keygen -q -t ed25519 -N '' -C test -f "$work/key"

stub curl <<<$'#!/bin/sh\nexit 0'
stub ipmitool <<<$'#!/bin/sh\necho "ipmitool $*" >> "$W/calls"\necho "Chassis Power is ${POWER:-off}"'
stub ssh <<'STUB'
#!/usr/bin/env bash
c="${*: -1}"
case "$*" in
  *" root@192.0.2.20 "*) # Proxmox VE
    echo "pve: $c" >> "$W/calls"
    case "$c" in
      hostname) echo pve ;;
      "pvesm status"*) [ -e "$W/added" ] && echo "pbs pbs active" ;;
      *"pvesm add"*) read -r s; echo "$s" > "$W/added" ;;
    esac ;;
  *" root@192.0.2.30 "*)
    echo "pbs: $c" >> "$W/calls"
    case "$c" in
      *"proxmox-backup-manager version"*)
        [ "${INSTALL:-ok}" = ok ] || exit 255
        f="$(grep -o 'UserKnownHostsFile="[^"]*"' <<<"$*" | cut -d'"' -f2)"; echo "192.0.2.30 ssh-ed25519 NEW" > "$f" ;;
      *" token "*) cat >/dev/null; printf 'secret SECRET-1\nfingerprint aa:bb\n' ;;
      "bash -s"*) cat >/dev/null ;;
    esac ;;
  *) exec bash -c "$c" ;;
esac
STUB
export PATH="$work/bin:$PATH"
cat > "$REBUILD_DIR/rebuild.env" <<'S'
HOST_CIDR=192.0.2.20/24 HOST_GATEWAY=192.0.2.1 HOST_DNS=192.0.2.1 HOST_TIMEZONE=UTC HOST_COUNTRY=us HOST_KEY="$W/key"
PXE_URL=http://192.0.2.10 PXE_AUTO_DIR="$W/auto"
boot() { bash -c "$1"; }
S
cat > "$work/pbs.env" <<'S'
PBS_FQDN=pbs.test.lan PBS_CIDR=192.0.2.30/24 PBS_MAC=52:54:00:AA:00:30 PBS_DISK_SERIAL=SYS1 PBS_CONSOLE=ttyS1,115200
PBS_KERNEL_OPTIONS="intel_iommu=off" PBS_BMC_HOST=192.0.2.31 PBS_BMC_USER=u PBS_BMC_PASSWORD=TOPSECRET PBS_BMC_CIPHER=3
PBS_DATASTORE=backup PBS_DATASTORE_DISKS="DATA1 DATA2" PBS_DATASTORE_LAYOUT=mirror PBS_KEEP="--keep-daily 7"
sleep() { [ -z "$(ls "$W/auto")" ] || cp -r "$W/auto" "$W/offered"; }
S
printf '# a comment\nssh-ed25519 AAAA "second"\n\n' > "$REBUILD_DIR/pbs.keys"
echo 'HASHED' > "$REBUILD_DIR/pbs.root.hash"
touch "$work/auto-pbs.ipxe"
reset() { cp "$work/pbs.env" "$REBUILD_DIR/pbs.env"; : > "$work/calls"; rm -rf "$work"/auto/* "$work/offered" "$work/added" "$REBUILD_DIR/known_hosts.pbs"; }
p() { bash "$root/rebuild/pbs.sh" "$@" > "$work/out" 2>&1 </dev/null; }
no() { # WHAT MESSAGE COMMAND...
  local what="$1" message="$2"; shift 2
  if p "$@"; then fail "$what: accepted"; fi
  grep -q -- "$message" "$work/out" || fail "$what: wrong message"
  if grep -qE 'bootdev|power on|power off|bash -s|pvesm add' "$work/calls" || [ -n "$(ls "$work/auto")" ]; then fail "$what: something was changed"; fi
  reset
}
set_() { sed -i "s|$1|$2|" "$REBUILD_DIR/pbs.env"; }
reset

no "no serial number" "ERASES" install
no "another serial number" "ERASES" install --erase DATA1
export POWER=on; no "a running machine" "is on: shut it down" install --erase SYS1
export POWER=unknown; no "a BMC that does not know" "does not say whether" install --erase SYS1; unset POWER
set_ SYS1 'S*'; no "a pattern as serial number" "exact serial number" install --erase 'S*'
set_ 'DISKS="DATA1' 'DISKS="SYS1'; no "the system disk as data disk" "also in PBS_DATASTORE_DISKS" install --erase SYS1
set_ 52:54:00:AA:00:30 52:54; no "a bad MAC address" "not a MAC address" install --erase SYS1
set_ 192.0.2.30/24 192.0.2.20/24; no "the address of Proxmox VE" "address of the Proxmox VE node" install --erase SYS1
set_ intel_iommu=off 'a;chain'; no "an odd kernel option" "PBS_KERNEL_OPTIONS" install --erase SYS1
mv "$work/key.pub" "$work/k"; no "no public key" "no public key" install --erase SYS1; mv "$work/k" "$work/key.pub"
mv "$work/auto-pbs.ipxe" "$work/a"; no "a boot server without PBS" "boot server is not ready" check; mv "$work/a" "$work/auto-pbs.ipxe"
no "setup before the installation" "no pinned host key" setup
pass "a wrong disk, machine or moment is refused before any change"

p --dry-run install --erase SYS1 || fail "dry run"
if [ -n "$(ls "$work/auto")" ] || grep -qE 'bootdev|power on' "$work/calls"; then fail "a dry run changed something"; fi
reset; touch "$work/auto/answer.toml"
if p install --erase SYS1; then fail "took the place of another installation"; fi
[ "$(ls "$work/auto")" = answer.toml ] || fail "touched another machine's offer"
reset
# shellcheck disable=SC2016  # expanded in the stub
# The first look comes too early, so that the offer can be seen; then the system answers.
sed -i 's/^        \[ "${INSTALL:-ok}" = ok \].*/        [ -e "$W\/offered" ] \&\& [ "${INSTALL:-ok}" = ok ] || exit 255/' "$work/bin/ssh"
p install --erase SYS1 || fail "install"
[ -z "$(ls "$work/auto")" ] || fail "still armed"
grep -q NEW "$REBUILD_DIR/known_hosts.pbs" || fail "the new host key is not pinned"
diff <(printf '%s\n' '#!ipxe' 'set hlconsole ttyS1,115200' 'set hloptions intel_iommu=off' 'chain http://192.0.2.10/auto-pbs.ipxe') \
  "$work/offered/52-54-00-aa-00-30.ipxe" || fail "boot script"
if grep -rqE 'TOPSECRET|HASHED' "$work/offered"; then fail "a secret on the boot server"; fi
if grep -q TOPSECRET "$work/calls" "$work/out"; then fail "the BMC password is on a command line or in the log"; fi
[ "$(grep -c -- '-C 3 .*bootdev pxe$' "$work/calls")" = 1 ] || fail "network boot of a BIOS machine with an old BMC"
python3 - "$work/offered/answer-pbs.toml" "$work/key.pub" <<'P' || fail "answer file"
import sys, tomllib
a = tomllib.load(open(sys.argv[1], "rb"))
assert a["disk-setup"] == {"filesystem": "ext4", "filter-match": "all", "filter": {"ID_SERIAL_SHORT": "SYS1"}}, a
assert a["network"]["filter"] == {"ID_NET_NAME_MAC": "*525400aa0030"} and a["network"]["cidr"] == "192.0.2.30/24", a
assert a["global"]["root-ssh-keys"] == [open(sys.argv[2]).read().strip(), "ssh-ed25519 AAAA second"], a
assert a["global"]["root-password-hashed"].startswith("$6$") and "hash" not in a["global"]["root-password-hashed"][3:7], a
P
reset; if INSTALL=never PBS_INSTALL_TIMEOUT=0 p install --erase SYS1; then fail "success without an answer"; fi
[ -z "$(ls "$work/auto")" ] || fail "still armed after a failure"
set_ PBS_CONSOLE 'PBS_FIRMWARE=uefi PBS_CONSOLE'; : > "$work/calls"; mkdir -p "$work/offered"; p install --erase SYS1 || fail "install, UEFI"
grep -q 'bootdev pxe options=efiboot' "$work/calls" || fail "network boot of a UEFI machine"
pass "an installation is offered once, names one disk and one network card, and holds no secret"

reset; echo x > "$REBUILD_DIR/known_hosts.pbs"
p setup || fail "setup"
p connect || fail "connect"
[ "$(cat "$work/added")" = SECRET-1 ] || fail "the token did not arrive"
if grep -q SECRET-1 "$work/calls" "$work/out"; then fail "the token is on a command line or in the log"; fi
: > "$work/calls"; p connect || fail "connect, repeated"
if grep -qE ' token |pvesm add' "$work/calls"; then fail "a second connect replaced the token"; fi
pass "connect hands the token over once and shows it nowhere"

reset; echo x > "$REBUILD_DIR/known_hosts.pbs"; set_ 'PBS_KEEP="--keep-daily 7"' ''
no "a datastore without PBS_KEEP" "PBS_KEEP" datastore --yes
pass "a datastore without its retention setting is refused before its disks are formatted"

# pbs/server.sh with a stub system: SYS1 holds /, DATA1 and DATA2 are empty, OLD1 has a file system.
stub lsblk <<'STUB'
#!/usr/bin/env bash
dev="${*: -1}"; dev="${dev##*/}"
case "$*" in
  "-dnro NAME,TYPE") printf 'sda disk\nsdb disk\nsdc disk\nsdd disk\nsde disk\nsdf disk\nsr0 rom\n' ;;
  *-nsro*) printf 'root lvm\nsda3 part\nsda disk\n' ;;
  *MOUNTPOINTS*) if [ "$dev" = sdf ]; then printf '\n/srv\n'; else echo; fi ;;
  *FSTYPE*) printf '/dev/%s \n/dev/%s1 ext4\n' "$dev" "$dev" ;;
  *"NAME /dev/"*) echo "$dev"; if [ "$dev" = sdd ]; then echo sdd1; fi ;;
esac
STUB
stub udevadm <<<$'#!/bin/sh\ncase "$*" in *sda) s=SYS1 ;; *sdb) s=DATA1 ;; *sdc) s=DATA2 ;; *sdd) s=OLD1 ;; *sde) s=TWIN ;; *sdf) s=${TWIN:-MNT1} ;; esac\necho "ID_SERIAL=x$s"; echo "ID_SERIAL_SHORT=$s"'
stub findmnt <<<$'#!/bin/sh\necho /dev/mapper/pbs-root'
stub wipefs <<<$'#!/bin/sh\ncase "$*" in *sdd) echo "0x1fe gpt" ;; esac'
stub proxmox-backup-manager <<'STUB'
#!/usr/bin/env bash
echo "pbm $*" >> "$W/calls"
case "$*" in
  "datastore list"*) if [ -e "$W/store" ]; then echo '[{"name":"backup"}]'; else echo '[]'; fi ;;
  "disk "*) touch "$W/store" ;;
  "prune-job list"*) if [ -e "$W/jobs" ]; then echo '[{"id":"homelab-backup"}]'; else echo '[]'; fi ;;
  "verify-job list"*|"user list "*) echo '[]' ;;
  "user list-tokens"*) echo '[{"tokenid":"pve@pbs!pve"}]' ;;
  "user generate-token"*) printf 'Result: {\n  "tokenid": "pve@pbs!pve",\n  "value": "SECRET-2"\n}\n' ;;
  "cert info") echo "Fingerprint (sha256): aa:bb" ;;
esac
STUB
s() { : > "$work/calls"; bash "$root/pbs/server.sh" "$@" > "$work/out" 2>&1; }
refuse() { # WHAT MESSAGE ARGUMENT...
  local what="$1" message="$2"; shift 2
  if s datastore "$@"; then fail "$what: accepted"; fi
  grep -q -- "$message" "$work/out" || fail "$what: wrong message"
  if grep -qE 'pbm (disk|datastore create)' "$work/calls"; then fail "$what: something was changed"; fi
}
refuse "no --yes" "repeat with --yes" backup ext4 ask DATA1
refuse "the system disk" "holds the system" backup ext4 --yes SYS1
refuse "a disk with data" "not empty: OLD1" backup ext4 --yes OLD1
refuse "one good and one used disk" "not empty: OLD1" backup mirror --yes DATA1 OLD1
refuse "a mounted disk" "is mounted" backup ext4 --yes MNT1
refuse "an unknown disk" "NOPE: 0" backup ext4 --yes NOPE
refuse "part of a serial number" "DATA: 0" backup ext4 --yes DATA
TWIN=TWIN refuse "two disks with one number" "TWIN: 2" backup ext4 --yes TWIN
refuse "a disk listed twice" "listed twice" backup mirror --yes DATA1 DATA1
refuse "two disks for ext4" "takes one disk" backup ext4 --yes DATA1 DATA2
refuse "reuse of empty disks" "nothing to reuse" backup ext4 --reuse DATA1
for name in mirror mirrorx raidz2 draid1 spare log; do
  refuse "the pool name $name" "ZFS reserves" "$name" mirror --yes DATA1 DATA2
done
s datastore logs mirror --dry-run DATA1 DATA2 || fail "a name that only begins like a reserved one"
s datastore mirror ext4 --dry-run DATA1 || fail "ext4 has no reserved names"
s datastore backup mirror --dry-run DATA1 DATA2 || fail "dry run"
if grep -q 'pbm disk' "$work/calls"; then fail "a dry run formatted disks"; fi
s datastore backup mirror --yes DATA1 DATA2 || fail "datastore"
grep -qx 'pbm disk zpool create backup --devices sdb,sdc --raidlevel mirror --add-datastore true' "$work/calls" || fail "zpool"
s datastore backup mirror --yes DATA1 DATA2 || fail "datastore, repeated"
if grep -q 'pbm disk' "$work/calls"; then fail "made it twice"; fi
rm "$work/store"; s datastore backup ext4 --yes DATA1 || fail "ext4"
grep -qx 'pbm disk fs create backup --disk sdb --filesystem ext4 --add-datastore true' "$work/calls" || fail "ext4"
pass "a datastore is made only on named, empty disks, never on the system's"

touch "$work/jobs"; s jobs backup daily 02:30 "sat 05:00" --keep-daily 7 || fail "jobs"
grep -qx 'pbm prune-job update homelab-backup --store backup --schedule 02:30 --keep-daily 7' "$work/calls" || fail "an existing job is updated"
grep -q '^pbm verify-job create homelab-backup .*--schedule sat 05:00' "$work/calls" || fail "a missing job is made"
s token backup pve || fail "token"
[ "$(cat "$work/out")" = $'secret SECRET-2\nfingerprint aa:bb' ] || fail "token output"
[ "$(grep -n 'delete-token' "$work/calls" | cut -d: -f1)" -lt "$(grep -n generate-token "$work/calls" | cut -d: -f1)" ] || fail "a lost token is replaced"
[ "$(grep -c 'acl update /datastore/backup DatastoreBackup' "$work/calls")" = 2 ] || fail "rights"
pass "jobs are repeatable, and the token can back up only to this datastore"
