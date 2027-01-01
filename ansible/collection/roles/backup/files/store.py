#!/usr/bin/env python3
"""The encrypted store on the controller. A thin layer over restic: one snapshot per item, host = machine, tag = item.

  store.py ready                       make the store if the folder is empty; stop if the password does not open it
  store.py put MACHINE ITEM FILE SHA   take in a collected tar file
  store.py copy                        bring the second copy up to date, then compare the two
  store.py prune                       apply the retention to the first store
  store.py status                      reads the list of machines, items and results from stdin, prints the report as JSON
  store.py check                       read everything back, in both stores
  store.py get MACHINE ITEM FOLDER [SNAPSHOT]   unpack into an empty folder; from the second copy if the first store cannot, or if
                                       BACKUP_FROM=copy

Environment: BACKUP_STORE (folder), RESTIC_PASSWORD, BACKUP_COPY (JSON list: the SSH command of the second copy; empty = none),
BACKUP_KEEP (options of `restic forget`).
"""
import datetime
import hashlib
import json
import os
import shlex
import subprocess
import sys
import tarfile

STORE = os.environ.get("BACKUP_STORE", "/store")
COPY = json.loads(os.environ.get("BACKUP_COPY") or "[]")
KEEP = shlex.split(os.environ.get("BACKUP_KEEP", "--keep-within 2d --keep-daily 14 --keep-weekly 8 --keep-monthly 12"))
WAIT = ["--retry-lock", "5m"]


def first():
    return ["-r", STORE]


def second():
    # The other machine runs `rclone serve restic --stdio --append-only` whatever is asked for: its authorized_keys says so
    return ["-r", "rclone:copy", "-o", "rclone.program=" + shlex.join(COPY), "-o", "rclone.args=backup"]


def from_second():
    return [x for x in second() if x != "-r"]


def restic(repo, *args, check=True, **more):
    r = subprocess.run(["restic", *repo, *args], capture_output=True, text=True, **more)
    if check and r.returncode:
        raise SystemExit(f"restic {args[0]}: {(r.stderr or r.stdout).strip()[-600:]}")
    return r


def snapshots(repo, *args):
    return json.loads(restic(repo, "snapshots", "--json", "--no-lock", *args).stdout or "[]")


def make(repo, what, like=()):
    r = restic(repo, "cat", "config", "--no-lock", check=False)
    if r.returncode == 0:
        return
    if r.returncode == 12:
        raise SystemExit(f"{what}: the password does not open it. Nothing was changed")
    if r.returncode != 10:  # 10: there is no store yet
        raise SystemExit(f"{what}: {r.stderr.strip()[-400:]}")
    if repo == first() and os.path.isdir(STORE) and os.listdir(STORE):
        raise SystemExit(f"{what}: the folder is not empty, and is not a store. Nothing was changed")
    restic(repo, "init", *like, env={**os.environ, "RESTIC_FROM_PASSWORD": os.environ["RESTIC_PASSWORD"]})


def ready():
    like = []
    if COPY and os.path.isdir(STORE) and not os.listdir(STORE) and restic(second(), "cat", "config", "--no-lock", check=False).returncode == 0:
        like = ["--copy-chunker-params", "--from-repo", *from_second()]   # another computer was here first: what both have is stored once
    make(first(), "the store", like)


def put(machine, item, path, sha):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        while block := f.read(1 << 20):
            digest.update(block)
    if digest.hexdigest() != sha:
        raise SystemExit("the file was damaged on the way")
    with tarfile.open(path) as tar:  # readable to the end
        files = sum(1 for _ in tar)
    with open(path, "rb") as f:
        out = restic(first(), "backup", "--json", "--stdin", "--stdin-filename", f"/{machine}/{item}.tar", "--host", machine, "--tag", item, *WAIT, stdin=f).stdout
    done = json.loads(out.strip().splitlines()[-1])
    print(json.dumps({"snapshot": done["snapshot_id"][:8], "new_bytes": done["data_added_packed"], "files": files}))


def prune():
    restic(first(), "forget", "--group-by", "host,tags", "--prune", *KEEP, *WAIT)


def newest(repo):
    out = {}
    for s in snapshots(repo):
        for tag in s.get("tags") or []:
            out[s["hostname"], tag] = max(out.get((s["hostname"], tag), s), s, key=lambda x: moment(x["time"]))
    return out


