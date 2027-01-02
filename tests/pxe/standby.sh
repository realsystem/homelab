#!/bin/bash
# The role pxe_standby (ADR 0041) on real systems with systemd: a main boot server made from the pxe role's templates, a standby server set
# up by the role over SSH, and a machine (QEMU) that boots from the network. Needs Docker. KEEP=1 leaves the containers.
set -euo pipefail
cd "$(dirname "$0")/../.."
n="pxe-standby-$$"
trap '[ -n "${KEEP:-}" ] || { docker rm -f "$n"-{main,standby,client} >/dev/null 2>&1 || true; docker network rm "$n" >/dev/null 2>&1 || true; }' EXIT
docker build -q -t homelab-pxe-standby-test tests/pxe/standby >/dev/null
docker run --rm -v "$PWD:/src:ro" homelab-pxe-standby-test python3 -m pytest -q -p no:cacheprovider /src/tests/pxe/standby

docker network create "$n" >/dev/null
for c in main standby client; do
  docker run -d --name "$n-$c" --hostname "$c" --network "$n" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp \
    -v "$PWD:/src:ro" homelab-pxe-standby-test >/dev/null
done
on() { docker exec -i "$n-$1" bash -euc "$2"; }
fail() { echo "FAIL $1"; echo "${out:-}" | tail -n 30; on standby 'journalctl -n 30 --no-pager' || true; exit 1; }
wait_for() { # SECONDS TEXT MACHINE COMMAND
  for _ in $(seq "$1"); do if on "$3" "$4" >/dev/null 2>&1; then echo "ok   $2"; return; fi; sleep 1; done; fail "$2"
}
for c in main standby client; do wait_for 30 "$c is up" "$c" 'systemctl is-system-running 2>/dev/null | grep -qE "running|degraded"'; done
ip() { docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "$n-$1"; }
main="$(ip main)"; standby="$(ip standby)"; client="$(ip client)"

on main 'ansible-playbook -i localhost, -c local /src/tests/pxe/standby/main.yml >/tmp/log 2>&1 || { cat /tmp/log; exit 1; }'
on standby 'ssh-keygen -q -t ed25519 -N "" -f /root/.ssh/id_ed25519 <<<y >/dev/null; cat /root/.ssh/id_ed25519.pub' \
  | on main 'install -d -o reader /home/reader/.ssh; cat > /home/reader/.ssh/authorized_keys; rm -f /run/nologin'
# shellcheck disable=SC2016
on standby 'mkdir -p /root/c/ansible_collections/realsystem; ln -s /src/ansible/collection /root/c/ansible_collections/realsystem/homelab
  systemctl unmask nginx 2>/dev/null
  printf "main ansible_host=%s ansible_user=reader ansible_ssh_common_args=\"-o StrictHostKeyChecking=accept-new -o ConnectTimeout=3\"\nstandby ansible_host=%s ansible_connection=local\n" '"$main $standby"' > /root/hosts'
play() { # [ansible-playbook options]: output in $out, result in $rc
  rc=0
  out="$(on standby "cd /root; ANSIBLE_COLLECTIONS_PATH=/root/c ansible-playbook -i hosts -l standby /src/tests/collection/play.yml -e role=pxe_standby \
    -e homelab_pxe_standby_primary=main -e homelab_pxe_standby_interval=1 -e homelab_pxe_standby_misses=4 -e homelab_pxe_standby_verify_client=main $*" 2>&1)" || rc=$?
}
good() { [ "$rc" = 0 ] || fail "$1: the play failed"; echo "ok   $1"; }
refused() {
  if [ "$rc" = 0 ] || ! tr -s ' \n' ' ' <<<"$out" | grep -qF -- "$2"; then fail "$1"; fi
  echo "ok   $1"
}
same() { grep -qE 'changed=0 .*failed=0' <<<"$out" || fail "$1: something changed"; }
answering='systemctl is-active homelab-pxe-standby-answer'

play --check;             good "check mode on an empty machine"
on standby 'test ! -e /srv/homelab-pxe-standby && test ! -e /usr/local/sbin/homelab-pxe-standby' || fail "check mode changed something"
play;                     good "installed"
on standby 'homelab-pxe-standby check' || fail "the copy is complete"
play;                     good "second run"; same "second run"
play --check;             good "check mode, installed"; same "check mode, installed"
on standby 'cd /srv/homelab-pxe-standby; ! find . | grep -iE "auto|answer.toml"; ! grep -q "/auto/" http/boot.ipxe; grep -q "set base http://'"$standby"':8069" http/boot.ipxe
  ! grep -rq "'"$main"'" http/boot.ipxe /etc/homelab-pxe-standby/dnsmasq.conf' || fail "nothing unattended, no address of the main server"
