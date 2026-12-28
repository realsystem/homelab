#!/usr/bin/env bash
# Runs on the backup server as root; rebuild/pbs.sh sends it over SSH, so it uses nothing else from the repository.
# Usage: server.sh base [NTP-SERVER...]              package sources, updates, time servers
#        server.sh current                           whether the newest installed kernel is running
#        server.sh datastore NAME LAYOUT MODE DISK-SERIAL...    MODE: ask, --yes, --reuse, --dry-run
#        server.sh jobs NAME GC PRUNE VERIFY KEEP-OPTION...
#        server.sh token NAME TOKEN                  prints "secret ..." and "fingerprint ..."
# All of it can be repeated. No step ever wipes a disk that holds something.
set -euo pipefail
log() { printf '[pbs-server] %s\n' "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }
pbm() { proxmox-backup-manager "$@"; }

base() {
  local src=/etc/apt/sources.list.d f
  export DEBIAN_FRONTEND=noninteractive
  for f in "$src"/*-enterprise.sources; do # needs a subscription
    if [ -f "$f" ] && ! grep -q '^Enabled: no' "$f"; then sed -i -e '/^Enabled:/d' -e '/^Types:/i Enabled: no' "$f"; fi
  done
  # shellcheck source=/dev/null
  . /etc/os-release
  cat > "$src/proxmox.sources" <<S
Types: deb
URIs: http://download.proxmox.com/debian/pbs
Suites: $VERSION_CODENAME
Components: pbs-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
S
  apt-get update -qq
  apt-get -y -qq -o Dpkg::Options::=--force-confold dist-upgrade > /var/log/homelab-upgrade.log 2>&1 \
    || { tail -n 20 /var/log/homelab-upgrade.log >&2; exit 1; }
  apt-get install -y -qq chrony jq smartmontools > /dev/null
  if [ $# -gt 0 ]; then
    printf 'server %s iburst\n' "$@" > /etc/chrony/sources.d/homelab.sources
    if grep -q '^pool ' /etc/chrony/chrony.conf; then sed -i 's/^pool /#&/' /etc/chrony/chrony.conf; fi # only the named ones
    systemctl restart chrony
  fi
  log "$(pbm version | head -n 1)"
}

current() {
  [ "$(uname -r)" = "$(find /boot -name 'vmlinuz-*' -printf '%f\n' | sed 's/^vmlinuz-//' | sort -V | tail -n 1)" ]
}

exists() { pbm datastore list --output-format json | jq -e --arg n "$1" 'any(.[]; .name == $n)' >/dev/null; }

disk_of() { # SERIAL -> kernel name of the one disk with exactly this serial number
  local d found=()
  for d in $(lsblk -dnro NAME,TYPE | awk '$2 == "disk" {print $1}'); do
    if [ "$(udevadm info -q property -n "/dev/$d" | sed -n 's/^ID_SERIAL_SHORT=//p')" = "$1" ]; then found+=("$d"); fi
  done
  [ "${#found[@]}" = 1 ] || die "disks with serial number $1: ${#found[@]}, expected one"
  echo "${found[0]}"
}

datastore() {
  local name="$1" layout="$2" mode="$3" serial d root disks=() used=() part uuid unit; shift 3
  [[ "$name" =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]] || die "not a name for a datastore: $name"
  case "$layout" in
    ext4 | xfs) [ $# = 1 ] || die "$layout takes one disk, not $#" ;;
    single | mirror | raid10 | raidz | raidz2 | raidz3) # the name is also the pool's
      # zpool refuses these only after Proxmox has partitioned the disks, which then no longer count as empty.
      case "$name" in mirror* | raidz* | draid* | spare* | log) die "ZFS reserves the pool name $name: choose another PBS_DATASTORE" ;; esac ;;
    *) die "layout must be ext4, xfs, single, mirror, raid10, raidz, raidz2 or raidz3" ;;
  esac
  if exists "$name"; then log "datastore $name exists; left as it is"; return; fi
  root="$(lsblk -nsro NAME,TYPE "$(findmnt -nvo SOURCE /)" 2>/dev/null | awk '$2 == "disk" {print $1}')" || true
  if [ -z "$root" ]; then root="$(zpool list -vHPL rpool 2>/dev/null | grep -o '/dev/[^[:space:]]*' | xargs -r lsblk -nsro NAME,TYPE | awk '$2 == "disk" {print $1}')" || true; fi
  [ -n "$root" ] || die "cannot tell which disk holds the system; nothing was changed"
  for serial in "$@"; do
    d="$(disk_of "$serial")"
    if grep -qx "$d" <<<"$root"; then die "$serial ($d) holds the system"; fi
    if [[ " ${disks[*]} " == *" $d "* ]]; then die "$serial is listed twice"; fi
    if [ -n "$(lsblk -nro MOUNTPOINTS "/dev/$d" | tr -d '[:space:]')" ]; then die "$serial ($d) is mounted"; fi
    if [ -n "$(wipefs --noheadings "/dev/$d")" ] || [ "$(lsblk -nro NAME "/dev/$d" | wc -l)" != 1 ]; then used+=("$serial ($d)"); fi
    disks+=("$d")
  done

  if [ "$mode" = --dry-run ]; then
    log "$name: $layout on ${disks[*]}$([ "${#used[@]}" = 0 ] || printf '; NOT EMPTY: %s' "${used[*]}")"; return
  fi
  if [ "$mode" = --reuse ]; then
    [ "${#used[@]}" -gt 0 ] || die "the disks are empty: there is nothing to reuse"
    case "$layout" in
      ext4 | xfs)
        part="$(lsblk -nrpo NAME,FSTYPE "/dev/${disks[0]}" | awk -v t="$layout" '$2 == t {print $1}')"
        [ "$(grep -c . <<<"$part")" = 1 ] || die "no single $layout file system on ${disks[0]}"
        uuid="$(blkid -s UUID -o value "$part")"
        # The same mount unit that Proxmox makes for a new datastore.
        unit="$(systemd-escape -p --suffix=mount "/mnt/datastore/$name")"
        printf '[Install]\nWantedBy=multi-user.target\n\n[Unit]\nDescription=Mount datastore %s under /mnt/datastore/%s\n\n[Mount]\nOptions=defaults\nType=%s\nWhat=/dev/disk/by-uuid/%s\nWhere=/mnt/datastore/%s\n' \
          "$name" "$name" "$layout" "$uuid" "$name" > "/etc/systemd/system/$unit"
        mkdir -p "/mnt/datastore/$name"
        systemctl daemon-reload
        systemctl enable --now "$unit" 2>/dev/null || die "cannot mount $part" ;;
      *) # -f: the pool was last used by the system that was installed here before
        zpool list -H -o name "$name" >/dev/null 2>&1 || zpool import -f -d /dev/disk/by-id "$name" || die "no pool $name on these disks" ;;
    esac
    [ -d "/mnt/datastore/$name/.chunks" ] || die "there is no datastore in /mnt/datastore/$name"
    pbm datastore create "$name" "/mnt/datastore/$name" --reuse-datastore true
    log "datastore $name is back, with its backups"; return
  fi
  [ "${#used[@]}" = 0 ] || die "not empty: ${used[*]}. An old datastore: --reuse. To erase a disk, do it by hand (docs/proxmox/PBS.md)"
  [ "$mode" = --yes ] || die "this formats ${disks[*]} ($*) as $layout; repeat with --yes"
  case "$layout" in
    ext4 | xfs) pbm disk fs create "$name" --disk "${disks[0]}" --filesystem "$layout" --add-datastore true ;;
    *) pbm disk zpool create "$name" --devices "$(IFS=,; echo "${disks[*]}")" --raidlevel "$layout" --add-datastore true ;;
  esac
  exists "$name" || die "the datastore was not created"
  log "datastore $name made on ${disks[*]}"
}

job() { # KIND ID OPTION...: make it, or set it to these values
  local kind="$1" id="$2" verb=create; shift 2
  if pbm "$kind" list --output-format json | jq -e --arg i "$id" 'any(.[]; .id == $i)' >/dev/null; then verb=update; fi
  pbm "$kind" "$verb" "$id" "$@"
}
jobs() {
  local name="$1" gc="$2" prune="$3" verify="$4"; shift 4
  pbm datastore update "$name" --gc-schedule "$gc"
  job prune-job "homelab-$name" --store "$name" --schedule "$prune" "$@"
  job verify-job "homelab-$name" --store "$name" --schedule "$verify" --ignore-verified true --outdated-after 30
  log "$name: garbage collection $gc, prune $prune ($*), verify $verify"
}

token() {
  local store="$1" name="$2" out who
  exists "$store" || die "no datastore $store: make it first"
  pbm user list --output-format json | jq -e 'any(.[]; .userid == "pve@pbs")' >/dev/null \
    || pbm user create pve@pbs --comment "Proxmox VE nodes; tokens only" >&2
  # A secret is shown once. If the token exists, whoever asks again has lost it.
  if pbm user list-tokens pve@pbs --output-format json | jq -e --arg t "pve@pbs!$name" 'any(.[]; .tokenid == $t)' >/dev/null; then
    pbm user delete-token pve@pbs "$name" >&2
  fi
  out="$(pbm user generate-token pve@pbs "$name")"
  # A token has at most the rights of its user, so both get them.
  for who in pve@pbs "pve@pbs!$name"; do pbm acl update "/datastore/$store" DatastoreBackup --auth-id "$who" >&2; done
  sed -n 's/.*"value": *"\([^"]*\)".*/secret \1/p' <<<"$out"
  pbm cert info | sed -n 's/^Fingerprint (sha256): */fingerprint /p'
}

verb="${1:-}"
case "$verb" in
  base | current | datastore | jobs | token) shift; "$verb" "$@" ;;
  *) die "usage: server.sh base | current | datastore | jobs | token" ;;
esac
