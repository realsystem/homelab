#!/bin/bash
# Installs the real Proxmox Backup Server over the network into a virtual machine, with the repository's own steps:
# ./deploy's pxe-server playbook makes this machine the boot server, then rebuild/pbs.sh does the rest (ADR 0037).
# The machine boots the old way (BIOS), has a processor model from 2010, and disks that report a WWN like the
# volumes of a RAID controller. Checked: only the named disk is written, the machine is offered the installer once,
# a backup made with the new token can be restored, and a second installation leaves the datastore alone.
# ONLY for a machine that can be thrown away (CI `pbs-install`): it installs packages and services and sets up NAT.
# Needs root, 12 GB of memory, 20 GB of disk and the internet. Takes 15 to 40 minutes with KVM.
set -euo pipefail
cd "$(dirname "$0")/../.."
[ "${CI:-}" = true ] || [ "${1:-}" = --this-machine-is-disposable ] || { echo "read the header first"; exit 1; }

iso_url=https://enterprise.proxmox.com/iso/proxmox-backup-server_4.2-1.iso
iso_sha256=2fb299deac3929253712c9c3dfc9237edbe70af83c8848467616b771a1d5453e
sys=5001438000000001 data=5001438000000002 zfs="5001438000000003 5001438000000004"
export W; W=$(mktemp -d); chmod 755 "$W"
export HOME="$W/home" REBUILD_DIR="$W/settings"
mkdir -p "$HOME/.ssh" "$REBUILD_DIR"
cleanup() {
  rc=$?
  if [ "$rc" != 0 ]; then
    for f in "$W"/console*.log "$W/qemu.log"; do echo "==> $f"; tail -c 6000 "$f" 2>/dev/null | tr -d '\000' | tail -n 60 || true; done
    tail -n 20 /var/log/nginx/homelab-pxe*.log || true
    journalctl -u homelab-pxe -u homelab-pxe-oneshot --no-pager -n 40 || true
  fi
  if [ -f "$W/pid" ]; then kill "$(cat "$W/pid")" 2>/dev/null || true; fi
  ip netns del pbs-router 2>/dev/null || true
}
trap cleanup EXIT
step() { echo; echo "== $(date +%T) $*"; }
bad() { echo "FAIL: $*"; exit 1; }

step "network: a bridge to the internet, and a router that hands out addresses"
ip link add hlbr0 type bridge
ip addr add 192.0.2.1/24 dev hlbr0
ip link set hlbr0 up
ip tuntap add hltap0 mode tap
ip link set hltap0 master hlbr0 up
ip netns add pbs-router
ip link add hlrt0 type veth peer name eth0 netns pbs-router
ip link set hlrt0 master hlbr0 up
ip -n pbs-router addr add 192.0.2.2/24 dev eth0
ip -n pbs-router link set eth0 up
ip netns exec pbs-router dnsmasq --port=0 --conf-file=/dev/null --interface=eth0 --bind-interfaces --pid-file= \
  --dhcp-range=192.0.2.100,192.0.2.150,1h --dhcp-option=3,192.0.2.1 --dhcp-leasefile="$W/leases"
sysctl -qw net.ipv4.ip_forward=1
iptables -t nat -I POSTROUTING -s 192.0.2.0/24 ! -d 192.0.2.0/24 -j MASQUERADE
iptables -I FORWARD -i hlbr0 -j ACCEPT
iptables -I FORWARD -o hlbr0 -j ACCEPT

step "boot server"
cat > "$W/instance.yml" <<S
homelab_pxe_enabled: true
homelab_pxe_interface: hlbr0
homelab_pxe_ubuntu_enabled: false
homelab_pxe_pbs_iso_url: $iso_url
homelab_pxe_pbs_iso_sha256: $iso_sha256
homelab_pxe_auto_operator: root
S
play() { ANSIBLE_CONFIG=ansible.cfg ansible-playbook ansible/playbooks/pxe-server.yml -e "@$W/instance.yml" | tee "$W/play.log" | grep -vE '^(ok|skipping|$)' || true; grep -q 'failed=0 ' "$W/play.log"; }
play
play
grep -q ' changed=0 ' "$W/play.log" || bad "a second run changes something"

