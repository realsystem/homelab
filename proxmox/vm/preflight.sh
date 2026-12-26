#!/usr/bin/env bash
# Can this Proxmox node take the VM? Runs ON the node and only reads. rebuild.sh sends it over SSH.
# Usage: preflight.sh ID NAME IP MEMORY_MB OS_GIB "GIB:SERIAL ..." STORAGE SNIPPET_STORAGE TEMPLATE_ID ORDER BRIDGE [TRUENAS_ID]
# Prints "new" or "exists", then one line per problem starting with "problem: ".
set -euo pipefail
id=$1 name=$2 ip=$3 memory=$4 os=$5 extra=$6 storage=$7 snippets=$8 template=$9
shift 9
order=$1 bridge=$2 nas="${3:-}"
conf="${QEMU_CONF_DIR:-/etc/pve/qemu-server}" keep_mb=4096
problem() { echo "problem: $*"; }
# Only the current settings: snapshots follow below a [heading].
now() { sed '/^\[/,$d' "$1"; }
mine() { now "$conf/$id.conf" 2>/dev/null; }

for i in "$id" "$template"; do
  [ ! -e "${conf%/*}/lxc/$i.conf" ] || problem "ID $i belongs to a container"
done
if [ -e "$conf/$template.conf" ]; then
  grep -qx 'template: 1' "$conf/$template.conf" || problem "ID $template is a VM, not a template (template_vmid)"
  need=0
else
  need=4
fi
if [ -e "$conf/$id.conf" ]; then
  echo exists
  grep -qx "name: $name" "$conf/$id.conf" || problem "ID $id belongs to another VM: $(sed -n 's/^name: //p' "$conf/$id.conf")"
else
  echo new
  need=$((need + os))
  if ping -c 1 -W 1 "$ip" >/dev/null 2>&1 || ip neigh show "$ip" | grep -q lladdr; then
    problem "something already uses the address $ip"
  fi
fi
for d in $extra; do
  grep -qE "^scsi[0-9]+:.*,serial=${d#*:}(,|\$)" <<<"$(mine || true)" || need=$((need + ${d%%:*}))
done

status() { pvesm status 2>/dev/null | awk -v s="$1" '$1 == s && $3 == "active" {print $2, int($4 / 1048576), int($6 / 1048576)}'; }
read -r _ total free <<<"$(status "$storage")" || true
if [ -z "${total:-}" ]; then problem "storage $storage is missing or not active"
else
  # Thin disks start small and grow: count what every disk may become, or the node's storage fills up later.
  promised=$(for f in "$conf"/*.conf; do [ ! -e "$f" ] || now "$f"; done \
    | awk -v s=" $storage:" 'index($0, s) && match($0, /size=[0-9]+[GT]/) {
        n = substr($0, RSTART + 5, RLENGTH - 6); t += (substr($0, RSTART + RLENGTH - 1, 1) == "T") ? n * 1024 : n } END {print t + 0}')
  [ "$need" -le "$free" ] || problem "$storage has $free GiB free, the VM needs $need"
  [ $((promised + need)) -le "$total" ] || problem "$storage holds $total GiB; its disks may grow to $promised and the VM needs $need more"
fi
read -r kind _ <<<"$(status "$snippets")" || true
case "${kind:-}" in
  "") problem "storage $snippets is missing or not active (snippet_storage)" ;;
  dir | nfs | cifs | btrfs | cephfs) ;;
  *) problem "storage $snippets cannot hold snippets (type $kind)" ;;
esac

others=0
for f in "$conf"/*.conf; do
  if [ ! -e "$f" ] || [ "$f" = "$conf/$id.conf" ] || grep -qx 'template: 1' "$f"; then continue; fi
  m="$(now "$f" | sed -n 's/^memory: \([0-9]*\).*/\1/p')"
  others=$((others + ${m:-512}))
done
have=$(($(sed -n 's/^MemTotal: *\([0-9]*\) kB/\1/p' "${MEMINFO:-/proc/meminfo}") / 1024))
[ $((others + memory + keep_mb)) -le "$have" ] \
  || problem "not enough memory: $have MB, other VMs $others, this one $memory, $keep_mb stays for Proxmox"
[ -e "${SYS_NET:-/sys/class/net}/$bridge" ] || problem "no bridge $bridge (mgmt_bridge)"
if [ -n "$nas" ] && [ -e "$conf/$nas.conf" ]; then
  first="$(now "$conf/$nas.conf" | sed -n 's/^startup:.*order=\([0-9]*\).*/\1/p')"
  [ "${order:-0}" -gt "${first:-0}" ] || problem "k3s must start after TrueNAS: startup order must be above ${first:-0}"
fi
