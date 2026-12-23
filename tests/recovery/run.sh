#!/usr/bin/env bash
# Offline checks of the recovery paths (ADR 0026): the real playbook tasks and scripts, with a
# stub zfs. Needs bash, python3 with PyYAML, and ansible-core.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
export ANSIBLE_CONFIG="$repo/ansible.cfg" ANSIBLE_LOG_PATH="$work/ansible.log" MOCK="$work/mock"
export PATH="$here/mock:$PATH"
pass() { echo "ok   $1"; }
fail() { echo "FAIL $1"; tail -n 25 "$work/out" 2>/dev/null || true; exit 1; }

# --- restore drill, part 1 (replica) and "set aside" tasks, cut out of the real files
python3 - "$repo" "$work" <<'PY'
import sys, yaml
repo, work = sys.argv[1:]
play = yaml.safe_load(open(f"{repo}/ansible/playbooks/restore-drill.yml"))[0]
block = play["tasks"][0]["block"]
names = [t["name"] for t in block]
play.update(hosts="localhost", gather_facts=False, tasks=block[: names.index("Record the replica result") + 1])
play["vars"].update(homelab_pool_fast="fast", homelab_pool_bulk="bulk", homelab_state_dir=work)
yaml.safe_dump([play], open(f"{work}/drill.yml", "w"), sort_keys=False)
prev = {"hosts": "localhost", "gather_facts": False,
        "tasks": yaml.safe_load(open(f"{repo}/ansible/roles/protect/tasks/previous.yml")),
        "vars": {"homelab_pool_fast": "fast", "homelab_pool_bulk": "bulk",
                 "protect_replica_target": "bulk/replica/fast-k8s", "protect_stamp_dir": f"{work}/stamps",
                 "protect_host_backup_dir": f"{work}/host", "protect_etcd_dir": f"{work}/etcd"}}
yaml.safe_dump([prev], open(f"{work}/previous.yml", "w"), sort_keys=False)
PY
play() { ansible-playbook -i localhost, -c local "$work/$1.yml" > "$work/out" 2>&1; }
reset() { rm -rf "$MOCK"; mkdir -p "$MOCK"; : > "$MOCK/calls"; }
now="$(date +%s)"; old=$((now - 900000)); recent=$((now - 1800))
source_volumes() {
  printf 'fast/k8s\t%s\n' "$old" > "$MOCK/fast_k8s.created"
  for v in "$@"; do printf 'fast/k8s/%s\t%s\n' "${v%%:*}" "${v##*:}" >> "$MOCK/fast_k8s.created"; done
}
replica_volumes() { # name:newest-snapshot-time
  echo bulk/replica/fast-k8s > "$MOCK/bulk_replica_fast-k8s.sets"
  for v in "$@"; do
    echo "bulk/replica/fast-k8s/${v%%:*}" >> "$MOCK/bulk_replica_fast-k8s.sets"
    printf 'bulk/replica/fast-k8s/%s@s\t%s\n' "${v%%:*}" "${v##*:}" > "$MOCK/bulk_replica_fast-k8s_${v%%:*}.snaps"
  done
}

reset; source_volumes "pvc-1:$old"
play drill && fail "drill passes without any replica"
grep -q 'There is no replica' "$work/out" || fail "drill failed for another reason"
pass "drill fails when there is no replica"
reset; source_volumes "pvc-1:$old" "pvc-2:$old"; replica_volumes "pvc-1:$recent"
play drill && fail "drill passes with a volume missing"
grep -q 'without a replica: fast/k8s/pvc-2' "$work/out" || fail "drill failed for another reason"
pass "drill names the volume that has no replica"
reset; source_volumes "pvc-1:$old"; replica_volumes "pvc-1:$old"
play drill && fail "drill passes with an old replica"
grep -q 'more than a day old' "$work/out" || fail "drill failed for another reason"
pass "drill fails when the replica is old"
reset; source_volumes "pvc-1:$old" "pvc-new:$recent"; replica_volumes "pvc-1:$recent" "pvc-deleted:$old"
play drill || fail "drill fails with a good replica"
grep -q 'zfs clone .*bulk/replica/fast-k8s/pvc-1@s bulk/drill/r' "$MOCK/calls" || fail "newest snapshot not cloned"
pass "drill passes with a current replica, a new volume and a deleted one"