step "settings"
ssh-keygen -q -t ed25519 -N '' -f "$W/key"
cat > "$REBUILD_DIR/rebuild.env" <<'S'
HOST_CIDR=192.0.2.20/24 HOST_GATEWAY=192.0.2.1 HOST_DNS=1.1.1.1 HOST_TIMEZONE=America/Los_Angeles HOST_COUNTRY=us
HOST_KEY="$W/key" PXE_URL=http://192.0.2.1:8069
boot() { bash -c "$1"; }
S
cat > "$REBUILD_DIR/pbs.env" <<S
PBS_FQDN=backup1.test.lan PBS_CIDR=192.0.2.30/24 PBS_MAC=52:54:00:12:34:30 PBS_DISK_SERIAL=$sys
PBS_CONSOLE=ttyS1,115200 PBS_KERNEL_OPTIONS=intel_iommu=off PBS_NTP="0.pool.ntp.org 1.pool.ntp.org"
PBS_DATASTORE=backup PBS_DATASTORE_DISKS=$data PBS_DATASTORE_LAYOUT=ext4 PBS_KEEP="--keep-daily 7 --keep-weekly 4"
PBS_PVE_SSH=pve-stub
S
cat >> "$REBUILD_DIR/pbs.env" <<'S'
pbs_bmc() { # a virtual machine instead of a BMC
  local accel=tcg order=c n
  case "$1" in
    status) if kill -0 "$(cat "$W/pid" 2>/dev/null)" 2>/dev/null; then echo "Chassis Power is on"; else echo "Chassis Power is off"; fi ;;
    pxe) touch "$W/bootdev" ;;
    on)
      if [ -w /dev/kvm ]; then accel=kvm; fi
      if [ -e "$W/bootdev" ]; then rm "$W/bootdev"; order=c,once=n; fi
      n=$(($(cat "$W/n" 2>/dev/null || echo 0) + 1)); echo "$n" > "$W/n"
      qemu-system-x86_64 -daemonize -pidfile "$W/pid" -machine pc -accel "$accel" -cpu Westmere -smp 4 -m "${VM_MEMORY:-8192}" -display none \
        -boot "order=$order" -device virtio-rng-pci -device virtio-scsi-pci \
        -drive "if=none,id=sys,format=raw,file=$W/sys.img,discard=unmap" -device scsi-hd,drive=sys,wwn=0x5001438000000001 \
        -drive "if=none,id=data,format=raw,file=$W/data.img,discard=unmap" -device scsi-hd,drive=data,wwn=0x5001438000000002 \
        -drive "if=none,id=z1,format=raw,file=$W/z1.img,discard=unmap" -device scsi-hd,drive=z1,wwn=0x5001438000000003 \
        -drive "if=none,id=z2,format=raw,file=$W/z2.img,discard=unmap" -device scsi-hd,drive=z2,wwn=0x5001438000000004 \
        -netdev tap,id=n1,ifname=hltap0,script=no,downscript=no -device e1000,netdev=n1,mac=52:54:00:12:34:30 \
        -netdev user,id=n2,restrict=on -device e1000,netdev=n2,mac=52:54:00:12:34:31,romfile= \
        -serial "file:$W/console$n-a.log" -serial "file:$W/console$n-b.log" -D "$W/qemu.log" ;;
  esac
}
S
truncate -s 32G "$W/sys.img"; truncate -s 10G "$W/data.img" "$W/z1.img" "$W/z2.img"
openssl passwd -6 test-password > "$REBUILD_DIR/pbs.root.hash"
cat > "$HOME/.ssh/config" <<S
Host pve-stub
  HostName 192.0.2.30
  User root
  IdentityFile $W/key
  StrictHostKeyChecking accept-new
  UserKnownHostsFile $W/known_stub
S
# ssh reads the configuration of the user's real home directory, not of \$HOME.
real=$(getent passwd root | cut -d: -f6); mkdir -p "$real/.ssh"; cat "$HOME/.ssh/config" >> "$real/.ssh/config"
pbs() { proxmox/rebuild/pbs.sh "$@"; }
on_pbs() { ssh -o BatchMode=yes pve-stub "$1" </dev/null; }

step "check, and a wrong serial number"
pbs check
if pbs install --erase "$data"; then bad "accepted another disk"; fi

step "install"
pbs install --erase "$sys"
[ "$(du -ck "$W/data.img" "$W/z1.img" "$W/z2.img" | tail -n 1 | cut -f1)" = 0 ] || bad "the installer wrote to the data disk"
[ -z "$(ls /srv/homelab-pxe/http/auto)" ] || bad "still armed"
on_pbs 'hostname -f; pveversion 2>/dev/null; proxmox-backup-manager version; cat /proc/cmdline; free -m; lsblk -o NAME,SIZE,TYPE,MOUNTPOINTS; cat /etc/network/interfaces; ls /etc/apt/sources.list.d; find /lib/firmware -name "bnx2-*" | head; modinfo -n hpsa bnx2'
on_pbs 'grep -q intel_iommu=off /proc/cmdline && grep -q console=ttyS1,115200 /proc/cmdline' || bad "the installed system lost the kernel options"
on_pbs 'modinfo -n hpsa bnx2 && find /lib/firmware | grep -q bnx2/' || bad "no drivers or firmware for the RAID controller or network card"

