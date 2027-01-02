"""Runs on the main server, read-only, as an ordinary user: what the standby server must hold, as JSON."""
import json
import os
from pathlib import Path

top = Path("/srv/homelab-pxe/http")
files = []
for folder, _, names in os.walk(top):
    for name in names:
        p = Path(folder, name)
        path = str(p.relative_to(top))
        # Unattended installs stay with the main server: their files name its address and hold answers for one machine.
        if path == "boot.ipxe" or path.split("/")[0].startswith("auto") or name.endswith("-auto.iso"):
            continue
        if name.startswith(".") or name.endswith((".part", ".tmp")):
            continue
        st = p.stat()
        files.append({"path": path, "size": st.st_size, "mtime": st.st_mtime_ns})
print(json.dumps(sorted(files, key=lambda f: f["path"])))
