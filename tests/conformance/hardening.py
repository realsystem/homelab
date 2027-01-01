#!/usr/bin/env python3
"""Every container in our own manifests must drop all capabilities, forbid privilege escalation, have a read-only root
file system and the default seccomp profile. Usage: hardening.py FILE..."""
import sys

import yaml


def problems(pod):
    for c in pod.get("initContainers", []) + pod["containers"]:
        sc = c.get("securityContext", {})
        profile = (sc.get("seccompProfile") or pod.get("securityContext", {}).get("seccompProfile") or {}).get("type")
        checks = {
            "allowPrivilegeEscalation: false": sc.get("allowPrivilegeEscalation") is False,
            "readOnlyRootFilesystem: true": sc.get("readOnlyRootFilesystem") is True,
            "capabilities.drop: [ALL]": "ALL" in sc.get("capabilities", {}).get("drop", []),
            "seccompProfile RuntimeDefault": profile == "RuntimeDefault",
            "a memory limit": bool(c.get("resources", {}).get("limits", {}).get("memory")),
        }
        yield from (f"{c['name']} lacks {what}" for what, good in checks.items() if not good)


def main(files):
    seen, bad = 0, []
    for name in files:
        with open(name, encoding="utf-8") as f:
            text = f.read()
        for doc in yaml.safe_load_all(text):
            spec = (doc or {}).get("spec", {})
            spec = spec.get("jobTemplate", {}).get("spec", spec)
            pod = spec.get("template", {}).get("spec") if isinstance(spec.get("template"), dict) else None
            if pod and "containers" in pod:
                seen += 1
                bad += [f"{name}: {p}" for p in problems(pod)]
    print("\n".join(bad) or f"ok: {seen} workloads")
    return 1 if bad or not seen else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