def copy():
    if not COPY:
        print("no second copy is set up")
        return
    env = {**os.environ, "RESTIC_FROM_PASSWORD": os.environ["RESTIC_PASSWORD"]}
    source = ["--from-repo", STORE]
    r = restic(second(), "cat", "config", "--no-lock", check=False)
    if r.returncode == 12:
        raise SystemExit("the second copy: the password does not open it. Nothing was changed")
    if r.returncode:
        # The same chunk sizes as the first store, or nothing would be recognised as already there
        r2 = restic(second(), "init", "--copy-chunker-params", *source, check=False, env=env)
        if r2.returncode:
            raise SystemExit(f"the second copy cannot be used: {r.stderr.strip()[-300:]} {r2.stderr.strip()[-300:]}")
    restic(second(), "copy", *source, *WAIT, env=env)
    here, there = newest(first()), newest(second())
    # Another computer saves into the same second copy. Its newest backups are fetched, or this one would call them too old
    newer = [s["id"] for k, s in there.items() if k not in here or moment(s["time"]) > moment(here[k]["time"])]
    if newer:
        restic(first(), "copy", "--from-repo", *from_second(), *newer, *WAIT, env=env)
        here = newest(first())
    missing = [f"{h}/{t}" for (h, t), s in here.items() if (h, t) not in there or there[h, t]["tree"] != s["tree"]]
    if missing:
        raise SystemExit(f"the second copy lacks: {', '.join(sorted(missing))}")
    print(f"second copy: complete, {len(here)} items")


def moment(text):
    return datetime.datetime.fromisoformat(text)


def status():
    """What the store holds decides, not what the last run says about itself."""
    asked = json.load(sys.stdin)
    only = [x for x in asked.get("only", "").split(",") if x]
    now, have = datetime.datetime.now(datetime.UTC), newest(first())
    there, trouble = None, (asked.get("copy_error") or "").strip()
    if COPY and not trouble:
        try:
            there = newest(second())
        except SystemExit as e:
            trouble = str(e)
    rows, listed = [], set()
    for m in asked["machines"]:
        results = {r["item"]: r for r in m.get("results") or []}
        for item, settings in (m.get("items") or {}).items():
            if not settings or not settings.get("enabled", True):
                continue
            listed.add((m["machine"], item))
            if only and item not in only:
                continue
            # A machine that went away in the middle has no result for its last items: a failure, not silence
            run = results.get(item) or ({"state": "failed", "why": "no result: the machine went away during the backup"} if asked.get("ran") else {})
            limit = float(settings.get("max_age_days") or m.get("max_age_days") or 2)
            rows.append(judge((m["machine"], item), have.get((m["machine"], item)), there, run, limit, now))
    unknown = sorted(set(only) - {i for _, i in listed})
    bad = [r for r in rows if r["state"] in ("failed", "never saved", "too old")]
    behind = [r for r in rows if r["second_copy"] is False and r["snapshot"]]
    lines = []
    for r in rows:
        age = "-" if r["age_days"] is None else f"{r['age_days']:.1f} d"
        copies = "" if not r["snapshot"] else "1 copy" if r["second_copy"] is None else "2 copies" if r["second_copy"] else "NOT in the second copy"
        lines.append(f"{r['state']:<11} {r['machine'] + '/' + r['item']:<32} {age:>7}  {copies}".rstrip())
        lines += [f"  because: {' '.join(r['why'].split())}"] if r["why"] else []
    troubles = ([f"second copy: {trouble}"] if trouble else []) + ([f"retention: {asked['prune_error'].strip()}"] if asked.get("prune_error") else [])
    troubles += [f"no such item: {', '.join(unknown)}"] if unknown else []
    troubles += ["nothing is listed to be saved"] if not rows else []
    gone = sorted(f"{h}/{i}" for h, i in have if (h, i) not in listed) if asked.get("everything") else []
    lines += troubles + ([f"in the store, but not listed here: {', '.join(gone)}"] if gone else [])
    message = [f"{r['machine']}/{r['item']}: {r['state']}{', ' + r['why'] if r['why'] else ''}"[:200] for r in bad]
    message += [f"{len(behind)} newest backups are not in the second copy"] if behind and not trouble else []
    print(json.dumps({"ok": not (bad or behind or troubles), "rows": rows, "lines": lines, "message": "\n".join(message + troubles)[:1500], "gone": gone,
                      "title": f"Backup: {len(bad)} of {len(rows)} need attention" if bad else "Backup: needs attention", "time": now.isoformat(timespec="seconds")}))


