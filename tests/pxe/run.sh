#!/bin/bash
# Boots virtual machines from the pxe role's configuration (ADR 0028), in network namespaces:
#   router: plain DHCP server, no boot information     srv: the role's dnsmasq, nginx, menu and firewall
# The server has a second card with the default route, which must not end up in the boot files.
# For BIOS and UEFI it checks that an untouched menu boots the machine's own disk (HL-011), that choosing Ubuntu loads the kernel and initrd and passes the ISO address, and that choosing Proxmox also puts
# the whole ISO at /proxmox.iso in the initrd and never starts the automated installer. Choosing TrueNAS must pass the
# address of its ISO and put the role's hook where the installer's initramfs runs it.
# An armed machine must start the unattended installer once, and boot its own disk the next time (ADR 0033).
# The ISOs are stand-ins holding a real kernel and a tiny initrd, not the installers.
# Needs root and: ansible-core dnsmasq-base ipxe nginx nftables 7zip zstd genisoimage busybox-static cpio
# qemu-system-x86 ovmf curl grub-common grub-pc-bin grub-efi-amd64-bin xorriso mtools.
#  An argument, bios or uefi, limits the run to that firmware.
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
# initrd/scripts: in every Debian initrd, and iPXE creates only the hook's own directory below it.
mkdir -p "$w"/{iso/casper,pve/boot,initrd/bin,initrd/scripts,tftp,http/auto,http/ubuntu,http/proxmox,http/pbs,tn,http/truenas}
cp "$kernel" "$w/iso/casper/vmlinuz"
cp "$(command -v busybox)" "$w/initrd/bin/busybox"
cat > "$w/initrd/init" <<'EOF'
#!/bin/busybox sh
/bin/busybox mkdir -p /proc /dev
/bin/busybox mount -t proc proc /proc
/bin/busybox mount -t devtmpfs dev /dev
echo "PXE-TEST-BOOTED iso=$(/bin/busybox md5sum /proxmox.iso 2>/dev/null) hook=$(/bin/busybox md5sum /scripts/live-bottom/ORDER 2>/dev/null) $(/bin/busybox cat /proc/cmdline)" > /dev/ttyS0
/bin/busybox poweroff -f
EOF
chmod +x "$w/initrd/init"
(cd "$w/initrd" && find . | cpio -o -H newc --quiet | gzip) > "$w/iso/casper/initrd"
genisoimage -quiet -R -J -o "$w/test.iso" "$w/iso"
cp "$kernel" "$w/pve/boot/linux26"
gzip -dc "$w/iso/casper/initrd" | zstd -q > "$w/pve/boot/initrd.img"
head -c 1000001 /dev/urandom > "$w/pve/filler"    # an odd size, as padding between the initrds matters
genisoimage -quiet -R -J -o "$w/http/proxmox/proxmox.iso" "$w/pve"
head -c 1100001 /dev/urandom > "$w/pve/filler"    # another ISO, to see that no product gets the other's
genisoimage -quiet -R -J -o "$w/http/pbs/proxmox.iso" "$w/pve"
cp "$kernel" "$w/tn/vmlinuz"
cp "$w/iso/casper/initrd" "$w/tn/initrd.img"
genisoimage -quiet -R -J -o "$w/http/truenas/truenas.iso" "$w/tn"
cp ansible/roles/pxe/files/truenas-live-bottom "$w/http/truenas/live-bottom"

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
if grep -v '^#' "$w/http/boot.ipxe" | grep -q auto-installer; then echo "the menu has an automated installer"; exit 1; fi
for p in proxmox:auto-installer-mode.toml pbs:auto-installer-mode-pbs.toml; do
  d="$w/http/${p%%:*}"
  zstd -dcq "$d/initrd.img" | gzip -1 > "$d/initrd.gz"
  cp "$d/proxmox.iso" "$d/proxmox-auto.iso"
  xorriso -boot_image any keep -dev "$d/proxmox-auto.iso" -map "$w/${p#*:}" /auto-installer-mode.toml > "$w/xorriso.log" 2>&1
