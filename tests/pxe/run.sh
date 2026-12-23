#!/bin/bash
# Boots virtual machines from the pxe role's configuration (ADR 0028), in network namespaces:
#   router: plain DHCP server, no boot information     srv: the role's dnsmasq, nginx, menu and firewall
# The server has a second card with the default route, which must not end up in the boot files.
# For BIOS and UEFI it checks that an untouched menu boots the machine's own disk (HL-011), and that choosing Ubuntu loads the kernel and initrd and passes the ISO address.
# The ISO is a stand-in holding a real kernel and a tiny initrd, not the Ubuntu installer.
# Needs root and: ansible-core dnsmasq-base ipxe nginx nftables 7zip genisoimage busybox-static cpio
# qemu-system-x86 ovmf curl grub-common grub-pc-bin grub-efi-amd64-bin xorriso mtools.
#  KERNEL=/path/to/vmlinuz overrides the running kernel's image.
set -euo pipefail
cd "$(dirname "$0")/../.."

accel=tcg; [ -w /dev/kvm ] && accel=kvm
kernel="${KERNEL:-/boot/vmlinuz-$(uname -r)}"
w=$(mktemp -d); chmod 755 "$w"
pids=()
cleanup() {
  rc=$?
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null || true; done
  ip netns del pxe-srv 2>/dev/null || true
  ip netns del pxe-lan 2>/dev/null || true
  if [ "$rc" -ne 0 ]; then tail -n 25 "$w"/*.log 2>/dev/null || true; fi
  rm -rf "$w"
}
trap cleanup EXIT

echo "== stand-in ISO"
mkdir -p "$w"/{iso/casper,initrd/bin,tftp,http/ubuntu}
cp "$kernel" "$w/iso/casper/vmlinuz"
cp "$(command -v busybox)" "$w/initrd/bin/busybox"
cat > "$w/initrd/init" <<'EOF'
#!/bin/busybox sh
/bin/busybox mkdir -p /proc /dev
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t devtmpfs dev /dev
echo "PXE-TEST-BOOTED $(/bin/busybox cat /proc/cmdline)" > /dev/ttyS0
/bin/busybox poweroff -f
EOF
chmod +x "$w/initrd/init"
(cd "$w/initrd" && find . | cpio -o -H newc --quiet | gzip) > "$w/iso/casper/initrd"
genisoimage -quiet -R -J -o "$w/test.iso" "$w/iso"

echo "== local disk (BIOS and UEFI bootable)"
mkdir -p "$w/disk/boot/grub"
cat > "$w/disk/boot/grub/grub.cfg" <<'EOF'
serial --unit=0 --speed=115200
terminal_output serial
echo LOCAL-DISK-BOOTED
sleep 600
EOF
grub-mkrescue -o "$w/disk.img" "$w/disk" > "$w/grub.log" 2>&1

echo "== render the role"
ANSIBLE_CONFIG=ansible.cfg ansible-playbook tests/pxe/render.yml -e "out=$w" > "$w/render.log"
sed -i 's/ ---/ console=ttyS0 ---/' "$w/http/boot.ipxe"   # test only: kernel messages in serial.log
cp /usr/lib/ipxe/undionly.kpxe /usr/lib/ipxe/ipxe.efi "$w/tftp/"
# shellcheck disable=SC2016
iso_url=$(grep -o '\${base}/ubuntu/[^ ]*\.iso' "$w/http/boot.ipxe" | sed 's|${base}|http://192.0.2.10:8069|')
cp "$w/test.iso" "$w/http/ubuntu/${iso_url##*/}"
chmod -R a+rX "$w"

echo "== network"
ip netns add pxe-lan
ip netns add pxe-srv
lan() { ip netns exec pxe-lan "$@"; }
srv() { ip netns exec pxe-srv "$@"; }
lan ip link add br0 type bridge
lan ip addr add 192.0.2.1/24 dev br0
lan ip link set br0 up
lan ip link set lo up
lan ip link add srv1 type veth peer name srv0
lan ip link set srv0 netns pxe-srv
lan ip link set srv1 master br0 up
srv ip addr add 192.0.2.10/24 dev srv0
srv ip link set srv0 up
srv ip link set lo up
srv ip link add wan0 type veth peer name wan1
srv ip addr add 198.51.100.10/24 dev wan0
srv ip link set wan0 up
lan ip tuntap add tap0 mode tap
lan ip link set tap0 master br0 up

