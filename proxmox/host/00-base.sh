#!/usr/bin/env bash
# First steps on a freshly installed Proxmox node, as root: package sources, updates, boot options, this repository.
# rebuild/rebuild.sh sends it over SSH before the repository is there, so it uses nothing else from it.
# Usage: 00-base.sh REPO-URL REF "KERNEL OPTIONS". Can be repeated.
set -euo pipefail
repo="${1:?repository URL}" ref="${2:?branch or tag}" cmdline="${3:-}"
export DEBIAN_FRONTEND=noninteractive
src=/etc/apt/sources.list.d
for f in "$src/pve-enterprise.sources" "$src/ceph.sources"; do # they need a subscription
  if [ -f "$f" ] && ! grep -q '^Enabled: no' "$f"; then sed -i -e '/^Enabled:/d' -e '/^Types:/i Enabled: no' "$f"; fi
done
# shellcheck source=/dev/null
. /etc/os-release
cat > "$src/proxmox.sources" <<E
Types: deb
URIs: http://download.proxmox.com/debian/pve
Suites: $VERSION_CODENAME
Components: pve-no-subscription
Signed-By: /usr/share/keyrings/proxmox-archive-keyring.gpg
E
apt-get update -qq
apt-get -y -qq -o Dpkg::Options::=--force-confold dist-upgrade > /var/log/homelab-upgrade.log 2>&1 || { tail -n 20 /var/log/homelab-upgrade.log >&2; exit 1; }
apt-get install -y -qq git python3-websocket >/dev/null

if [ -n "$cmdline" ]; then
  if [ -s /etc/kernel/cmdline ] && [ ! -d /etc/default/grub.d ]; then
    echo "this node boots with systemd-boot: add '$cmdline' to /etc/kernel/cmdline by hand" >&2; exit 1
  fi
  line="GRUB_CMDLINE_LINUX=\"$cmdline\""
  if [ "$(cat /etc/default/grub.d/zz-homelab.cfg 2>/dev/null)" != "$line" ]; then # zz: after the installer's own file
    printf '%s\n' "$line" > /etc/default/grub.d/zz-homelab.cfg
    update-grub > /dev/null 2>&1
  fi
fi

if [ -d /root/homelab/.git ]; then
  git -C /root/homelab fetch -q origin "$ref" && git -C /root/homelab checkout -q -B "$ref" FETCH_HEAD
else
  git clone -q --branch "$ref" "$repo" /root/homelab
fi
echo "base: $(pveversion), repository at $(git -C /root/homelab log --oneline -1)"
