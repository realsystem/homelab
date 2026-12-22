#!/usr/bin/env bash
# Health check from the operator machine. Read-only unless --reboot-test is given.
# Usage: validate.sh [--dry-run] [--reboot-test <host> --yes]
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=lib/common.sh
. "$(dirname "$0")/lib/common.sh"

reboot_host="" yes=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --reboot-test) reboot_host="${2:?host}"; shift ;;
    --yes) yes=1 ;;
    *) die "unknown argument $1" ;;
  esac
  shift
done
need python3
[ "$DRY_RUN" = 1 ] || need ssh
inv validate >/dev/null
fails=0

check() { # check "description" command...
  local what="$1"
  shift
  if [ "$DRY_RUN" = 1 ]; then
    printf '+ %s: %s\n' "$what" "$*"
  elif "$@" >/dev/null 2>&1; then
    printf 'ok    %s\n' "$what"
  else
    printf 'FAIL  %s\n' "$what"
    fails=$((fails + 1))
  fi
}
guest() { # guest IP command-string
  ssh -o BatchMode=yes -o ConnectTimeout=10 -o StrictHostKeyChecking=accept-new "$C_ADMIN_USER@$1" "$2"
}
vm_running() { grep -q running <<<"$(on_node qm status "$VM_ID")"; }
agent_reports_ip() { grep -qF "\"${VM_IP%/*}\"" <<<"$(on_node qm agent "$VM_ID" network-get-interfaces)"; }
cloud_init_done() {
  local rc=0
  guest "${VM_IP%/*}" 'cloud-init status --wait' || rc=$?
  [ "$rc" = 0 ] || [ "$rc" = 2 ]
}

server=""
for h in $(inv hosts); do
  load_vm "$h"
  [ "$VM_ROLE" = server ] && server="${VM_IP%/*}"
  check "$h: VM running" vm_running
  check "$h: guest agent reports $VM_IP" agent_reports_ip
  check "$h: cloud-init finished" cloud_init_done
  check "$h: has a machine-id" guest "${VM_IP%/*}" 'test -s /etc/machine-id'
done

dupes="$(for h in $(inv hosts); do
  load_vm "$h"
  [ "$DRY_RUN" = 1 ] || guest "${VM_IP%/*}" 'cat /etc/machine-id' 2>/dev/null || true
done | sort | uniq -d)"
check "machine-ids are unique" test -z "$dupes"

load_vm "$(inv hosts server)"
if [ -n "${STORAGE_NIC:-}" ]; then
  check "$VM_NODE: $STORAGE_NIC link is 10000Mb/s or more" on_node sh -c \
    "s=\$(cat /sys/class/net/$STORAGE_NIC/speed); [ \"\$s\" -ge 10000 ]"
  check "$VM_NODE: $STORAGE_NIC has no rx/tx errors" on_node sh -c \
    "cd /sys/class/net/$STORAGE_NIC/statistics && [ \$(cat rx_errors) -eq 0 ] && [ \$(cat tx_errors) -eq 0 ]"
fi

K='sudo k3s kubectl'
check "all nodes Ready" guest "$server" "$K wait node --all --for=condition=Ready --timeout=60s"
if [ "$DRY_RUN" != 1 ]; then guest "$server" "$K get nodes -o wide" || true; fi
check "CoreDNS available" guest "$server" "$K -n kube-system rollout status deploy/coredns --timeout=60s"
# flannel is built into k3s (no CNI pods); its interface and every node's annotation show it is up.
check "flannel interface present" guest "$server" 'ip link show flannel.1'
check "no pod stuck outside Running/Succeeded" guest "$server" \
  "test -z \"\$($K get pods -A --no-headers --field-selector=status.phase!=Running,status.phase!=Succeeded)\""
check "cluster DNS resolves from a pod" guest "$server" \
  "$K delete pod dnsprobe --ignore-not-found && $K run dnsprobe --restart=Never --image=busybox:1.37.0 -- nslookup kubernetes.default.svc.cluster.local && $K wait pod/dnsprobe --for=jsonpath='{.status.phase}'=Succeeded --timeout=90s && $K delete pod dnsprobe"
# The repository's own verify role: pools, storage-class PVC write test, Flux, listeners.
check "./deploy status (PVC read/write, pools, Flux)" guest "$server" 'cd ~/homelab && sudo ./deploy status'
if [ "$DRY_RUN" != 1 ] && guest "$server" "$K get storageclass bulk-nfs" >/dev/null 2>&1; then
  check "bulk-nfs PVC write and read" guest "$server" "$K apply -f - <<'YAML' && $K wait pod/nfsprobe --for=jsonpath='{.status.phase}'=Succeeded --timeout=180s; rc=\$?; $K delete pod/nfsprobe pvc/nfsprobe; exit \$rc
apiVersion: v1
kind: PersistentVolumeClaim
metadata: {name: nfsprobe}
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: bulk-nfs
  resources: {requests: {storage: 1Gi}}
---
apiVersion: v1
kind: Pod
metadata: {name: nfsprobe}
spec:
  restartPolicy: Never
  containers:
    - name: probe
      image: busybox:1.37.0
      command: [sh, -c, 'echo ok > /d/p && grep -q ok /d/p && rm /d/p']
      volumeMounts: [{name: d, mountPath: /d}]
  volumes: [{name: d, persistentVolumeClaim: {claimName: nfsprobe}}]
YAML"
  log "note: bulk-nfs keeps released volumes (Retain); remove the probe PV and directory when convenient"
fi

if [ -n "$reboot_host" ]; then
  [ "$yes" = 1 ] || [ "$DRY_RUN" = 1 ] || die "--reboot-test reboots $reboot_host; add --yes"
  load_vm "$reboot_host"
  if [ "$DRY_RUN" = 1 ]; then
    change_node qm reboot "$VM_ID" --timeout 240
  else
    before="$(guest "${VM_IP%/*}" 'cat /proc/sys/kernel/random/boot_id')"
    change_node qm reboot "$VM_ID" --timeout 240
    after="$before"
    for _ in $(seq 1 60); do
      after="$(guest "${VM_IP%/*}" 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null || echo "$before")"
      [ "$after" != "$before" ] && break
      sleep 10
    done
    check "$reboot_host rebooted" test "$after" != "$before"
    check "$reboot_host Ready again" guest "$server" \
      "for i in \$(seq 1 30); do $K wait node/$reboot_host --for=condition=Ready --timeout=10s && exit 0; sleep 10; done; exit 1"
    check "deploy status after the reboot" guest "$server" 'cd ~/homelab && sudo ./deploy status'
  fi
fi

[ "$fails" = 0 ] || die "$fails check(s) failed: see docs/proxmox/VALIDATION.md"