# The two templates must not drift apart
diff <(on main 'grep -v "^#" /etc/homelab-pxe/dnsmasq.conf' | sed "s/$main/ADDRESS/g; s/homelab-pxe/ROOT/") \
     <(on standby 'grep -v "^#" /etc/homelab-pxe-standby/dnsmasq.conf' | sed "s/$standby/ADDRESS/g; s/homelab-pxe-standby/ROOT/") || fail "same boot answers as the main server"
echo "ok   copied what belongs here, and the same boot answers"

# A machine on the network, with a router that only hands out addresses.
net="$(docker network inspect -f '{{(index .IPAM.Config 0).Subnet}}' "$n")"; net="${net%.*}"
on client "gw=\$(ip route | awk '/default/{print \$3}'); ip link add br0 type bridge; ip link set eth0 master br0; ip addr flush dev eth0; ip addr add $client/16 dev br0
  ip link set br0 up; ip tuntap add tap0 mode tap; ip link set tap0 master br0 up
  systemd-run -q --unit router dnsmasq -k --port=0 --conf-file=/dev/null --interface=br0 --bind-interfaces --pid-file= --dhcp-range=$net.100,$net.120,1h --dhcp-leasefile=/tmp/leases"
boots_from() { # MACHINE LOG TEXT: switch the machine on, choose Ubuntu, and see whose kernel it takes (a stand-in, so it ends there)
  on "$1" ": > $2"
  # shellcheck disable=SC2016
  on client 'systemctl stop vm 2>/dev/null || true; systemctl reset-failed vm 2>/dev/null || true; rm -f /tmp/mon; mkfifo /tmp/mon
    systemd-run -q --unit vm sh -c "exec 9<>/tmp/mon; exec qemu-system-x86_64 -accel kvm -accel tcg -m 512 -display none -netdev tap,id=n,ifname=tap0,script=no,downscript=no -device virtio-net-pci,netdev=n,mac=52:54:00:12:34:56,bootindex=1 -monitor stdio <&9 >/tmp/qemu.log 2>&1"'
  wait_for 90 "$3: menu" "$1" "grep -q 'GET /boot.ipxe.*iPXE' $2"
  sleep 3; on client 'systemctl is-active -q vm; echo "sendkey u" > /tmp/mon'
  wait_for 60 "$3: installer" "$1" "grep -q 'GET /ubuntu/vmlinuz.*iPXE' $2"
  on client 'systemctl stop vm'
}
mlog=/var/log/nginx/homelab-pxe.log; slog=/var/log/nginx/homelab-pxe-standby.log

boots_from main "$mlog" "a machine boots from the main server"
on standby "! $answering" >/dev/null || fail "stands by while the main server works"
on standby "journalctl -u homelab-pxe-standby | grep -q 'the main server answers'" || fail "the watcher sees the main server"
on standby '! journalctl -u homelab-pxe-standby | grep -q "TAKING OVER"' || fail "never took over without a reason"
on main 'systemctl stop homelab-pxe'
wait_for 20 "takes over when only the boot answers are gone" standby "$answering"
on main 'systemctl start homelab-pxe'
wait_for 10 "steps back" standby "! $answering"
on main 'systemctl stop nginx'
wait_for 20 "takes over when only the menu is gone" standby "$answering"
on main 'systemctl start nginx'
wait_for 10 "steps back again" standby "! $answering"

docker stop -t 1 "$n-main" >/dev/null
wait_for 40 "takes over when the main server is off" standby "$answering"
boots_from standby "$slog" "a machine boots from the standby server"
play -e homelab_pxe_standby_verify_client=standby; good "the role keeps its copy while the main server is off"; same "main server off"
on standby 'systemctl restart homelab-pxe-standby'
wait_for 20 "still answers after the watcher was restarted" standby "$answering"

docker start "$n-main" >/dev/null
wait_for 30 "the main server is up again" main 'systemctl is-system-running 2>/dev/null | grep -qE "running|degraded"'
[ "$(ip main)" = "$main" ] || fail "the main server came back with another address"
on main 'rm -f /run/nologin; systemctl start homelab-pxe nginx ssh; cd /srv/homelab-pxe/http; head -c 3000001 /dev/urandom > ubuntu/ubuntu.iso; rm proxmox/linux26'
wait_for 20 "steps back when the main server is back" standby "! $answering"
play; good "the main server's changes are taken over"
grep -q '1 files, 3 MB: ubuntu/ubuntu.iso. To remove: proxmox/linux26' <<<"$out" || fail "copies only what changed"
cmp <(on main 'sha256sum < /srv/homelab-pxe/http/ubuntu/ubuntu.iso') <(on standby 'sha256sum < /srv/homelab-pxe-standby/http/ubuntu/ubuntu.iso') || fail "same file"
on standby 'truncate -s 5 /srv/homelab-pxe-standby/http/ubuntu/initrd'
play -e entry=verify; refused "verify sees a file that is cut short" 'ubuntu/initrd: missing or cut short'
play; good "the next run repairs it"
on standby 'touch /etc/systemd/system/homelab-pxe.service'
play; refused "refuses a main boot server" 'may be neither a main boot server'
echo "all good"
