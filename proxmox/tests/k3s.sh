#!/usr/bin/env bash
# Offline checks of "rebuild.sh k3s" and vm/preflight.sh against a stub node. The rules that matter: every
# problem is found before anything changes, no VM or disk is replaced, and no disk or controller goes to two VMs.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
root="$(dirname "$here")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export W="$work" MOCK_STATE="$work/node/qemu-server" HOME="$work" REBUILD_DIR="$work/settings" ALLOW_DOC_ADDRESSES=1
export QEMU_CONF_DIR="$MOCK_STATE" MEMINFO="$work/meminfo" SYS_NET="$work/net"
mkdir -p "$MOCK_STATE" "$work/node/lxc" "$work/bin" "$work/net/vmbr0" "$REBUILD_DIR" "$work/good"
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; cat "$work/out" 2>/dev/null || true; exit 1; }
stub() { cat > "$work/bin/$1"; chmod +x "$work/bin/$1"; }
unset SSH_AUTH_SOCK
ssh-keygen -q -t ed25519 -N '' -C test -f "$work/key"

# The node is this computer: root's commands run here, except those that write outside the test directory.
stub ssh <<'STUB'
#!/usr/bin/env bash
c="${*: -1}"
printf '%s\n' "$*" >> "$W/ssh"
case "$*" in
  *" root@192.0.2.20 "*)
    case "$c" in
      "cat > "* | mkdir*) cat >/dev/null; echo "$c" >> "$MOCK_STATE/calls" ;;
      *) exec bash -c "$c" ;;
    esac ;;
  *) [ "${GUEST:-ok}" = ok ] ;; # the k3s VM
esac
STUB
stub hostname <<<$'#!/bin/sh\necho my-computer'
stub ping <<<$'#!/bin/sh\n[ "${TAKEN:-}" = ping ]'
stub ip <<<$'#!/bin/sh\n[ "${TAKEN:-}" != arp ] || echo "192.0.2.30 dev vmbr0 lladdr 52:54:00:00:00:01 STALE"'
stub ansible-playbook <<'STUB'
#!/bin/sh
echo "play $3 | $ANSIBLE_SSH_COMMON_ARGS" >> "$MOCK_STATE/calls"
case "$3" in *"${BROKEN:-none}"*) exit 2 ;; esac
STUB
stub pvesm <<'STUB'
#!/bin/sh
[ "$1" = status ] || exit 0
echo "Name Type Status Total Used Available %"
echo "local dir active 70000000 0 60000000 0%"
echo "local-lvm lvmthin ${LVM:-active} $((${TOTAL:-141} * 1048576)) 0 $((${FREE:-137} * 1048576)) 2%"
STUB
export PATH="$work/bin:$here/mock:$PATH"

cat > "$work/good/rebuild.env" <<'SETTINGS'
HOST_FQDN=n.test HOST_CIDR=192.0.2.20/24 HOST_GATEWAY=192.0.2.1 HOST_DNS=192.0.2.1 HOST_COUNTRY=us HOST_TIMEZONE=UTC
HOST_BOOT_MAC=52:54:00:aa:00:01 HOST_NIC_MACS=52:54:00:aa:00:01 HOST_DISK_SERIAL=BOOT1 HOST_KEY="$W/key" PXE_URL=http://192.0.2.10
TRUENAS_CIDR=192.0.2.22/24
SETTINGS
cat > "$work/good/inventory.yml" <<SETTINGS
cluster: {template_vmid: 9000, image_url: "https://example.org/i.img", vm_storage: local-lvm, snippet_storage: local,
  mgmt_bridge: vmbr0, storage_bridge: vmbr10, gateway: 192.0.2.1, nameservers: [192.0.2.1], admin_user: ops,
  ssh_public_key_file: "$work/key.pub", repo_url: "https://example.org/r", repo_ref: main}
proxmox_nodes:
  n: {ssh: root@192.0.2.20}
vms:
  - {host: cp, proxmox_node: n, vmid: 110, role: server, ip: 192.0.2.30/24, cores: 4, memory_mb: 32768, os_disk_gib: 40,
     startup: {order: 2, up: 60, down: 180}, hostpci: [], disk_passthrough: [],
     extra_disks: [{purpose: fast, size_gib: 45, serial: hl-fast}, {purpose: bulk, size_gib: 20, serial: hl-bulk}]}