done
grep -q '/auto/answer-pbs.toml"' "$w/auto-installer-mode-pbs.toml" || { echo "both products ask for the same answers"; exit 1; }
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

echo "== answers for the unattended installer"
answer_url=$(sed -n 's/^url = "\(.*\)"$/\1/p' "$w/auto-installer-mode.toml")
oneshot() { bash ansible/roles/pxe/files/homelab-pxe-oneshot "$w/http/auto" "$w/auto.log" "${1:-1800}"; }
[ "$(lan curl -s -o /dev/null -w '%{http_code}' -d '{}' "$answer_url")" = 404 ] || { echo "answers without arming"; exit 1; }
echo 'fqdn = "test"' > "$w/http/auto/answer.toml"
oneshot > "$w/oneshot.log" & watcher=$!
sleep 2; [ -e "$w/http/auto/answer.toml" ] || { echo "an old request disarmed"; exit 1; }
[ "$(lan curl -s -H 'Content-Type: application/json' -d '{}' "$answer_url")" = 'fqdn = "test"' ] || { echo "no answer to POST"; exit 1; }
wait "$watcher"; [ ! -e "$w/http/auto/answer.toml" ] || { echo "the answer can be fetched twice"; exit 1; }
touch -d '1 hour ago' "$w/http/auto/old.ipxe"; oneshot 60 > "$w/oneshot.log"
[ ! -e "$w/http/auto/old.ipxe" ] || { echo "an old offer stays"; exit 1; }

# QEMU's BIOS network card already contains iPXE, so check the BIOS loader download by itself.
lan curl -s -m 20 -o "$w/loader" tftp://192.0.2.10/undionly.kpxe
cmp "$w/loader" /usr/lib/ipxe/undionly.kpxe

waitfor() { # file, pattern, seconds
  for _ in $(seq "$3"); do grep -q "$2" "$1" 2>/dev/null && return 0; sleep 1; done
  echo "timed out waiting for '$2' in ${1##*/}"; return 1
}

