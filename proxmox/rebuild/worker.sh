#!/usr/bin/env bash
# A physical machine as k3s worker: installs Ubuntu on it over the network without questions, joins it to the
# cluster, and switches it on and off (ADR 0035). Runs on YOUR computer, like rebuild.sh, with the same settings
# directory $REBUILD_DIR. Guide: docs/proxmox/WORKER.md.
#
# Usage: worker.sh [--dry-run] COMMAND NAME [--erase SERIAL]     NAME: a host under "machines" in inventory.yml
#   check    settings, SSH key, boot server, BMC, k3s server; changes nothing
#   install  ERASES the disk SERIAL and installs Ubuntu on it. The machine must be off
#   join     open the server's firewall for it if needed, prepare it, join it (or upgrade its k3s), test it
#   all      install and join
#   off      move its pods away, remove it from the cluster, shut it down
#   on       switch it on and wait until it is back in the cluster
#   disarm   withdraw an install offer that was not used
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DRY_RUN=0
if [ "${1:-}" = --dry-run ]; then DRY_RUN=1; shift; fi
usage="usage: $0 [--dry-run] check | install | join | all | off | on | disarm NAME [--erase SERIAL]"
command="${1:-}" name="${2:-}"
if [ -z "$name" ]; then echo "$usage" >&2; exit 1; fi
shift 2

dir="${REBUILD_DIR:-$HOME/.homelab/rebuild}"
export INVENTORY="$dir/inventory.yml" PVE_ENV_FILE=/dev/null HOMELAB_GUEST_KNOWN_HOSTS="$dir/known_hosts.guests"
export HOMELAB_INSTANCE_FILE="$dir/instance.yml" HOMELAB_AGE_KEY_FILE="$dir/age.key" HOMELAB_MACHINES="$name"
for f in rebuild.env inventory.yml; do [ -f "$dir/$f" ] || { echo "ERROR: no $dir/$f" >&2; exit 1; }; done
boot() { ssh -o BatchMode=yes -o ConnectTimeout=10 "$BOOT_SSH" "$1"; } # runs a command on the boot server; passes stdin
# shellcheck source=/dev/null
. "$dir/rebuild.env"
: "${HOST_KEY:?}" "${HOST_GATEWAY:?}" "${HOST_DNS:?}" "${PXE_URL:?}"
export HOMELAB_SSH_KEY="$HOST_KEY" HOMELAB_KNOWN_HOSTS="$dir/known_hosts"
# shellcheck source-path=SCRIPTDIR source=../lib/common.sh
. "$here/../lib/common.sh"
log() { printf '%s [worker] %s\n' "$(date +%T)" "$*" >&2; }

out="$(inv machine "$name")" || exit 1
eval "$out" # M_IP M_BOOT_MAC M_DISK_SERIAL M_FIRMWARE C_ADMIN_USER C_SEARCHDOMAIN SERVER_IP
ip="${M_IP%/*}"
machine_bmc() { # pxe | on | off | status
  local a
  case "$1" in
    pxe) a="chassis bootdev pxe"; [ "$M_FIRMWARE" = bios ] || a="$a options=efiboot" ;;
    on | off | status) a="chassis power $1" ;;
  esac
  # shellcheck disable=SC2086
  IPMI_PASSWORD="$MACHINE_BMC_PASSWORD" ipmitool -I lanplus -H "$MACHINE_BMC_HOST" -L "${MACHINE_BMC_LEVEL:-OPERATOR}" -U "$MACHINE_BMC_USER" -E $a
}
# MACHINE_BMC_*, or its own function machine_bmc.
if [ -f "$dir/machines/$name.env" ]; then
  # shellcheck source=/dev/null
  . "$dir/machines/$name.env"
fi

auto_dir="${PXE_AUTO_DIR:-/srv/homelab-pxe/http/auto}"
offer="$(tr 'A-F:' 'a-f-' <<<"$M_BOOT_MAC").ipxe"
server() { guest_ssh "$C_ADMIN_USER@$SERVER_IP" "$1" </dev/null; }
worker() { guest_ssh "$C_ADMIN_USER@$ip" "$1" </dev/null; }
kubectl() { server "sudo k3s kubectl $1"; }
power() { # on | off, or an error
  local said
  said="$(machine_bmc status </dev/null)" || die "the BMC of $name does not answer ($dir/machines/$name.env)"
  case "$said" in *on) echo on ;; *off) echo off ;; *) die "the BMC does not say whether $name is on: '$said'" ;; esac
}
wait_for() { # SECONDS COMMAND...
  local end=$((SECONDS + $1)); shift
  until "$@" >/dev/null 2>&1; do [ "$SECONDS" -lt "$end" ] || return 1; sleep 5; done
}
disarm() { boot "rm -f -- '$auto_dir/user-data' '$auto_dir/meta-data' '$auto_dir/$offer'" </dev/null; }