srv nft -f "$w/nftables.conf"
srv dnsmasq --test --conf-file="$w/dnsmasq.conf"
# Started without the helper functions, so that $! is the program and not a subshell.
ip netns exec pxe-lan dnsmasq -k --port=0 --conf-file=/dev/null --interface=br0 --bind-interfaces --log-dhcp --pid-file= \
  --dhcp-range=192.0.2.100,192.0.2.150,1h --dhcp-leasefile="$w/leases" --log-facility="$w/router.log" & pids+=($!)
ip netns exec pxe-srv dnsmasq -k --conf-file="$w/dnsmasq.conf" --pid-file= --log-facility="$w/pxe.log" & pids+=($!)
cat > "$w/nginx.conf" <<EOF
pid $w/nginx.pid;
error_log $w/nginx-error.log;
events {}
http { include $w/site.conf; }
EOF
sed -i "s|/var/log/nginx/homelab-pxe.log|$w/access.log|" "$w/site.conf"
ip netns exec pxe-srv nginx -c "$w/nginx.conf" -g 'daemon off;' & pids+=($!)
sleep 2
[ "$(lan curl -s -o /dev/null -w '%{http_code}' "$iso_url")" = 200 ] || { echo "ISO address in the menu does not work: $iso_url"; exit 1; }

# QEMU's BIOS network card already contains iPXE, so check the BIOS loader download by itself.
lan curl -s -m 20 -o "$w/loader" tftp://192.0.2.10/undionly.kpxe
cmp "$w/loader" /usr/lib/ipxe/undionly.kpxe

waitfor() { # file, pattern, seconds
  for _ in $(seq "$3"); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 1; done
  echo "timed out waiting for '$2' in ${1##*/}"; return 1
}

boot() { # firmware, choice (local|ubuntu)
  echo "== $1, $2 ($accel)"
  local fw=() rom="" mon="$w/mon"
  if [ "$1" = uefi ]; then
    rom=",romfile="   # no iPXE in the card, so the firmware's own PXE client does stage 1
    cp /usr/share/OVMF/OVMF_VARS_4M.fd "$w/vars.fd"
    # shellcheck disable=SC2054
    fw=(-drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd
        -drive "if=pflash,format=raw,file=$w/vars.fd")
  fi
  : > "$w/access.log"; rm -f "$w/serial.log" "$mon"; mkfifo "$mon"
  exec 9<> "$mon"
  # -cpu max: the busybox of an x86-64-v3 Ubuntu needs AVX, which the default model lacks.
  ip netns exec pxe-lan qemu-system-x86_64 -accel "$accel" -cpu max -m 1024 -display none -no-reboot "${fw[@]}" \
    -netdev tap,id=n,ifname=tap0,script=no,downscript=no -device "virtio-net-pci,netdev=n,mac=52:54:00:12:34:56,bootindex=1$rom" \
    -drive "if=none,id=d,format=raw,snapshot=on,file=$w/disk.img" -device virtio-blk-pci,drive=d,bootindex=2 \
    -device virtio-rng-pci \
    -serial "file:$w/serial.log" -monitor stdio <&9 > "$w/qemu.log" 2>&1 &
  local vm=$!; pids+=("$vm")
  waitfor "$w/access.log" 'GET /boot.ipxe' 180
  if [ "$2" = ubuntu ]; then
    sleep 3; echo 'sendkey u' >&9
    waitfor "$w/access.log" 'GET /ubuntu/initrd' 60
    waitfor "$w/serial.log" PXE-TEST-BOOTED 240
    grep -q "iso-url=$iso_url" "$w/serial.log" || { echo "kernel did not get the ISO address"; return 1; }
  else
    # UEFI firmware may try its other network entries (IPv6, HTTP) before the disk, which takes minutes.
    waitfor "$w/serial.log" LOCAL-DISK-BOOTED 420
    if grep -q vmlinuz "$w/access.log"; then echo "the default entry started an installer"; return 1; fi
  fi
  kill "$vm" 2>/dev/null || true
  wait "$vm" 2>/dev/null || true
  exec 9>&-
  echo "   ok"
}

for fw in bios uefi; do
  boot "$fw" local
  boot "$fw" ubuntu
done
grep -q 'sent .*ipxe.efi' "$w/pxe.log" || { echo "UEFI firmware did not load iPXE from TFTP"; exit 1; }
echo "PXE boots work on BIOS and UEFI"