def judge(key, snap, there, run, limit, now):
    days = (now - moment(snap["time"])).total_seconds() / 86400 if snap else None
    state, why = "saved", ""
    if run.get("state") == "failed":
        state, why = "failed", run.get("why", "")
    elif not snap:
        state, why = "never saved", run.get("why", "")
    elif days > limit:
        state, why = "too old", run.get("why", "") or f"allowed: {limit:g} days"
    elif run.get("state") == "off":
        state, why = "off", ""
    return {"machine": key[0], "item": key[1], "state": state, "why": why, "age_days": None if days is None else round(days, 2), "snapshot": snap["short_id"] if snap else None,
            "second_copy": None if there is None else bool(snap) and key in there and there[key]["tree"] == snap["tree"]}


def check():
    for name, repo in [("store", first())] + ([("second copy", second())] if COPY else []):
        restic(repo, "check", "--read-data", *(WAIT if repo == first() else ["--no-lock"]))
        print(f"{name}: every byte read back, no error")


def unpack(stream, folder):
    """Owners, modes and links as they were. Nothing lands outside of the folder: links come last, so no file is written through one."""
    links, count = [], 0
    with tarfile.open(fileobj=stream, mode="r|") as tar:
        for m in tar:
            if m.name.startswith("/") or ".." in m.name.split("/"):
                raise tarfile.TarError(f"{m.name} would land outside of the folder")
            if m.issym():
                links.append(m)
            else:
                tar.extract(m, folder, numeric_owner=True, filter="fully_trusted")
            count += 1
        for m in links:
            tar.extract(m, folder, numeric_owner=True, filter="fully_trusted")
    return count


def get(machine, item, folder, snapshot="latest"):
    os.makedirs(folder, exist_ok=True)
    if os.listdir(folder):
        raise SystemExit(f"{folder} is not empty: nothing was unpacked")
    errors = []
    places = ([("store", first())] if os.environ.get("BACKUP_FROM") != "copy" else []) + ([("second copy", second())] if COPY else [])
    choices = []
    for name, repo in places:
        try:
            found = [s for s in snapshots(repo, "--host", machine, "--tag", item) if snapshot == "latest" or s["id"].startswith(snapshot)]
        except SystemExit as e:
            errors.append(f"{name}: {e}")
            continue
        if found:
            choices.append((name, repo, max(found, key=lambda x: moment(x["time"]))))
        else:
            errors.append(f"{name}: has no {machine}/{item}" + ("" if snapshot == "latest" else f" {snapshot}"))
    # The second copy only if its backup is newer: another computer made it
    for name, repo, s in sorted(choices, key=lambda c: moment(c[2]["time"]), reverse=True):
        kept = os.path.join(folder, f"{item}.tar")  # as it was saved: it keeps the owners, also where a folder cannot (Docker on a Mac)
        why = ""
        try:
            with open(kept, "wb") as out:
                p = subprocess.run(["restic", *repo, "dump", "--no-lock", s["id"], f"/{machine}/{item}.tar"], stdout=out, stderr=subprocess.PIPE, check=False)
            said = p.stderr.decode().strip()[-300:]
            if p.returncode == 0:
                with open(kept, "rb") as f:
                    count = unpack(f, folder)
            else:
                why = said or "restic failed"
        except (tarfile.TarError, OSError) as e:
            why = said = str(e)
        if not why:
            print(f"{machine}/{item} of {s['time'][:16].replace('T', ' ')} UTC from the {name}: {count} files and folders in {folder}, and {item}.tar with their owners")
            return
        raise SystemExit(f"{name}: {said or why}. What is in {folder} is NOT complete." + (" Try the second copy: FROM=copy" if name == "store" and COPY else ""))
    raise SystemExit("; ".join(errors))


if __name__ == "__main__":
    commands = {f.__name__: f for f in (ready, put, copy, prune, status, check, get)}
    if len(sys.argv) < 2 or sys.argv[1] not in commands:
        raise SystemExit(__doc__)
    commands[sys.argv[1]](*sys.argv[2:])
