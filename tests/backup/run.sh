#!/bin/bash
# Tests the role `backup`: the collector against files, databases and stand-ins for switches, the store against real restic with an append-only
# second copy behind rclone. Needs Docker.
set -euo pipefail
cd "$(dirname "$0")/../.."
docker build -q -t homelab-backup-test tests/backup >/dev/null
docker run --rm -v "$PWD:/src:ro" homelab-backup-test sh -c 'cp -r /src/tests/backup /src/ansible/collection/roles/backup/files /tmp/ && cp /tmp/files/*.py /tmp/backup/ && cd /tmp/backup && python3 -m pytest -q -n 6 --dist loadgroup --timeout 90 -p no:cacheprovider'
