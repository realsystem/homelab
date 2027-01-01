#!/bin/bash
# Tests the collection (ansible/collection) against stand-ins for k3s, zpool and ./deploy, in a container with the server's
# operating system and systemd. The checkout, the settings, the firewall template and the refusals are the real ones; a real
# deploy needs a machine (docs/AUTOMATION.md, section 12). Needs Docker. KEEP=1 leaves the container.
set -euo pipefail
cd "$(dirname "$0")/../.."
name="orch-homelab-collection-$$"
image=orch-homelab-collection
trap '[ -n "${KEEP:-}" ] || docker rm -f "$name" >/dev/null 2>&1 || true' EXIT
docker build -q -t "$image" tests/collection >/dev/null
docker run -d --name "$name" --privileged --cgroupns=private --tmpfs /run --tmpfs /tmp -v "$PWD:/src:ro" "$image" >/dev/null
in_c() { docker exec -i "$name" bash -euc "$1"; }
until in_c 'systemctl is-system-running 2>/dev/null | grep -qE "running|degraded"' 2>/dev/null; do sleep 1; done

# The repository as the role fetches it: this working tree with the stand-in for ./deploy, as two commits, behind an https URL.
in_c '
mkdir -p /run/stub/pools /srv/repo /root/c/ansible_collections/realsystem
ln -s /src/ansible/collection /root/c/ansible_collections/realsystem/homelab
install -m 0755 /src/tests/collection/stub/zpool /usr/local/sbin/zpool
cd /srv/repo; git init -q -b main
git config --global user.name test; git config --global user.email test@example.org; git config --global safe.directory "*"
mkdir -p ansible; cp -r /src/ansible/roles /src/ansible/playbooks /src/ansible/inventory ansible/; ln -s /src/ansible/collections ansible/collections; cp /src/ansible.cfg .
cp /src/tests/collection/stub/deploy deploy
sed -i "s/^k3s_version:.*/k3s_version: v1.0.0+k3s1/" ansible/inventory/group_vars/all/homelab.yml
git add -A; git commit -qm one; git rev-parse HEAD > /root/one
sed -i "s/^k3s_version:.*/k3s_version: v1.0.1+k3s1/" ansible/inventory/group_vars/all/homelab.yml
git commit -qam two; git rev-parse HEAD > /root/two
git config --system url."file:///srv/repo".insteadOf https://git.example.org/homelab
printf "AGE-SECRET-KEY-1TESTONLYNOTAKEY\n" > /root/age.key; printf "AGE-SECRET-KEY-1ANOTHERTESTKEY\n" > /root/other.key'
one="$(in_c 'cat /root/one')"; two="$(in_c 'cat /root/two')"

vars() { # VERSION [EXTRA JSON]
  local extra="${2:-}" settings="${SETTINGS:-}"
  printf '{"homelab_deploy_version":"%s","homelab_deploy_repo_url":"https://git.example.org/homelab","homelab_deploy_verify_timeout":1,' "$1"
  printf '"homelab_deploy_verify_client":"","role":"%s","homelab_deploy_workers_v4":["192.0.2.11"],' "${ROLE:-cluster}"
  printf '"homelab_deploy_instance_secrets":{"homelab_offsite_password":"%s"},"homelab_deploy_instance":{%s}%s}' "${SECRET:-made-up-secret-1}" "${settings#,}" "${extra:+,$extra}"
}
play() { # VARS [ansible-playbook options]: output in $out, result in $rc
  local v="$1"; shift; rc=0
  # shellcheck disable=SC2016
  out="$(docker exec -i "$name" bash -c 'cat > /root/v.json; cd /root; ANSIBLE_COLLECTIONS_PATH=/root/c ANSIBLE_LOCALHOST_WARNING=False \
    ansible-playbook -i localhost, -c local /src/tests/collection/play.yml -e @/root/v.json "$@"' _ "$@" <<<"$v" 2>&1)" || rc=$?
  ! grep -q 'made-up-secret' <<<"$out" || fail "a secret was printed"
  ! grep -q 'AGE-SECRET-KEY' <<<"$out" || fail "a key was printed"
}
fail() { echo "FAIL $1"; tail -n 40 <<<"$out"; exit 1; }
good() { [ "$rc" = 0 ] || fail "$1: the play failed"; }
refused() {
  if [ "$rc" = 0 ] || ! tr -s ' \n' ' ' <<<"$out" | grep -qF -- "$2"; then fail "$1: expected a refusal with: $2"; fi
  echo "ok   $1"
}
calls() { in_c 'touch /run/stub/calls; cat /run/stub/calls; : > /run/stub/calls' | tr '\n' ' '; }
ran() { local c; c="$(calls)"; [ "$c" = "$2" ] || fail "$1: ran '$c', expected '$2'"; echo "ok   $1"; }
unchanged() { grep -qE 'changed=0 .*failed=0 .*rescued=0' <<<"$out" || fail "$1: something changed"; }
first='"homelab_deploy_allow_first_install":true,"homelab_deploy_age_key_file":"/root/age.key"'

