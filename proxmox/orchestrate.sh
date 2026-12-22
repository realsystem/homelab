#!/usr/bin/env bash
# One command from inventory to running cluster, run on the operator machine.
# Order: validate, template, VMs, guest prep, ./deploy on the server (control plane and
# add-ons, unchanged), then agents (token read from the server), then kubeconfig.
# Usage: orchestrate.sh [--dry-run | --check] [stage...]
#   stages: template vms prep deploy agents kubeconfig   (default: all, in that order)
# --dry-run prints every Proxmox command and contacts no guest.
# --check   does the same for Proxmox and runs the guest playbooks in Ansible check mode.
set -euo pipefail
# shellcheck source-path=SCRIPTDIR source=lib/common.sh
. "$(dirname "$0")/lib/common.sh"

mode=apply
stages=()
for arg in "$@"; do
  case "$arg" in
    --dry-run) mode=dry; DRY_RUN=1 ;;
    --check) mode=check; DRY_RUN=1 ;;
    template | vms | prep | deploy | agents | kubeconfig) stages+=("$arg") ;;
    *) die "unknown argument $arg" ;;
  esac
done
[ "${#stages[@]}" -gt 0 ] || stages=(template vms prep deploy agents kubeconfig)
export DRY_RUN
need python3
[ "$DRY_RUN" = 1 ] || need ssh
inv validate >/dev/null
# New VMs have unknown host keys: accept them on first contact, never a changed one.
export ANSIBLE_SSH_COMMON_ARGS="${ANSIBLE_SSH_COMMON_ARGS:--o StrictHostKeyChecking=accept-new}"
export ANSIBLE_HOST_KEY_CHECKING=True  # ansible.cfg turns it off; keys travel over this link

play() {
  local book="$1" extra=()
  case "$mode" in
    dry) printf '+ ansible-playbook proxmox/ansible/%s\n' "$book"; return 0 ;;
    check) extra=(--check --diff) ;;
  esac
  need ansible-playbook
  ANSIBLE_CONFIG="$REPO_DIR/ansible.cfg" ansible-playbook -i "$PVE_DIR/lib/inventory.py" \
    "$PVE_DIR/ansible/$book" "${extra[@]}"
}

for stage in "${stages[@]}"; do
  log "stage: $stage"
  case "$stage" in
    template)
      seen=" "
      for h in $(inv hosts); do
        load_vm "$h"
        case "$seen" in *" $VM_NODE "*) continue ;; esac
        seen="$seen$VM_NODE "
        "$PVE_DIR/template/build-template.sh" "$h"
      done
      ;;
    vms) "$PVE_DIR/vm/vm.sh" create all ;;
    prep) play guest-prep.yml ;;
    deploy) play deploy.yml ;;
    agents) play join-agents.yml ;;
    kubeconfig) play kubeconfig.yml ;;
  esac
done