boot() { # firmware, choice (local|ubuntu|proxmox|pveserial|truenas|tnserial|pbs|pbserial|autopve|autopbs|autotn|autoubuntu)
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
  elif [ "$2" = autopve ]; then # nobody presses a key
    waitfor "$w/serial.log" PXE-TEST-BOOTED 240
    grep -q "iso=$(md5sum < "$w/http/proxmox/proxmox-auto.iso" | cut -c1-32) .*proxmox-start-auto-installer" "$w/serial.log" \
      || { echo "the unattended installer did not start with its ISO"; cat "$w/serial.log"; return 1; }
  elif [ "$2" = autopbs ]; then # with the console and options of this one machine
    waitfor "$w/serial.log" PXE-TEST-BOOTED 240
    grep -q "iso=$(md5sum < "$w/http/pbs/proxmox-auto.iso" | cut -c1-32) .*proxmox-start-auto-installer .*console=ttyS1,57600 intel_iommu=off" "$w/serial.log" \
      || { echo "the unattended Backup Server installer did not start with its ISO and options"; cat "$w/serial.log"; return 1; }
  elif [ "$2" = autoubuntu ]; then
    waitfor "$w/serial.log" PXE-TEST-BOOTED 240
    # In front of ---, or the installed system would start with these options too.
    grep -q "PXE-TEST-BOOTED .*iso-url=$iso_url autoinstall ds=nocloud;s=http://192.0.2.10:8069/auto/ .*---" "$w/serial.log" \
      || { echo "the unattended installer does not know its answers"; cat "$w/serial.log"; return 1; }
  elif [ "$2" = autotn ]; then
    waitfor "$w/serial.log" PXE-TEST-BOOTED 240
    grep -q "hook=$(md5sum < ansible/roles/pxe/files/truenas-live-bottom | cut -c1-32) .*fetch=" "$w/serial.log" || { cat "$w/serial.log"; return 1; }
  elif [ "$2" = truenas ] || [ "$2" = tnserial ]; then
    local key=t; [ "$2" = tnserial ] && key=r
    sleep 3; echo "sendkey $key" >&9
    waitfor "$w/access.log" 'GET /truenas/live-bottom' 60
    # On the screen entry the kernel does not log to the serial port, but the test's init writes there itself.
    waitfor "$w/serial.log" PXE-TEST-BOOTED 240
    grep -q "hook=$(md5sum < ansible/roles/pxe/files/truenas-live-bottom | cut -c1-32) " "$w/serial.log" \
      || { echo "the installer did not get the hook"; cat "$w/serial.log"; return 1; }
    local url; url=$(grep -o 'fetch=[^ ]*' "$w/serial.log" | tail -1 | cut -d= -f2)
    [ "$(lan curl -s "$url" | md5sum)" = "$(md5sum < "$w/http/truenas/truenas.iso")" ] || { echo "ISO address does not work: $url"; return 1; }
    grep -q 'BOOTIF=01-52-54-00-12-34-56' "$w/serial.log" || { echo "the installer does not know its network card"; return 1; }
    if [ "$2" = tnserial ]; then grep -q 'console=ttyS0,115200' "$w/serial.log"; fi
  elif [ "$2" != local ]; then
    local key=p product=proxmox
    case "$2" in pveserial) key=c ;; pbs) key=b product=pbs ;; pbserial) key=n product=pbs ;; esac
    sleep 3; echo "sendkey $key" >&9
    waitfor "$w/access.log" "GET /$product/proxmox.iso" 60
    waitfor "$w/serial.log" PXE-TEST-BOOTED 240
    grep -q "iso=$(md5sum < "$w/http/$product/proxmox.iso" | cut -c1-32) .*proxmox-tui-mode" "$w/serial.log" \
      || { echo "the installer did not get an intact ISO"; cat "$w/serial.log"; return 1; }
    if [ "$2" = pveserial ] || [ "$2" = pbserial ]; then grep -q 'console=ttyS0,115200' "$w/serial.log"; fi
  else
    # UEFI firmware may try its other network entries (IPv6, HTTP) before the disk, which takes minutes.
    waitfor "$w/serial.log" LOCAL-DISK-BOOTED 420
    if grep -qE 'vmlinuz|linux26' "$w/access.log"; then echo "the default entry started an installer"; return 1; fi
  fi
  kill "$vm" 2>/dev/null || true
  wait "$vm" 2>/dev/null || true
  exec 9>&-
  echo "   ok"
}

armed() { # firmware, kind: arm the test machine, boot it, and see that the offer is gone
  { echo '#!ipxe'
    [ "$2" != auto-pbs ] || printf 'set hlconsole ttyS1,57600\nset hloptions intel_iommu=off\n'
    echo "chain http://192.0.2.10:8069/$2.ipxe"; } > "$w/http/auto/52-54-00-12-34-56.ipxe"
  oneshot > "$w/oneshot.log" & local watcher=$!; pids+=("$watcher")
  boot "$1" "$(case "$2" in auto-proxmox) echo autopve ;; auto-pbs) echo autopbs ;; auto-truenas) echo autotn ;; *) echo autoubuntu ;; esac)"
  wait "$watcher"
  [ -z "$(ls "$w/http/auto")" ] || { echo "still armed after one boot"; return 1; }
}

for fw in ${1:-bios uefi}; do
  armed "$fw" auto-proxmox
  armed "$fw" auto-pbs
  armed "$fw" auto-truenas
  armed "$fw" auto-ubuntu
  boot "$fw" local
  boot "$fw" ubuntu
  boot "$fw" proxmox
  boot "$fw" pveserial
  boot "$fw" pbs
  boot "$fw" pbserial
  boot "$fw" truenas
  boot "$fw" tnserial
done
[ "${1:-uefi}" = bios ] || grep -q 'sent .*ipxe.efi' "$w/pxe.log" || { echo "UEFI firmware did not load iPXE from TFTP"; exit 1; }
echo "PXE boots work on BIOS and UEFI"