out=""; rc=0
play "$(vars "$one")";                           refused "a first installation must be allowed" "set homelab_deploy_allow_first_install"
play "$(vars "$one" '"homelab_deploy_allow_first_install":true')"; refused "the age key must exist" "age.key is missing"
play "$(vars main "$first")";                    refused "a branch is not a version" "must be a full commit SHA"
play "$(SETTINGS=',"homelab_allow_wipe":true' vars "$one" "$first")"; refused "wiping disks cannot be allowed" "homelab_allow_wipe is never accepted"
play "$(vars "$one" "$first,\"homelab_deploy_firewall_allow\":[{\"address\":\"host\",\"port\":1}]")"; refused "a name is not an address" "must be IPv4 addresses"
play "$(SETTINGS=',"homelab_offsite_password":"x"' vars "$one" "$first")"; refused "a secret among the plain settings" "Move them from homelab_deploy_instance to homelab_deploy_instance_secrets"
lan=',"homelab_lan_enabled":true,"homelab_lan_pool":"192.0.2.9-192.0.2.100","homelab_lan_gateway_ip":"192.0.2.'
play "$(SETTINGS="${lan}101\"" vars "$one" "$first")"; refused "a gateway address outside the pool" "must be an address from homelab_lan_pool"
play "$(SETTINGS="${lan}10\"" vars "$one" "$first")" -e entry=validate; good "a gateway address in the pool"; echo "ok   a gateway address in the pool"
in_c 'test ! -e /opt/realsystem && test ! -e /etc/homelab && test ! -e /var/lib/realsystem' || fail "a refusal left something behind"
play "$(SETTINGS=',"homelab_arc_max_gib":1' vars "$one" "$first")" --check --diff; good "check mode"; ran "check mode runs nothing" ""
! grep -q 'REDACTED' <<<"$(tail -2 <<<"$out")" || fail "a plain setting hides numbers in the summary"
in_c 'test ! -e /opt/realsystem && test ! -e /etc/homelab' || fail "check mode changed something"

in_c 'touch /etc/systemd/system/homelab-pxe.service'
play "$(vars "$one" "$first")";                  refused "a boot server never becomes a cluster (unit)" "This machine is a network boot server"
in_c 'rm /etc/systemd/system/homelab-pxe.service; mkdir -p /etc/homelab; touch /etc/homelab/pxe-server-only'
play "$(vars "$one" "$first")";                  refused "a boot server never becomes a cluster (mark)" "This machine is a network boot server"
for verb in "site" "site --tags storage" "check" "upgrade"; do # by hand, with the real playbooks
  rc=0; out="$(in_c "cd /srv/repo && ansible-playbook ansible/playbooks/${verb/ /.yml }$([[ $verb = *' '* ]] || echo .yml)" 2>&1)" || rc=$?
  refused "./deploy $verb refuses a boot server" "This machine is a network boot server"
done
in_c 'rm -r /etc/homelab'
ran "none of that ran ./deploy" ""

SETTINGS=',"homelab_lan_enabeld":true' play "$(SETTINGS=',"homelab_lan_enabeld":true' vars "$one" "$first")"
refused "an unknown setting" "homelab_lan_enabeld"
in_c 'touch /run/stub/fail-check'
play "$(vars "$one" "$first")";                  refused "the repository's preflight can refuse" "broken on purpose"
in_c 'rm /run/stub/fail-check; test ! -e /etc/homelab/instance.yml' || fail "settings that were refused stayed"
ran "the deploy does not start after that" "check "
in_c 'touch /run/stub/fail-site'
play "$(vars "$one" "$first")";                  refused "a failed deploy is reported" "./deploy site failed"
in_c 'test ! -e /var/lib/realsystem/homelab.json' || fail "a failed deploy was recorded"
in_c 'rm /run/stub/fail-site'; calls >/dev/null
play "$(vars "$one" "$first")";                  good "first installation"; ran "the next run tries again" "check site "
# shellcheck disable=SC2016
in_c '[ "$(stat -c %a:%U /etc/homelab/instance.yml /etc/homelab/age.key /var/lib/realsystem/homelab.json | sort -u)" = 600:root ]' || fail "file modes"
in_c '! grep -q made-up /var/lib/realsystem/homelab.json' || fail "a secret is in the state file"
play "$(vars "$one")" --check;                   good "check mode, installed"; unchanged "check mode, installed"
play "$(vars "$one")";                           good "second run"; unchanged "second run"; ran "a second run changes nothing" ""
play "$(vars "$one")" -e entry=verify;           good "verify alone"; unchanged "verify alone"; echo "ok   verify alone"

