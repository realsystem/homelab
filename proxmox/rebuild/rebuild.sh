#!/usr/bin/env bash
# Rebuilds a Proxmox node with its TrueNAS VM from nothing, over the network, without questions (ADR 0033).
# Runs on YOUR computer, not on the node and not on the boot server: settings and secrets stay here, in
# $REBUILD_DIR (default ~/.homelab/rebuild). Guide: docs/proxmox/REBUILD.md.
#
# Usage: rebuild.sh [--dry-run] check | host --erase SERIAL | setup | truenas | storage | all --erase SERIAL | shelf --power-on | k3s | disarm
#   check    read the settings, test the SSH key, reach the boot server and the BMC; changes nothing
#   host     ERASES the node's boot disk SERIAL and installs Proxmox on it through network boot
#   setup    package sources, updates, boot options, packages, saved files, repository
#   truenas  create the TrueNAS VM, install and configure it. No data disk is attached to it
#   storage  attach the disk controllers and import the existing main pool;
#            write the backup shelf's units if it is configured, timer off
#   all      the four steps above in that order
#   shelf    SWITCHES THE BACKUP SHELF ON for a few minutes: import its pool, make the tasks, switch it off,
#            enable the timer. Not part of "all": be there when it runs (docs/proxmox/SHELF.md)
#   k3s      make the k3s VM from $REBUILD_DIR/inventory.yml, deploy into it and test it. Never replaces a VM or
#            a disk. Not part of "all" (docs/proxmox/REBUILD.md, "The k3s step")
#   disarm   withdraw an install offer that was not used
# Every step after "host" can be repeated.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DRY_RUN=0
if [ "${1:-}" = --dry-run ]; then DRY_RUN=1; shift; fi
log() { printf '%s [rebuild] %s\n' "$(date +%T)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

dir="${REBUILD_DIR:-$HOME/.homelab/rebuild}"
[ -f "$dir/rebuild.env" ] || die "no settings: copy $here/rebuild.env.example to $dir/rebuild.env"
# Defaults; the settings may replace these functions, for example where the boot server has no SSH key.
boot() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$BOOT_SSH" "$1"; } # runs a command there; passes stdin
bmc() { # pxe | on | off | status
  local a
  case "$1" in pxe) a="chassis bootdev pxe options=efiboot" ;; on | off | status) a="chassis power $1" ;; esac
  # shellcheck disable=SC2086
  IPMI_PASSWORD="$BMC_PASSWORD" ipmitool -I lanplus -H "$BMC_HOST" -L "${BMC_LEVEL:-OPERATOR}" -U "$BMC_USER" -E $a
}
# shellcheck source=/dev/null
. "$dir/rebuild.env"
: "${HOST_FQDN:?}" "${HOST_CIDR:?}" "${HOST_GATEWAY:?}" "${HOST_DNS:?}" "${HOST_TIMEZONE:?}" "${HOST_COUNTRY:?}"
: "${HOST_BOOT_MAC:?}" "${HOST_NIC_MACS:?}" "${HOST_DISK_SERIAL:?}" "${HOST_KEY:?}" "${PXE_URL:?}"
auto_dir="${PXE_AUTO_DIR:-/srv/homelab-pxe/http/auto}"
ip="${HOST_CIDR%/*}"
known="$dir/known_hosts"
remote=/root/homelab/proxmox

node() { # COMMAND: run on the node as root; passes stdin
  ssh -i "$HOST_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 \
    -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=\"$known\"" "root@$ip" "$1"
}
act() { if [ "$DRY_RUN" = 1 ]; then log "would run: $*"; else "$@"; fi; }
hexhyp() { tr 'A-F:' 'a-f-' <<<"$1"; }
is_mac() { [[ "$1" =~ ^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$ ]]; }

# A file in the armed directory disappears after one download, or after 30 minutes.
arm() { # MAC KIND
  is_mac "$1" || die "not a MAC address: $1"
  printf '#!ipxe\nchain %s/%s.ipxe\n' "$PXE_URL" "$2" | boot "cat > '$auto_dir/$(hexhyp "$1").ipxe'"
}
disarm() {
  boot "rm -f -- '$auto_dir/answer.toml' '$auto_dir/$(hexhyp "$HOST_BOOT_MAC").ipxe' '$auto_dir/$(hexhyp "${TRUENAS_MAC:-none}").ipxe'"
}

