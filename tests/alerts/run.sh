#!/usr/bin/env sh
# Renders the stale-source rules (ansible/roles/gitops/templates/vmalert-rules.yml.j2) with
# tests/alerts/vars.json and runs vmalert-tool's unit tests on them.
#   tests/alerts/run.sh                   uses vmalert-tool from PATH
#   VMALERT_TOOL="docker run ..." ...     any other way to run it (the work dir is passed as $1)
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
python3 - "$repo" "$here/vars.json" "$work/rules.yml" <<'PY'
import json, sys, jinja2
repo, vars_file, out = sys.argv[1:4]
env = jinja2.Environment(trim_blocks=True, lstrip_blocks=True)  # as Ansible's template lookup
text = open(f"{repo}/ansible/roles/gitops/templates/vmalert-rules.yml.j2").read()
open(out, "w").write(env.from_string(text).render(**json.load(open(vars_file))))
PY
cp "$here"/*.test.yml "$work/"
cd "$work"
${VMALERT_TOOL:-vmalert-tool} unittest --disableAlertgroupLabel --files "$work/telemetry.test.yml" --files "$work/telemetry-long.test.yml"