user_data() { # the installer's answers. The password is random and nobody knows it: the way in is the SSH key.
  local hash
  hash="$(openssl passwd -6 "$(openssl rand -hex 24)")"
  cat <<T
#cloud-config
autoinstall:
  version: 1
  # The installer picks the disk with a pattern, so first make sure that exactly one disk has this serial
  # number and exactly one fits the pattern. A failure here stops the installer before it writes anything.
  early-commands:
    - |
      exact=0; like=0
      for d in /sys/block/*; do
        p="\$(udevadm info -q property -n "/dev/\${d##*/}" 2>/dev/null)" || continue
        [ "\$(echo "\$p" | sed -n 's/^ID_SERIAL_SHORT=//p')" != "$M_DISK_SERIAL" ] || exact=\$((exact + 1))
        case "\$(echo "\$p" | sed -n 's/^ID_SERIAL=//p')" in *"$M_DISK_SERIAL") like=\$((like + 1)) ;; esac
      done
      echo "disks with serial number $M_DISK_SERIAL: \$exact"
      [ "\$exact" = 1 ] && [ "\$like" = 1 ]
  locale: en_US.UTF-8
  keyboard: {layout: us}
  network:
    version: 2
    ethernets:
      lan:
        match: {macaddress: "${M_BOOT_MAC,,}"}
        dhcp4: false
        addresses: ["$M_IP"]
        routes: [{to: default, via: "$HOST_GATEWAY"}]
        nameservers: {addresses: ["$HOST_DNS"], search: ["$C_SEARCHDOMAIN"]}
  storage:
    layout: {name: direct, match: {serial: "*$M_DISK_SERIAL"}}
  identity: {hostname: "$name", username: "$C_ADMIN_USER", password: "$hash"}
  ssh:
    install-server: true
    allow-pw: false
    authorized-keys: ["$(cat "$HOST_KEY.pub")"]
  updates: security
  late-commands:
    - echo '$C_ADMIN_USER ALL=(ALL) NOPASSWD:ALL' > /target/etc/sudoers.d/90-$C_ADMIN_USER
    - chmod 0440 /target/etc/sudoers.d/90-$C_ADMIN_USER
  shutdown: reboot
T
}

check() {
  local a b rest
  # The key is the only way into the new system: find out before the disk is erased that it can be used.
  read -r a b rest < "$HOST_KEY.pub" || die "no public key at $HOST_KEY.pub (HOST_KEY)"
  if ! grep -qF -- "$a $b" <<<"$(ssh-add -L 2>/dev/null)"; then
    rest="$(ssh-keygen -y -P '' -f "$HOST_KEY" 2>/dev/null </dev/null)" || die "cannot use $HOST_KEY without a question"
    [[ "$rest " == "$a $b "* ]] || die "$HOST_KEY and $HOST_KEY.pub are not a pair"
  fi
  boot "test -w '$auto_dir' && test -f '$auto_dir/../auto-ubuntu.ipxe'" </dev/null \
    || die "the boot server is not ready for unattended Ubuntu installs (homelab_pxe_auto_operator, homelab_pxe_ubuntu_enabled)"
  server true || die "no answer from the k3s server at $SERVER_IP"
  log "SSH key, boot server and k3s server ready; BMC says: $(power)"
}

installed() { # logs in with a key file of its own: the installer answers at the same address with another host key
  rm -f "$dir/.first-contact"
  ssh -i "$HOST_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new \
    -o HashKnownHosts=no -o "UserKnownHostsFile=\"$dir/.first-contact\"" "$C_ADMIN_USER@$ip" \
    'test "$(cat /etc/hostname)" = '"'$name'" </dev/null
}

install() { # --erase SERIAL
  [ "${1:-} ${2:-}" = "--erase $M_DISK_SERIAL" ] \
    || die "install ERASES a disk of $name: repeat its serial number with --erase, as in disk_serial"
  check
  [ "$(power)" = off ] || die "$name is on: shut it down first, so that nothing is cut off"
  if [ "$DRY_RUN" = 1 ]; then log "would arm $M_BOOT_MAC and install with:"; user_data | sed 's/password: "[^"]*"/password: "..."/'; return; fi
  # One set of answers at a time: another machine could take these, and with them erase nothing but wait forever.
  [ -z "$(boot "ls -A '$auto_dir'" </dev/null)" ] || die "another install offer is waiting on the boot server: see $auto_dir there"
  user_data | boot "cat > '$auto_dir/user-data'"
  printf 'instance-id: %s-%s\n' "$name" "$(date +%s)" | boot "cat > '$auto_dir/meta-data'"
  printf '#!ipxe\nchain %s/auto-ubuntu.ipxe\n' "$PXE_URL" | boot "cat > '$auto_dir/$offer'"
  machine_bmc pxe </dev/null; machine_bmc on </dev/null
  log "installing Ubuntu on $M_DISK_SERIAL; about 10 to 25 minutes"
  if ! wait_for "${MACHINE_INSTALL_TIMEOUT:-2700}" installed; then disarm; die "no Ubuntu at $ip; look at the machine's console"; fi
  # The first contact is trusted; the key is pinned from then on.
  ssh-keygen -R "$ip" -f "$HOMELAB_GUEST_KNOWN_HOSTS" >/dev/null 2>&1 || true
  cat "$dir/.first-contact" >> "$HOMELAB_GUEST_KNOWN_HOSTS"; rm -f "$dir/.first-contact"
  disarm
  log "Ubuntu is installed on $name"
}

