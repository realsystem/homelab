#!/usr/bin/env bash
# A physical Proxmox Backup Server: installs it over the network without questions, sets it up, makes its datastore
# and connects a Proxmox VE node to it (ADR 0037). Runs on YOUR computer, like rebuild.sh, with the same settings
# directory $REBUILD_DIR and pbs.env in it. Guide: docs/proxmox/PBS.md.
#
# Usage: pbs.sh [--dry-run] check | install --erase SERIAL | setup | datastore [--yes | --reuse] | connect | disarm
#   check      settings, SSH key, boot server, BMC; changes nothing
#   install    ERASES the disk SERIAL and installs Proxmox Backup Server on it. The machine must be off
#   setup      package sources, updates, time servers, root's password and more SSH keys
#   datastore  make the datastore on PBS_DATASTORE_DISKS, with garbage collection, prune and verify jobs. Only on
#              empty disks, and only with --yes. --reuse takes over a datastore that is already on them
#   connect    a user with a token that can only back up and restore its own backups, added as storage to Proxmox VE
#   disarm     withdraw an install offer that was not used
# Every step after "install" can be repeated.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DRY_RUN=0
if [ "${1:-}" = --dry-run ]; then DRY_RUN=1; shift; fi
usage="usage: $0 [--dry-run] check | install --erase SERIAL | setup | datastore [--yes | --reuse] | connect | disarm"
log() { printf '%s [pbs] %s\n' "$(date +%T)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
# shellcheck source-path=SCRIPTDIR source=../lib/ssh-key.sh
. "$here/../lib/ssh-key.sh"

dir="${REBUILD_DIR:-$HOME/.homelab/rebuild}"
for f in rebuild.env pbs.env; do [ -f "$dir/$f" ] || die "no $dir/$f: copy $here/$f.example and fill it in"; done
# Defaults; the settings may replace these functions.
boot() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$BOOT_SSH" "$1"; } # runs a command on the boot server; passes stdin
pbs_bmc() { # pxe | on | off | status
  local a
  case "$1" in
    pxe) a="chassis bootdev pxe"; [ "$PBS_FIRMWARE" = bios ] || a="$a options=efiboot" ;;
    on | off | status) a="chassis power $1" ;;
  esac
  # shellcheck disable=SC2086
  IPMI_PASSWORD="$PBS_BMC_PASSWORD" ipmitool -I lanplus ${PBS_BMC_CIPHER:+-C "$PBS_BMC_CIPHER"} -H "$PBS_BMC_HOST" \
    -L "${PBS_BMC_LEVEL:-OPERATOR}" -U "$PBS_BMC_USER" -E $a
}
# shellcheck source=/dev/null
. "$dir/rebuild.env"
# shellcheck source=/dev/null
. "$dir/pbs.env"
PBS_GATEWAY="${PBS_GATEWAY:-${HOST_GATEWAY:-}}" PBS_DNS="${PBS_DNS:-${HOST_DNS:-}}" PBS_TIMEZONE="${PBS_TIMEZONE:-${HOST_TIMEZONE:-}}"
PBS_COUNTRY="${PBS_COUNTRY:-${HOST_COUNTRY:-}}" PBS_KEYBOARD="${PBS_KEYBOARD:-${HOST_KEYBOARD:-en-us}}"
PBS_FILESYSTEM="${PBS_FILESYSTEM:-ext4}" PBS_FIRMWARE="${PBS_FIRMWARE:-bios}"
: "${PBS_FQDN:?}" "${PBS_CIDR:?}" "${PBS_MAC:?}" "${PBS_DISK_SERIAL:?}" "${PBS_GATEWAY:?}" "${PBS_DNS:?}" "${PBS_TIMEZONE:?}" "${PBS_COUNTRY:?}"
: "${HOST_KEY:?}" "${PXE_URL:?}"
auto_dir="${PXE_AUTO_DIR:-/srv/homelab-pxe/http/auto}"
ip="${PBS_CIDR%/*}"
known="$dir/known_hosts.pbs"
offer="$(tr 'A-F:' 'a-f-' <<<"$PBS_MAC").ipxe"