reset; echo 111 > "$MOCK/fast_k8s.guid"; echo 222 > "$MOCK/bulk_replica_fast-k8s.guid"
mkdir -p "$work"/{stamps,host/etc,etcd}; echo old > "$work/host/etc/key"
play previous || fail "setting aside"
grep -q 'zfs rename bulk/replica/fast-k8s bulk/replica/fast-k8s-before-' "$MOCK/calls" || fail "old replica not renamed"
grep -q old "$work"/host-before-*/etc/key || fail "old host backup not kept"
pass "after a rebuild the old replica and backups are set aside"
reset; printf '111\n333\n' > "$MOCK/fast_k8s.guid"; echo 111 > "$MOCK/bulk_replica_fast-k8s.guid"
rm -rf "$work"/host-before-* "$work"/etcd-before-*; touch "$work/stamps/host-backup.ok"
play previous || fail "previous on a normal system"
if grep -q rename "$MOCK/calls" || compgen -G "$work/host-before-*" >/dev/null; then fail "a normal re-run set things aside"; fi
pass "a normal re-run leaves them alone"
reset; echo 111 > "$MOCK/bulk_replica_fast-k8s.guid"
play previous || fail "previous with the fast pool missing"
if grep -q rename "$MOCK/calls"; then fail "renamed although the fast pool could not be read"; fi
pass "an unreadable fast pool changes nothing"

# --- homelab-volumes
sed -e "s#/run/homelab-volumes#$work/vol#; s#/var/lib/homelab#$work#; s#/usr/local/bin/k3s#false#" \
  "$repo/ansible/roles/base/files/homelab-volumes" > "$work/homelab-volumes"
chmod +x "$work/homelab-volumes"
reset; printf 'fast/k8s\nfast/k8s/pvc-1\nfast/k8s/pvc-cache\nfast/k8s/pvc-new\n' > "$MOCK/fast_k8s.sets"
printf 'fast/k8s/pvc-1@syncoid_x\nfast/k8s/pvc-1@autosnap_2\nfast/k8s/pvc-1@autosnap_1\n' > "$MOCK/fast_k8s_pvc-1.snaps"
echo 'fast/k8s/pvc-cache@autosnap_1' > "$MOCK/fast_k8s_pvc-cache.snaps"; : > "$MOCK/fast_k8s_pvc-new.snaps"
printf 'pvc-1 telemetry data fast\npvc-cache registry-cache cache bulk\n' > "$work/volumes.txt"
HOMELAB_SKIP_NAMESPACES="registry-cache homelab-verify" "$work/homelab-volumes" mount fast/k8s > "$work/out" 2>&1 || fail "homelab-volumes mount"
[ "$(grep -c '^mount' "$MOCK/calls")" = 1 ] || fail "expected one mounted volume"
grep -q "mount -t zfs -o ro fast/k8s/pvc-1@autosnap_2 $work/vol/fast/pvc-1" "$MOCK/calls" || fail "wrong snapshot"
grep -q pvc-1 "$work/volumes.txt" || fail "the volume map was lost while the cluster was down"
"$work/homelab-volumes" umount && [ ! -d "$work/vol" ] || fail "umount"
pass "off-site volumes: newest sanoid snapshot, caches skipped, map kept"

# --- mistakes that broke recovery before
if grep -rnE 'etcd-snapshot save.* --(etcd-snapshot-)?dir' "$repo/ansible/playbooks" "$repo/ansible/roles"; then
  fail "etcd-snapshot save with --dir (k3s rejects it when the config sets the directory)"
fi
if grep -rnE 'restic backup.*--one-file-system' "$repo/ansible/roles"; then
  fail "restic --one-file-system skips the datasets below backups/"
fi
pass "no known-bad snapshot or backup flags"