play() { # PLAYBOOK HOSTS
  ANSIBLE_SSH_COMMON_ARGS="$(printf '%q ' "${guest_opts[@]}")" ANSIBLE_HOST_KEY_CHECKING=True ANSIBLE_CONFIG="$REPO_DIR/ansible.cfg" \
    ansible-playbook -i "$PVE_DIR/lib/inventory.py" "$PVE_DIR/ansible/$1" --limit "$2" </dev/null
}
allowed() { server "sudo nft list set inet homelab cluster_v4 2>/dev/null" | grep -qE "[ {]${ip//./\\.}[ ,}]"; }
ready() { kubectl "wait node/$name --for=condition=Ready --timeout=5s"; }

need_ansible() { # the join role needs a Python library that ansible-core does not bring
  need ansible ansible-playbook
  ANSIBLE_CONFIG="$REPO_DIR/ansible.cfg" ansible localhost -m debug -a 'msg={{ "192.0.2.1" | ansible.utils.ipwrap }}' >/dev/null 2>&1 </dev/null \
    || die "Ansible on this computer lacks the Python library netaddr (apt install python3-netaddr, or pip install netaddr next to Ansible)"
}

join() {
  need_ansible
  if [ "$DRY_RUN" = 1 ]; then
    allowed || log "would run the deploy on the k3s server, to open its firewall for $ip"
    log "would prepare $name and join it to $SERVER_IP"; return
  fi
  worker true || die "no answer from $name at $ip: install it first, or switch it on"
  if ! allowed; then
    log "opening the k3s server's firewall for $ip: running its deploy"
    "$PVE_DIR/orchestrate.sh" deploy
    allowed || die "the server's firewall still does not admit $ip: homelab_cluster_allow_v4 in $dir/instance.yml overrides the inventory"
  fi
  play guest-prep.yml "$name"
  play join-agents.yml "server:$name"
  probe
  log "$name is a worker of $SERVER_IP"
}

probe() { # a pod on this node must reach the cluster's DNS and API, and the API must reach the pod's log
  local pod="probe-$name" spec
  spec="{\"spec\":{\"nodeName\":\"$name\",\"tolerations\":[{\"operator\":\"Exists\"}]}}"
  kubectl "delete pod $pod --ignore-not-found" >/dev/null
  kubectl "run $pod --restart=Never --image=busybox:1.37.0 --overrides='$spec' -- sh -c 'nslookup kubernetes.default.svc.cluster.local && nc -z -w 5 kubernetes.default.svc.cluster.local 443 && echo reached'" >/dev/null
  if ! kubectl "wait pod/$pod --for=jsonpath='{.status.phase}'=Succeeded --timeout=120s" >/dev/null || ! kubectl "logs $pod" | grep -q '^reached'; then
    kubectl "describe pod $pod" | tail -n 12 >&2 || true
    die "a pod on $name does not reach the cluster (pod $pod is kept)"
  fi
  kubectl "delete pod $pod" >/dev/null
  log "a pod on $name reaches the cluster's DNS and API"
}

off() {
  if [ "$DRY_RUN" = 1 ]; then log "would drain $name, remove it from the cluster and shut it down"; return; fi
  server true || die "no answer from the k3s server at $SERVER_IP: nothing was changed"
  if [ "$(power)" = on ]; then
    if kubectl "get node $name" >/dev/null 2>&1; then
      kubectl "drain $name --ignore-daemonsets --delete-emptydir-data --timeout=300s" \
        || { kubectl "uncordon $name" || true; die "$name could not be emptied; it stays on and in use"; }
    fi
    worker "sudo systemctl stop k3s-agent; sudo systemd-run --on-active=2 systemctl poweroff" || die "no answer from $name: shut it down by hand, then repeat"
    wait_for 300 is_off || die "$name was told to shut down, but is still on"
  fi
  # Without its node object the cluster is complete again. The machine registers by itself when it starts.
  kubectl "delete node $name --ignore-not-found"
  log "$name is off and out of the cluster"
}
is_off() { [ "$(power)" = off ]; }

on() {
  if [ "$DRY_RUN" = 1 ]; then log "would switch $name on and wait for it"; return; fi
  server true || die "no answer from the k3s server at $SERVER_IP: start that one first"
  [ "$(power)" = on ] || machine_bmc on </dev/null
  wait_for 600 ready || die "$name did not come back to the cluster"
  kubectl "uncordon $name" >/dev/null
  log "$name is in the cluster"
}

case "$command" in
  check | off | on | disarm | join) "$command" ;;
  install) install "$@" ;;
  all) need_ansible; install "$@"; if [ "$DRY_RUN" = 1 ]; then log "would then join it"; else join; fi ;;
  *) die "$usage" ;;
esac