SECRET=made-up-secret-2 play "$(SECRET=made-up-secret-2 vars "$one")" --check --diff; good "changed setting, check mode"
grep -q 'Changed: homelab_offsite_password' <<<"$out" || fail "the changed name is not reported"
ran "check mode only reports a changed setting" ""
play "$(SECRET=made-up-secret-2 vars "$one")";   good "changed setting"; ran "a changed setting is deployed" "check site "
allow='"homelab_deploy_firewall_allow":[{"address":"192.0.2.30","port":9100,"service":"metrics"}]'
play "$(SECRET=made-up-secret-2 vars "$one" "$allow")"; good "firewall entry"; calls >/dev/null
in_c 'nft list table inet homelab | grep -q "192.0.2.30 tcp dport 9100 accept"' || fail "the port is not open"
play "$(SECRET=made-up-secret-2 vars "$one")";   good "firewall entry removed"; calls >/dev/null
in_c '! nft list table inet homelab | grep -q 9100' || fail "the port is still open"
in_c 'nft list table inet homelab | grep -q 192.0.2.11' || fail "the worker is shut out"
echo "ok   firewall entries come and go, the worker stays"
in_c 'nft delete table inet homelab'
play "$(SECRET=made-up-secret-2 vars "$one")";   good "repair"; ran "a missing firewall is repaired" "check site "
in_c 'nft list table inet homelab | grep -q 192.0.2.11' || fail "the firewall did not come back"
in_c 'nft insert rule inet homelab input tcp dport 9999 accept'
play "$(SECRET=made-up-secret-2 vars "$one")";   good "a hole"; ran "a rule added by hand is noticed" "check site "
in_c '! nft list table inet homelab | grep -q 9999' || fail "the hole is still there"

now() { SECRET=made-up-secret-2 vars "$@"; }
play "$(now "$one" '"homelab_deploy_workers_v4":[]' | sed 's/"homelab_deploy_workers_v4":\["192.0.2.11"\],//')"; refused "a worker is not shut out by mistake" "lack them: 192.0.2.11"
in_c 'echo 192.0.2.12 > /run/stub/workers'
play "$(now "$one")";                            refused "a joined worker must stay admitted" "lack them: 192.0.2.12"
in_c 'rm /run/stub/workers; mv /run/stub/pools/bulk /run/stub/bulk'
play "$(now "$one" "$first")";                   refused "a missing pool is never made again" "these pools are not imported: bulk"
in_c 'mv /run/stub/bulk /run/stub/pools/bulk'
play "$(now "$one" '"homelab_deploy_age_key_file":"/root/other.key"')"; refused "an installed key is never replaced" "An installed key is never replaced"
in_c 'grep -q TESTONLY /etc/homelab/age.key' || fail "the key changed"
ran "none of that ran ./deploy, again" ""

in_c 'touch /run/stub/fail-check'
play "$(now "$two")";                            refused "a refused new version" "still runs what it ran before"
in_c "rm /run/stub/fail-check; [ \"\$(git -C /opt/realsystem/homelab rev-parse HEAD)\" = $one ]" || fail "the checkout did not go back"
calls >/dev/null
play "$(now "$two")";                            good "new version"; ran "a new version upgrades k3s with rollback, then deploys" "check upgrade site "
play "$(now "$one")";                            refused "k3s is never downgraded" "older k3s"
in_c 'echo x >> /opt/realsystem/homelab/deploy'
play "$(now "$two")";                            refused "local changes are not discarded" "has local changes"
in_c 'git -C /opt/realsystem/homelab checkout -q deploy; echo "{broken" > /var/lib/realsystem/homelab.json'
play "$(now "$two")";                            good "damaged state"; ran "a damaged state file means deploy again" "check site "
in_c 'ls /var/lib/realsystem/homelab.json.unreadable-* >/dev/null' || fail "the damaged file was not kept"
in_c "echo $one > /run/stub/flux-commit"
play "$(now "$two")" -e entry=verify;            refused "verify sees Flux at another commit" "Flux is not at $two"
in_c "echo $two > /run/stub/flux-commit; echo DEGRADED > /run/stub/pools/bulk"
play "$(now "$two")" -e entry=verify;            refused "verify sees a degraded pool" "must be ONLINE"
in_c 'echo ONLINE > /run/stub/pools/bulk; touch /run/stub/unhealthy'
play "$(now "$two")" -e entry=verify;            refused "verify sees a node that is not Ready" "is not Ready"
in_c 'rm /run/stub/unhealthy /var/lib/realsystem/homelab.json; echo "homelab_ntfy_topic: mine" >> /etc/homelab/instance.yml'
play "$(now "$two")";                            refused "hand-made settings are not dropped" "homelab_ntfy_topic"
play "$(ROLE=pxe_server now "$two")";            refused "the boot server role refuses a k3s machine" "k3s is installed here"
echo "all good"