answer() { # the installer's answer file, on stdout. Its root password is random and nobody knows it.
  local throwaway macs m
  throwaway="$(openssl passwd -6 "$(openssl rand -hex 24)")"
  for m in $HOST_NIC_MACS; do is_mac "$m" || die "not a MAC address: $m"; done
  cat <<T
[global]
keyboard = "${HOST_KEYBOARD:-en-us}"
country = "$HOST_COUNTRY"
fqdn = "$HOST_FQDN"
mailto = "${HOST_MAILTO:-root@localhost}"
timezone = "$HOST_TIMEZONE"
root-password-hashed = "$throwaway"
root-ssh-keys = ["$(cat "$HOST_KEY.pub")"]
reboot-mode = "reboot"

[network]
source = "from-answer"
cidr = "$HOST_CIDR"
dns = "$HOST_DNS"
gateway = "$HOST_GATEWAY"
T
  # shellcheck disable=SC2086
  set -- $HOST_NIC_MACS
  if [ $# -gt 1 ]; then
    macs="$(printf '"%s", ' "$@")"
    printf '\n[network.bond]\nmode = "active-backup"\nmembers = [%s]\nprimary-interface = "%s"\n' "${macs%, }" "$1"
  else
    printf 'filter.ID_NET_NAME_MAC = "*%s"\n' "$(tr -d : <<<"$1" | tr 'A-F' 'a-f')"
  fi
  # Names that stay when a card is added or moved: nic0, nic1, ...
  printf '\n[network.interface-name-pinning]\nenabled = true\n'
  # The exact serial number, or nothing is installed: a data disk can never be chosen instead.
  cat <<T

[disk-setup]
filesystem = "ext4"
filter-match = "all"
filter.ID_SERIAL_SHORT = "$HOST_DISK_SERIAL"
T
}

# The key is the only way into the new system, so a key that cannot be used must be found before the disk is erased.
check_key() {
  local type blob rest
  [ -s "$HOST_KEY.pub" ] || die "no public key at $HOST_KEY.pub (HOST_KEY)"
  [ "$(grep -c . "$HOST_KEY.pub")" = 1 ] || die "$HOST_KEY.pub must hold exactly one key"
  read -r type blob rest < "$HOST_KEY.pub" || true
  ssh-keygen -l -f "$HOST_KEY.pub" >/dev/null 2>&1 || die "$HOST_KEY.pub is not an SSH public key"
  # Either the agent holds the key, or the private key has no passphrase and belongs to the public one.
  if grep -qF -- "$type $blob" <<<"$(ssh-add -L 2>/dev/null)"; then return; fi
  rest="$(ssh-keygen -y -P '' -f "$HOST_KEY" 2>/dev/null </dev/null)" \
    || die "cannot use $HOST_KEY without a question: missing, readable by others, or it has a passphrase (then: ssh-add $HOST_KEY)"
  [[ "$rest " == "$type $blob "* ]] || die "$HOST_KEY and $HOST_KEY.pub are not a pair"
}

power="" # what the BMC said, set by check
check() {
  check_key
  answer >/dev/null
  boot "test -w '$auto_dir' && test -f '$auto_dir/../auto-proxmox.ipxe'" \
    || die "the boot server is not ready for unattended installs (homelab_pxe_auto_operator)"
  curl -fsS -o /dev/null -I "$PXE_URL/proxmox/proxmox-auto.iso" || die "no unattended Proxmox ISO at $PXE_URL"
  power="$(bmc status)" || die "the BMC does not answer (BMC_HOST, BMC_USER, BMC_PASSWORD)"
  [[ "$power" =~ (on|off)[[:space:]]*$ ]] || die "the BMC does not say whether the node is on: '$power'"
  log "SSH key and boot server ready; BMC says: $power"
}

wait_ssh() { # SECONDS
  local end=$((SECONDS + $1))
  until node true 2>/dev/null; do [ "$SECONDS" -lt "$end" ] || die "no SSH answer from $ip in $1 s"; sleep 5; done
}

host() { # --erase SERIAL
  [ "${1:-} ${2:-}" = "--erase $HOST_DISK_SERIAL" ] \
    || die "host ERASES the node's boot disk: repeat its serial number with --erase, as in HOST_DISK_SERIAL"
  check
  [[ "$power" =~ off[[:space:]]*$ ]] || die "the node is on: shut it down first, so that nothing is cut off"
  if [ "$DRY_RUN" = 1 ]; then log "would arm $HOST_BOOT_MAC and install:"; answer | sed '/^root-password/d'; return; fi
  answer | boot "cat > '$auto_dir/answer.toml'"
  arm "$HOST_BOOT_MAC" auto-proxmox
  rm -f "$known"
  bmc pxe; bmc on
  log "installing Proxmox on $HOST_DISK_SERIAL; about 10 to 20 minutes"
  local end=$((SECONDS + ${HOST_INSTALL_TIMEOUT:-2700}))
  # The first contact after the installation is trusted; the key is pinned from then on.
  until ssh -i "$HOST_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
    -o "UserKnownHostsFile=\"$known\"" "root@$ip" pveversion 2>/dev/null; do
    [ "$SECONDS" -lt "$end" ] || { disarm; die "no Proxmox at $ip; look at the node's console"; }
    sleep 10
  done
  log "Proxmox is installed"
}

setup() {
  act node "bash -s -- '${REPO_URL:-https://github.com/realsystem/homelab}' '${REPO_REF:-main}' '${HOST_CMDLINE:-}'" < "$here/../host/00-base.sh"
  # files/ mirrors the node's file system: proxmox/.env, SSH host keys and the like.
  if [ -d "$dir/files" ]; then
    log "copying $(cd "$dir/files" && find . -type f | wc -l) saved files"
    [ "$DRY_RUN" = 1 ] || tar -C "$dir/files" --owner=0 --group=0 --mode='u=rwX,go=' -cf - . | node "tar -C / --no-overwrite-dir -xf -"
    if [ "$DRY_RUN" = 0 ] && ls "$dir"/files/etc/ssh/ssh_host_*_key.pub >/dev/null 2>&1; then # the old identity is back
      node "systemctl restart ssh"
      sed "s/^/$ip /" "$dir"/files/etc/ssh/ssh_host_*_key.pub > "$known"
      node true || die "the node does not show the saved SSH host keys"
    fi
  fi
  if [ -s "$dir/root.hash" ]; then # not in the answer file, which the boot server sees
    [ "$DRY_RUN" = 1 ] || { printf 'root:'; tr -d '\r\n' < "$dir/root.hash"; echo; } | node "chpasswd -e"
  fi
  act node "$remote/host/10-host-prep.sh"
  act node "[ -f /root/.ssh/id_ed25519 ] || ssh-keygen -q -t ed25519 -N '' -C root@\$(hostname) -f /root/.ssh/id_ed25519"
  if [ "$DRY_RUN" = 0 ] && ! node "[ \"\$(uname -r)\" = \"\$(ls -1 /boot | sed -n 's/^vmlinuz-//p' | sort -V | tail -n1)\" ] && grep -qF -- '${HOST_CMDLINE:-}' /proc/cmdline"; then
    log "restarting for the new kernel and boot options"
    local before; before="$(node 'cat /proc/sys/kernel/random/boot_id')"
    node "systemctl reboot" || true
    local end=$((SECONDS + 900)) now
    while now="$(node 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null || true)"; [ -z "$now" ] || [ "$now" = "$before" ]; do
      [ "$SECONDS" -lt "$end" ] || die "the node did not come back"; sleep 5
    done
  fi
  log "the node is set up"
}

nas_json() { # settings for unattended.py, with the node's own public key added
  local keys
  keys="$(cat "$dir/truenas.keys" 2>/dev/null || true; node 'cat /root/.ssh/id_ed25519.pub')"
  node_python <<<"$(printf '%s\n' "$TRUENAS_MAC" "$TRUENAS_CIDR" "$HOST_GATEWAY" "$HOST_DNS" "$HOST_TIMEZONE" \
    "${TRUENAS_HOSTNAME:-truenas}" "${TRUENAS_DOMAIN:-local}" "$TRUENAS_PASSWORD" "${TRUENAS_SNMP_COMMUNITY:-}" "${TRUENAS_SNMP_LOCATION:-}" "$keys")"
}
node_python() { # turns the lines into JSON on the node, so that this computer needs no Python
  node "python3 -c 'import json,sys
l=sys.stdin.read().splitlines()
k=[\"mac\",\"address\",\"gateway\",\"dns\",\"timezone\",\"hostname\",\"domain\",\"password\",\"snmp_community\",\"snmp_location\"]
d=dict(zip(k,l)); d[\"keys\"]=[x for x in l[len(k):] if x.strip()]; print(json.dumps(d))'"
}

truenas() {
  : "${TRUENAS_MAC:?}" "${TRUENAS_CIDR:?}" "${TRUENAS_PASSWORD:?}"
  local id state
  id="$(node ". $remote/.env; echo \"\$TRUENAS_VMID\"")"
  [ "$(node ". $remote/.env; echo \"\${TRUENAS_MAC,,}\"")" = "${TRUENAS_MAC,,}" ] || die "TRUENAS_MAC differs between rebuild.env and the node's proxmox/.env"
  [ "$DRY_RUN" = 0 ] || { act "create, install and configure VM $id at $TRUENAS_CIDR"; return; }
  if node "qm config $id 2>/dev/null | grep -q ^hostpci"; then die "VM $id already has controllers attached: this step is only for a new VM"; fi
  node "$remote/truenas/vm.sh create"
  state="$(node "qm status $id")"
  if node "test -e /root/.homelab-truenas-installed"; then log "TrueNAS is already installed in VM $id"
  else
    [ "$state" = "status: stopped" ] || die "VM $id is running: stop it first"
    arm "$TRUENAS_MAC" auto-truenas
    node "qm start $id"
    nas_json | node "$remote/truenas/unattended.py install"
    # The installer has finished and closed the new pool; the VM's next start is from its own disk.
    node "qm stop $id && touch /root/.homelab-truenas-installed"
    disarm
  fi
  node "qm status $id | grep -q running || qm start $id"
  nas_json | node "$remote/truenas/unattended.py configure"
  # The node talks to TrueNAS over SSH from here on; it learns the new system's key now.
  node "ssh-keygen -R ${TRUENAS_CIDR%/*} >/dev/null 2>&1; . $remote/.env; ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new \"\$SHELF_TRUENAS_SSH\" true"
  log "TrueNAS answers at ${TRUENAS_CIDR%/*}"
}

storage() {
  local id
  id="$(node ". $remote/.env; echo \"\$TRUENAS_VMID\"")"
  act node "qm shutdown $id --timeout 300 2>/dev/null; qm status $id | grep -q stopped"
  act node "$remote/truenas/vm.sh attach"
  act node "qm start $id"
  act node "$remote/truenas/setup.sh import"
  # Units only. The timer is enabled by "shelf", when somebody has seen the shelf work.
  act node ". $remote/.env; [ -z \"\${SHELF_PDU_ON:-}\" ] || $remote/truenas/install.sh"
  log "the main pool is imported. The shelf is off and its timer too; next, with you there: $0 shelf --power-on"
}

shelf() { # --power-on
  [ "${1:-}" = --power-on ] || die "shelf switches the backup shelf on: add --power-on when you are there"
  node ". $remote/.env; [ -n \"\${SHELF_SOURCES:-}\" ]" || die "SHELF_SOURCES is empty in the node's proxmox/.env: nothing to back up"
  local ok=1
  act node "$remote/truenas/shelf.sh on" || ok=0
  [ "$ok" = 0 ] || act node "$remote/truenas/setup.sh tasks" || ok=0
  # In any case: it exports the pool first, and leaves the power on if it cannot.
  act node "$remote/truenas/shelf.sh off" || die "the shelf is STILL ON: $remote/truenas/shelf.sh status"
  [ "$ok" = 1 ] || die "the shelf is off again, but was not set up"
  act node "$remote/truenas/install.sh --enable"
  log "tasks and timer are on. Test it once: systemctl start homelab-shelf"
}

k3s() {
  local f h out nas=""
  for f in inventory.yml instance.yml age.key; do [ -s "$dir/$f" ] || die "k3s needs $dir/$f (docs/proxmox/REBUILD.md)"; done
  grep -q '^AGE-SECRET-KEY-' "$dir/age.key" || die "$dir/age.key is not an age key"
  [ -z "$(find "$dir/age.key" -perm /077)" ] || die "others can read $dir/age.key: chmod 600 it"
  for f in python3 ansible-playbook; do command -v "$f" >/dev/null || die "$f is missing on this computer"; done
  check_key
  # The same key and the same pinned host keys as this script, for every script and playbook below.
  export INVENTORY="$dir/inventory.yml" PVE_ENV_FILE=/dev/null
  export HOMELAB_SSH_KEY="$HOST_KEY" HOMELAB_KNOWN_HOSTS="$known" HOMELAB_GUEST_KNOWN_HOSTS="$dir/known_hosts.guests"
  export HOMELAB_INSTANCE_FILE="$dir/instance.yml" HOMELAB_AGE_KEY_FILE="$dir/age.key"
  python3 "$here/../lib/inventory.py" validate >/dev/null || die "fix $INVENTORY"

  nas="$(node "[ ! -f $remote/.env ] || { . $remote/.env; echo \"\${TRUENAS_VMID:-}\"; }")" || die "no answer from the node at $ip"
  for h in $(python3 "$here/../lib/inventory.py" hosts); do
    out="$(python3 "$here/../lib/inventory.py" vars "$h")" || die "fix $INVENTORY"
    eval "$out"
    # Values that rebuild.env knows too.
    [ "$VM_NODE" = "${HOST_FQDN%%.*}" ] || die "$h is on $VM_NODE in inventory.yml, but this node is ${HOST_FQDN%%.*} (HOST_FQDN)"
    [ "$NODE_SSH" = "root@$ip" ] || die "proxmox_nodes.$VM_NODE.ssh must be root@$ip, as in HOST_CIDR"
    [ "$C_GATEWAY" = "$HOST_GATEWAY" ] || die "gateway in inventory.yml differs from HOST_GATEWAY"
    case "${VM_IP%/*}" in "$ip" | "${TRUENAS_CIDR%/*}") die "$h has the address of the node or of TrueNAS" ;; esac
    cmp -s "${C_SSH_PUBLIC_KEY_FILE/#\~/$HOME}" "$HOST_KEY.pub" || die "ssh_public_key_file must be the public key of HOST_KEY"
    out="$(node "bash -s -- $(printf '%q ' "$VM_ID" "$VM_HOST" "${VM_IP%/*}" "$VM_MEMORY" "$VM_OS_GIB" "$VM_EXTRA_DISKS" \
      "$C_VM_STORAGE" "$C_SNIPPET_STORAGE" "$C_TEMPLATE_VMID" "$(sed -n 's/.*order=\([0-9]*\).*/\1/p' <<<"$VM_STARTUP")" "$C_MGMT_BRIDGE" "$nas")" \
      < "$here/../vm/preflight.sh")" || die "could not check the node for $h"
    ! grep '^problem: ' <<<"$out" >&2 || die "$h does not fit on $VM_NODE; nothing was changed"
    # A new VM has a new host key. One that exists must show the key it had.
    if [ "$out" = new ] && [ "$DRY_RUN" = 0 ] && [ -f "$HOMELAB_GUEST_KNOWN_HOSTS" ]; then
      ssh-keygen -R "${VM_IP%/*}" -f "$HOMELAB_GUEST_KNOWN_HOSTS" >/dev/null 2>&1 || true
    fi
  done
  # Prints the changes, and refuses a disk or controller that another VM has.
  out="$("$here/../orchestrate.sh" --dry-run template vms)" || die "nothing was changed"
  if [ "$DRY_RUN" = 1 ]; then printf '%s\n' "$out"; log "would then prepare the VM, run ./deploy in it and validate"; return; fi
  "$here/../orchestrate.sh" || die "stopped. What exists is kept; fix the cause and run this step again"
  "$here/../validate.sh" || die "k3s is installed, but a check failed"
  log "k3s works. Its admin kubeconfig: proxmox/out/kubeconfig"
}

case "${1:-}" in
  check | setup | truenas | storage | k3s | disarm) [ "$1" = check ] || [ "$1" = disarm ] || [ "$DRY_RUN" = 1 ] || wait_ssh 600; "$1" ;;
  host) shift; host "$@" ;;
  shelf) shift; shelf "$@" ;;
  all) shift; host "$@"; setup; truenas; storage ;;
  *) die "usage: $0 [--dry-run] check | host --erase SERIAL | setup | truenas | storage | all --erase SERIAL | shelf --power-on | k3s | disarm" ;;
esac