SETTINGS
echo 'homelab_exposure: none' > "$work/good/instance.yml"
echo 'AGE-SECRET-KEY-1TEST' > "$work/good/age.key"; chmod 600 "$work/good/age.key"
# The copy under test looks for the node's settings in the test directory instead of /root.
mkdir -p "$work/remote" "$work/tree"
cp -R "$root"/{lib,vm,template,rebuild,ansible,orchestrate.sh,validate.sh} "$work/tree/"
sed -i "s#^remote=.*#remote=$work/remote#" "$work/tree/rebuild/rebuild.sh"
echo 'TRUENAS_VMID=100' > "$work/remote/.env"

reset() {
  rm -rf "$MOCK_STATE" "$REBUILD_DIR"; mkdir -p "$MOCK_STATE"; cp -Rp "$work/good" "$REBUILD_DIR"
  : > "$MOCK_STATE/calls"; : > "$work/ssh"; rm -f "$work"/node/lxc/*
  printf '%s\n' 'name: truenas' 'memory: 16384' 'startup: order=1,up=120' 'scsi0: local-lvm:vm-100-disk-1,size=32G' \
    'hostpci0: 0000:00:11.4,pcie=1' 'hostpci1: 0000:01:00.0,pcie=1,rombar=0' > "$MOCK_STATE/100.conf"
  printf 'name: tmpl\ntemplate: 1\n' > "$MOCK_STATE/9000.conf"
  echo 'MemTotal:       65000000 kB' > "$MEMINFO"
}
r() { bash "$work/tree/rebuild/rebuild.sh" "$@" > "$work/out" 2>&1; }
changed() { grep -qE '^(qm (set|clone|create|start|disk|destroy|shutdown|template)|play|cat >|mkdir)' "$MOCK_STATE/calls"; }
# no WHAT EXPECTED-MESSAGE: refused, with that message, and nothing was changed.
no() {
  if r k3s; then fail "$1: accepted"; fi
  grep -q -- "$2" "$work/out" || fail "$1: wrong message"
  if changed; then fail "$1: something was changed"; fi
  reset
}
inv() { sed -i "$1" "$REBUILD_DIR/inventory.yml"; }
reset

for f in inventory.yml instance.yml age.key; do rm "$REBUILD_DIR/$f"; no "no $f" "k3s needs .*$f"; done
echo hello > "$REBUILD_DIR/age.key"; no "a wrong age key" "not an age key"
chmod 644 "$REBUILD_DIR/age.key"; no "a readable age key" "others can read"
inv 's/purpose: fast/purpose: other/'; no "a bad inventory" "purpose: fast"
sed -i 's/HOST_FQDN=n/HOST_FQDN=m/' "$REBUILD_DIR/rebuild.env"; no "another node" "this node is m"
inv 's/root@192.0.2.20/root@192.0.2.21/'; no "another node address" "must be root@192.0.2.20"
inv 's/gateway: 192.0.2.1,/gateway: 192.0.2.2,/'; no "another gateway" "differs from HOST_GATEWAY"
inv 's#192.0.2.30/24#192.0.2.22/24#'; no "the address of TrueNAS" "address of the node or of TrueNAS"
inv "s#$work/key.pub#$work/meminfo#"; no "another SSH key" "public key of HOST_KEY"
pass "settings that are missing, wrong or do not match are refused"

export TAKEN=ping; no "an address in use" "already uses the address"
export TAKEN=arp; no "an address in use by a silent machine" "already uses the address"; unset TAKEN
echo 'name: other' > "$MOCK_STATE/110.conf"; no "a taken VM ID" "belongs to another VM: other"
: > "$work/node/lxc/110.conf"; no "an ID of a container" "belongs to a container"
echo 'name: vm' > "$MOCK_STATE/9000.conf"; no "a template ID of a VM" "not a template"
export LVM=inactive; no "inactive storage" "local-lvm is missing or not active"; unset LVM
export FREE=100; no "too little space" "has 100 GiB free, the VM needs 105"; unset FREE
export TOTAL=136; no "disks that may outgrow the storage" "may grow to 32"; unset TOTAL
inv 's/snippet_storage: local/snippet_storage: local-lvm/'; no "a storage without snippets" "cannot hold snippets"
echo 'MemTotal: 52000000 kB' > "$MEMINFO"; no "too little memory beside TrueNAS" "not enough memory"
inv 's/mgmt_bridge: vmbr0/mgmt_bridge: vmbr9/'; no "a missing bridge" "no bridge vmbr9"
inv 's/order: 2/order: 1/'; no "a start before TrueNAS" "must start after TrueNAS"
pass "a node that cannot take the VM is refused before any change"

own() { # own hostpci|disk_passthrough DEVICE [LINE OF THE OTHER VM]
  inv "s/, {purpose: bulk[^}]*}//; s#$1: \[\]#$1: [\"$2\"]#"
  [ -z "${3:-}" ] || echo "$3" >> "$MOCK_STATE/100.conf"
  no "$2 of another VM" "already belongs to another VM"
}
own hostpci 0000:00:11.4
own hostpci 00:11.4
own hostpci 0000:00:11
own hostpci 0000:02:00.1 'hostpci2: host=02:00,pcie=1'
own hostpci 0000:03:00.0 'hostpci2: 0000:04:00.0;0000:03:00.0,pcie=1'
own disk_passthrough /dev/disk/by-id/ata-A 'scsi3: /dev/disk/by-id/ata-A,backup=0'
own disk_passthrough /dev/disk/by-id/ata-A 'sata1: /dev/disk/../disk/by-id/ata-A'
inv 's/disk_passthrough: \[\]/disk_passthrough: [\/dev\/disk\/by-id\/ata-B]/'
no "physical and virtual bulk disks together" "either physical disks or exactly one"
pass "no disk or controller is given to two VMs, under any of its names"

r --dry-run k3s || fail "dry run"
if changed; then fail "a dry run changed something"; fi
grep -q 'qm clone 9000 110' "$work/out" || fail "a dry run does not show the changes"
pass "a dry run shows the VM and changes nothing"

if BROKEN=deploy.yml r k3s; then fail "a failed deploy reported as success"; fi
grep -q 'run this step again' "$work/out" || fail "the message after a failure"
if grep -q kubeconfig.yml "$MOCK_STATE/calls"; then fail "continued after a failure"; fi
cp "$MOCK_STATE/110.conf" "$work/halfway"; : > "$MOCK_STATE/calls"
TAKEN=ping r k3s || fail "the run after a failure" # the address is now in use by this VM itself
if grep -qE 'qm (clone|disk|start|destroy|shutdown|create)|--scsi[12]|--net0' "$MOCK_STATE/calls"; then fail "made something twice"; fi
diff <(sort "$work/halfway") <(sort "$MOCK_STATE/110.conf") || fail "the second run changed the VM"
grep -q '^scsi1: local-lvm:45,serial=hl-fast' "$work/halfway" || fail "no fast disk"
grep -q '^scsi2: local-lvm:20,serial=hl-bulk' "$work/halfway" || fail "no bulk disk"
grep -q '^startup: order=2,' "$work/halfway" || fail "start order"
[ "$(grep -c hostpci "$MOCK_STATE/100.conf")" = 2 ] || fail "TrueNAS was changed"
pass "a run that failed halfway continues, and a repeated run changes nothing"

grep ' root@192.0.2.20 ' "$work/ssh" > "$work/node-calls"; grep '^play' "$MOCK_STATE/calls" > "$work/plays"
grep ' ops@192.0.2.30 ' "$work/ssh" > "$work/vm-calls"
if grep -v "StrictHostKeyChecking=yes.*UserKnownHostsFile=\"$REBUILD_DIR/known_hosts\"" "$work/node-calls"; then fail "a node call without the pinned key"; fi
if grep -v 'accept-new.*known_hosts.guests' "$work/vm-calls"; then fail "a VM call without its own known_hosts"; fi
if grep -v "$work/key.*accept-new.*known_hosts.guests" "$work/plays"; then fail "a playbook without the SSH settings"; fi
if grep 'StrictHostKeyChecking=no' "$work/ssh" "$work/plays"; then fail "host key checking is off"; fi
pass "every connection uses the one key and checks host keys"

if GUEST=broken r k3s; then fail "a failed check reported as success"; fi
grep -q 'a check failed' "$work/out" || fail "the message about the check"
if grep -q '^  all) .*k3s' "$root/rebuild/rebuild.sh"; then fail "k3s became part of all"; fi
pass "a failed check is an error, and k3s is not part of all"