valid() { # everything that ends up in a file, a pattern or a command line
  [[ "$PBS_MAC" =~ ^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$ ]] || die "PBS_MAC is not a MAC address: $PBS_MAC"
  # The installer reads the serial as a pattern: * and ? would let it take another disk.
  [[ "$PBS_DISK_SERIAL" =~ ^[A-Za-z0-9._:-]+$ ]] || die "PBS_DISK_SERIAL must be the exact serial number"
  [[ "$PBS_FQDN" =~ ^[a-z0-9-]+(\.[a-z0-9-]+)+$ ]] || die "PBS_FQDN must be a full name in lower case, like pbs.home.arpa"
  [[ "$PBS_CIDR" =~ ^[0-9.]+/[0-9]+$ ]] || die "PBS_CIDR needs a prefix length: $PBS_CIDR"
  [ "$ip" != "${HOST_CIDR%/*}" ] || die "PBS_CIDR is the address of the Proxmox VE node"
  case "$PBS_FILESYSTEM" in ext4 | xfs | zfs) ;; *) die "PBS_FILESYSTEM must be ext4, xfs or zfs" ;; esac
  case "$PBS_FIRMWARE" in bios | uefi) ;; *) die "PBS_FIRMWARE must be bios or uefi" ;; esac
  [[ "${PBS_CONSOLE:-ttyS0,115200}" =~ ^ttyS[0-9]+,[0-9]+$ ]] || die "PBS_CONSOLE must look like ttyS1,115200"
  [[ "${PBS_KERNEL_OPTIONS:-}" =~ ^[A-Za-z0-9_.,=:\ -]*$ ]] || die "PBS_KERNEL_OPTIONS has characters that do not belong there"
  case " ${PBS_DATASTORE_DISKS:-} " in *" $PBS_DISK_SERIAL "*) die "PBS_DISK_SERIAL is also in PBS_DATASTORE_DISKS" ;; esac
}
ssh_opts=(-i "$HOST_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=15 -o HashKnownHosts=no)
server() { # COMMAND: run on the backup server as root; passes stdin
  ssh "${ssh_opts[@]}" -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=\"$known\"" "root@$ip" "$1"
}
remote() { # VERB ARGUMENT...: run pbs/server.sh there
  server "bash -s -- $(printf '%q ' "$@")" < "$here/../pbs/server.sh"
}
power() { # on | off, or an error
  local said
  said="$(pbs_bmc status </dev/null)" || die "the BMC does not answer (PBS_BMC_*; an old one may need PBS_BMC_CIPHER=3)"
  [[ "$said" =~ (on|off)[[:space:]]*$ ]] || die "the BMC does not say whether the machine is on: '$said'"
  echo "${BASH_REMATCH[1]}"
}
disarm() { boot "rm -f -- '$auto_dir/answer-pbs.toml' '$auto_dir/$offer'" </dev/null; }

answer() { # the installer's answer file. Its root password is random and nobody knows it.
  local throwaway keys mac
  throwaway="$(openssl passwd -6 "$(openssl rand -hex 24)")"
  mac="$(tr -d : <<<"${PBS_MAC,,}")"
  keys="$({ cat "$HOST_KEY.pub"; cat "$dir/pbs.keys" 2>/dev/null || true; } | tr -d '\r"' | sed -n 's/^[[:space:]]*\([^#[:space:]].*\)$/  "\1",/p')"
  cat <<T
[global]
keyboard = "$PBS_KEYBOARD"
country = "$PBS_COUNTRY"
fqdn = "$PBS_FQDN"
mailto = "${PBS_MAILTO:-root@localhost}"
timezone = "$PBS_TIMEZONE"
root-password-hashed = "$throwaway"
root-ssh-keys = [
$keys
]
reboot-mode = "reboot"

[network]
source = "from-answer"
cidr = "$PBS_CIDR"
dns = "$PBS_DNS"
gateway = "$PBS_GATEWAY"
filter.ID_NET_NAME_MAC = "*$mac"

[network.interface-name-pinning]
enabled = true

[disk-setup]
filesystem = "$PBS_FILESYSTEM"
filter-match = "all"
filter.ID_SERIAL_SHORT = "$PBS_DISK_SERIAL"
T
  [ "$PBS_FILESYSTEM" != zfs ] || echo 'zfs.raid = "raid0"'
}

check() {
  local state
  valid
  check_key
  boot "test -w '$auto_dir' && test -f '$auto_dir/../auto-pbs.ipxe'" </dev/null \
    || die "the boot server is not ready for this (homelab_pxe_auto_operator, homelab_pxe_pbs_iso_url)"
  curl -fsS -o /dev/null -I "$PXE_URL/pbs/proxmox-auto.iso" || die "no unattended Backup Server ISO at $PXE_URL"
  state="$(power)"
  log "settings, SSH key and boot server ready; the machine is $state"
}

installed() { # keeps the new host key aside until the system is there
  rm -f "$dir/.first-contact"
  ssh "${ssh_opts[@]}" -o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=\"$dir/.first-contact\"" "root@$ip" \
    "test \"\$(hostname)\" = '${PBS_FQDN%%.*}' && proxmox-backup-manager version" </dev/null
}

install() { # --erase SERIAL
  local end state
  [ "${1:-} ${2:-}" = "--erase $PBS_DISK_SERIAL" ] \
    || die "install ERASES a disk of the machine: repeat its serial number with --erase, as in PBS_DISK_SERIAL"
  check
  state="$(power)"
  [ "$state" = off ] || die "the machine is on: shut it down first, so that nothing is cut off"
  if [ "$DRY_RUN" = 1 ]; then log "would arm $PBS_MAC and install with:"; answer | sed '/^root-password/d'; return; fi
  # One offer at a time, as in worker.sh: nobody may take the answers of another machine.
  [ -z "$(boot "ls -A '$auto_dir'" </dev/null)" ] || die "another install offer is waiting on the boot server: see $auto_dir there"
  answer | boot "cat > '$auto_dir/answer-pbs.toml'"
  printf '#!ipxe\nset hlconsole %s\nset hloptions %s\nchain %s/auto-pbs.ipxe\n' "${PBS_CONSOLE:-ttyS0,115200}" "${PBS_KERNEL_OPTIONS:-}" "$PXE_URL" \
    | boot "cat > '$auto_dir/$offer'"
  if ! pbs_bmc pxe </dev/null || ! pbs_bmc on </dev/null; then disarm; die "the BMC did not start the machine from the network"; fi
  log "installing Proxmox Backup Server on $PBS_DISK_SERIAL; about 10 to 25 minutes"
  end=$((SECONDS + ${PBS_INSTALL_TIMEOUT:-2700}))
  until installed 2>/dev/null; do
    [ "$SECONDS" -lt "$end" ] || { disarm; die "no Backup Server at $ip; look at the machine's console"; }
    sleep 10
  done
  # The first contact is trusted; the key is pinned from then on.
  mv "$dir/.first-contact" "$known"
  disarm
  log "Proxmox Backup Server is installed; next: $0 setup"
}

setup() {
  local before now end
  if [ "$DRY_RUN" = 1 ]; then log "would set package sources, install updates, set time servers '${PBS_NTP:-Debian default}' and restart if needed"; return; fi
  # shellcheck disable=SC2086
  remote base ${PBS_NTP:-}
  if [ -s "$dir/pbs.root.hash" ]; then # not in the answer file, which the boot server sees
    { printf 'root:'; tr -d '\r\n' < "$dir/pbs.root.hash"; echo; } | server "chpasswd -e"
  fi
  if [ -s "$dir/pbs.keys" ]; then
    # shellcheck disable=SC2016  # expanded there
    server 'while read -r k; do case "$k" in "" | "#"*) ;; *) grep -qxF -- "$k" /root/.ssh/authorized_keys || echo "$k" >> /root/.ssh/authorized_keys ;; esac; done' < "$dir/pbs.keys"
  fi
  if ! remote current; then
    log "restarting for the new kernel"
    before="$(server 'cat /proc/sys/kernel/random/boot_id' </dev/null)"
    server "systemctl reboot" </dev/null || true
    end=$((SECONDS + 900))
    while now="$(server 'cat /proc/sys/kernel/random/boot_id' </dev/null 2>/dev/null || true)"; [ -z "$now" ] || [ "$now" = "$before" ]; do
      [ "$SECONDS" -lt "$end" ] || die "the machine did not come back"; sleep 5
    done
  fi
  log "set up. Web interface: https://$ip:8007"
}

datastore() { # [--yes | --reuse]
  local mode="${1:-}"
  case "$mode" in "" | --yes | --reuse) ;; *) die "$usage" ;; esac
  : "${PBS_DATASTORE:?}" "${PBS_DATASTORE_DISKS:?}" "${PBS_DATASTORE_LAYOUT:?}" "${PBS_KEEP:?}"
  if [ "$DRY_RUN" = 1 ]; then mode=--dry-run; fi
  # shellcheck disable=SC2086
  remote datastore "$PBS_DATASTORE" "$PBS_DATASTORE_LAYOUT" "${mode:-ask}" $PBS_DATASTORE_DISKS
  [ "$DRY_RUN" = 0 ] || return 0
  # shellcheck disable=SC2086
  remote jobs "$PBS_DATASTORE" "${PBS_GC_SCHEDULE:-daily}" "${PBS_PRUNE_SCHEDULE:-02:30}" "${PBS_VERIFY_SCHEDULE:-sat 05:00}" $PBS_KEEP
}

node() { # the Proxmox VE node, with the host key that rebuild.sh pinned or your own SSH settings
  local opts=(-o BatchMode=yes -o ConnectTimeout=8)
  if [ -z "${PBS_PVE_SSH:-}" ]; then
    opts+=(-i "$HOST_KEY" -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -o "UserKnownHostsFile=\"$dir/known_hosts\"")
  fi
  # shellcheck disable=SC2029  # callers quote for the node
  ssh "${opts[@]}" "${PBS_PVE_SSH:-root@${HOST_CIDR%/*}}" "$1"
}
connect() {
  local id="${PBS_STORAGE_ID:-pbs}" name out secret print
  : "${PBS_DATASTORE:?}"
  [[ "$id" =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]] || die "PBS_STORAGE_ID is not a storage name: $id"
  name="$(node hostname </dev/null)" || die "no answer from the Proxmox VE node (PBS_PVE_SSH)"
  [[ "$name" =~ ^[a-z0-9-]+$ ]] || die "the Proxmox VE node gave no host name"
  if node "pvesm status --storage $id" </dev/null >/dev/null 2>&1; then log "$name already has a storage $id; left as it is"; return; fi
  if [ "$DRY_RUN" = 1 ]; then log "would make the token pve@pbs!$name and add the storage $id on $name"; return; fi
  out="$(remote token "$PBS_DATASTORE" "$name")" || die "no token"
  secret="$(sed -n 's/^secret //p' <<<"$out")" print="$(sed -n 's/^fingerprint //p' <<<"$out")"
  if [ -z "$secret" ] || [ -z "$print" ]; then die "the backup server gave no token or fingerprint"; fi
  # On stdin, so that the secret is on no command line of this computer. keep-all: pruning is the server's job.
  # shellcheck disable=SC2016  # expanded there
  node "read -r s; pvesm add pbs $id --server $ip --datastore $PBS_DATASTORE --username 'pve@pbs!$name' --fingerprint '$print' --content backup --prune-backups keep-all=1 --password \"\$s\"" \
    <<<"$secret" || die "Proxmox VE did not accept the storage"
  grep -q active <<<"$(node "pvesm status --storage $id" </dev/null)" || die "the storage $id is not active on $name"
  log "$name can back up to $id. Choose what and when: Datacenter, Backup"
}

wait_ssh() {
  local end=$((SECONDS + 300))
  [ -s "$known" ] || die "no pinned host key in $known: install the machine with this script first"
  until server true </dev/null 2>/dev/null; do [ "$SECONDS" -lt "$end" ] || die "no SSH answer from $ip"; sleep 5; done
}

case "${1:-}" in
  check | disarm) "$1" ;;
  install) shift; install "$@" ;;
  setup | datastore | connect) valid; verb="$1"; shift; [ "$DRY_RUN" = 1 ] && [ "$verb" != datastore ] || wait_ssh; "$verb" "$@" ;;
  *) die "$usage" ;;
esac
