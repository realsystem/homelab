#!/bin/bash
# The pinned checksum of Flux must be the one its release publishes: a new version needs a new checksum
set -euo pipefail
cd "$(dirname "$0")/.."
get() { sed -nE "s/^homelab_flux_$1: ([^ ]+).*/\1/p" ansible/inventory/group_vars/all/homelab.yml; }
version=$(get version) want=$(get sha256)
published=$(curl -fsSL --retry 5 --retry-all-errors "https://github.com/fluxcd/flux2/releases/download/$version/flux_${version#v}_checksums.txt" | awk '$2 == "install.yaml" {print $1}')
[[ -n $published && $published == "$want" ]] || { echo "Flux $version: pinned checksum $want, published ${published:-none}" >&2; exit 1; }
echo "ok: Flux $version has the pinned checksum"