step "setup, twice"
pbs setup
pbs setup
on_pbs 'chronyc -n sources; timedatectl | grep "Time zone"; apt-get update 2>&1 | tail -n 3; getent shadow root | cut -d: -f2' | tee "$W/out"
grep -qF "$(cat "$REBUILD_DIR/pbs.root.hash")" "$W/out" || bad "root's password"
if grep -qi 'enterprise' "$W/out"; then bad "the enterprise repository is still used"; fi
on_pbs 'grep -q 0.pool.ntp.org /etc/chrony/sources.d/homelab.sources' || bad "time servers"

step "datastore"
if pbs datastore; then bad "made a datastore without --yes"; fi
pbs --dry-run datastore
pbs datastore --yes
pbs datastore --yes
on_pbs 'proxmox-backup-manager datastore show backup; proxmox-backup-manager prune-job list; proxmox-backup-manager verify-job list; findmnt /mnt/datastore/backup'

# shellcheck disable=SC2029  # the list is ours
direct() { ssh -o BatchMode=yes pve-stub "bash -s -- $*" < proxmox/pbs/server.sh; } # for a second datastore, a ZFS mirror
direct datastore tank mirror --yes "$zfs"
on_pbs 'zpool status tank | grep -A3 mirror; echo kept > /mnt/datastore/tank/marker'

step "connect, with a stand-in for Proxmox VE that makes a real backup with the token"
ssh -o BatchMode=yes pve-stub 'cat > /usr/local/bin/pvesm; chmod +x /usr/local/bin/pvesm' <<'S'
#!/bin/bash
set -e
if [ "$1" = status ]; then [ -e /root/storage ] && echo "pbs pbs active"; exit; fi
echo "$*" > /root/storage-args
while [ $# -gt 0 ]; do case "$1" in --server) s=$2 ;; --datastore) d=$2 ;; --username) u=$2 ;; --fingerprint) f=$2 ;; --password) p=$2 ;; esac; shift; done
printf 'export PBS_REPOSITORY=%q PBS_PASSWORD=%q PBS_FINGERPRINT=%q\n' "$u@$s:$d" "$p" "$f" > /root/client.env
. /root/client.env
proxmox-backup-client backup etc.pxar:/etc --backup-id test
touch /root/storage
S
pbs connect | tee "$W/out"
pbs connect
# shellcheck disable=SC2016  # expanded there
on_pbs '. /root/client.env; set -e; s=$(proxmox-backup-client snapshot list --output-format json | jq -r ".[0] | \"host/test/\" + (.[\"backup-time\"] | todate)")
  rm -rf /root/r; proxmox-backup-client restore "$s" etc.pxar /root/r; cmp /etc/hostname /root/r/hostname; echo "restored $s"
  if proxmox-backup-client prune host/test --keep-last 1 2>&1; then echo "THE TOKEN CAN PRUNE"; fi' | tee "$W/out"
grep -q '^restored' "$W/out" || bad "no restore"
if grep -q 'CAN PRUNE' "$W/out"; then bad "the token can delete backups"; fi
sum=$(on_pbs 'cd /mnt/datastore/backup && find .chunks -type f | sort | xargs sha256sum | sha256sum'); echo "$sum"

step "a new installation leaves the datastore alone"
if pbs install --erase "$sys"; then bad "installed over a running machine"; fi
on_pbs 'systemd-run --on-active=2 systemctl poweroff' || true
for _ in $(seq 120); do kill -0 "$(cat "$W/pid")" 2>/dev/null || break; sleep 1; done
rm -f "$W/known_stub"
pbs install --erase "$sys"
if on_pbs 'test -e /root/storage'; then bad "the old system is still there"; fi
pbs setup
if pbs datastore --yes; then bad "formatted a disk that holds a datastore"; fi
pbs datastore --reuse
pbs datastore --reuse
if direct datastore tank mirror --yes "$zfs"; then bad "formatted disks that hold a pool"; fi
direct datastore tank mirror --reuse "$zfs"
[ "$sum" = "$(on_pbs 'cd /mnt/datastore/backup && find .chunks -type f | sort | xargs sha256sum | sha256sum')" ] || bad "the backups changed"
on_pbs 'systemctl reboot' || true
sleep 20; for _ in $(seq 60); do on_pbs true 2>/dev/null && break; sleep 5; done
on_pbs 'findmnt /mnt/datastore/backup && proxmox-backup-manager datastore list && ls /mnt/datastore/backup/host/test && cat /mnt/datastore/tank/marker' || bad "the datastore is not mounted after a restart"
step "Proxmox Backup Server works"
