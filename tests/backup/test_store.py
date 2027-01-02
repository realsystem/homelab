"""The store against real restic, and a second copy behind the same append-only rclone that the other machine runs."""
import hashlib
import io
import json
import os
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
STORE = next(p for p in (HERE / "store.py", HERE / "../../ansible/collection/roles/backup/files/store.py") if p.exists())


class Store:
    def __init__(self, tmp):
        self.tmp, self.first, self.second = tmp, tmp / "first", tmp / "second"
        self.first.mkdir()
        self.second.mkdir()
        (tmp / "remote").write_text(f"#!/bin/sh\nfor a; do :; done; [ \"$a\" = space ] && exec cat {tmp}/space\nexec rclone serve restic --stdio --append-only --config /dev/null {self.second}\n")
        (tmp / "remote").chmod(0o755)
        (tmp / "space").write_text("free=50000000000\nused=1000\n")
        self.env = {**os.environ, "BACKUP_STORE": str(self.first), "RESTIC_PASSWORD": "made-up-password", "RESTIC_CACHE_DIR": str(tmp / "cache"),
                    "BACKUP_COPY": json.dumps([str(tmp / "remote"), "-o", "ProxyCommand=x y"])}

    def run(self, *args, stdin="", ok=True, **env):
        r = subprocess.run([sys.executable, str(STORE), *map(str, args)], env={**self.env, **env}, input=stdin, capture_output=True, text=True, timeout=60)
        assert (r.returncode == 0) == ok, r.stdout + r.stderr
        return r.stdout + r.stderr

    def tar(self, text, extra=()):
        path = self.tmp / "item.tar"
        with tarfile.open(path, "w") as t:
            for name, body, kind in [("etc", None, "dir"), ("etc/app.conf", text, "file"), ("etc/link", "app.conf", "link"), *extra]:
                m = tarfile.TarInfo(name)
                m.uid = m.gid = 1234
                m.mode = 0o4750 if kind != "dir" else 0o700
                if kind == "dir":
                    m.type = tarfile.DIRTYPE
                elif kind == "link":
                    m.type, m.linkname = tarfile.SYMTYPE, body
                else:
                    m.size = len(body)
                t.addfile(m, io.BytesIO(body.encode()) if kind == "file" else None)
        return path, hashlib.sha256(path.read_bytes()).hexdigest()

    def put(self, text, machine="cam", item="system"):
        return json.loads(self.run("put", machine, item, *self.tar(text)))["snapshot"]

    def status(self, expected, results=(), **more):
        machines = {}
        for m, i, days in expected:
            machines.setdefault(m, {"machine": m, "items": {}, "results": [r for r in results if r["machine"] == m]})["items"][i] = {"max_age_days": days}
        return json.loads(self.run("status", stdin=json.dumps({"machines": list(machines.values()), **more})))


@pytest.fixture
def s(tmp_path):
    store = Store(tmp_path)
    store.run("ready")
    return store


def test_there_and_back(s, tmp_path):
    old = s.put("one")
    s.put("two")
    s.run("ready")  # a second time changes nothing
    s.run("get", "cam", "system", tmp_path / "out")
    f = tmp_path / "out/etc/app.conf"
    assert f.read_text() == "two" and os.readlink(tmp_path / "out/etc/link") == "app.conf"
    assert (f.stat().st_uid, oct(f.stat().st_mode)[-4:]) == (1234, "4750")
    with tarfile.open(tmp_path / "out/system.tar") as kept:   # for a computer whose folders do not keep owners
        assert kept.getmember("etc/app.conf").uid == 1234
    s.run("get", "cam", "system", tmp_path / "old", old)
    assert (tmp_path / "old/etc/app.conf").read_text() == "one"
    assert "is not empty" in s.run("get", "cam", "system", tmp_path / "out", ok=False)
    assert "has no cam/nothing" in s.run("get", "cam", "nothing", tmp_path / "no", ok=False)


def test_refusals(s, tmp_path):
    path, _ = s.tar("x")
    assert "damaged on the way" in s.run("put", "cam", "system", path, "0" * 64, ok=False)
    assert "does not open it" in s.run("ready", ok=False, RESTIC_PASSWORD="wrong-password")
    (tmp_path / "other").mkdir()
    (tmp_path / "other/photo.jpg").write_text("x")
    assert "not empty" in s.run("ready", ok=False, BACKUP_STORE=str(tmp_path / "other")) and os.listdir(tmp_path / "other") == ["photo.jpg"]
    assert s.status([("cam", "system", 2)])["rows"][0]["state"] == "never saved"


@pytest.mark.parametrize("name, kind", [("../evil", "file"), ("/evil", "file")])
def test_nothing_lands_outside(s, tmp_path, name, kind):
    path, sha = s.tar("x", [(name, "bad", kind)])
    s.run("put", "cam", "system", path, sha)
    assert "outside of the folder" in s.run("get", "cam", "system", tmp_path / "out", ok=False)
    assert not (tmp_path / "evil").exists()


def test_no_writing_through_a_link(s, tmp_path):
    (tmp_path / "victim").mkdir()
    path, sha = s.tar("x", [("way", str(tmp_path / "victim"), "link"), ("way/evil", "bad", "file")])
    s.run("put", "cam", "system", path, sha)
    subprocess.run([sys.executable, str(STORE), "get", "cam", "system", str(tmp_path / "out")], env=s.env, capture_output=True, check=False)
    assert os.listdir(tmp_path / "victim") == []


@pytest.mark.parametrize("args", [["--tag", "system", "--unsafe-allow-remove-all", "--prune"], ["latest"]], ids=["all", "one"])
def test_second_copy_cannot_be_deleted(s, tmp_path, args):   # restic retries for half a minute
    s.put("one")
    assert "complete, 1 items" in s.run("copy")
    repo = ["restic", "-r", "rclone:copy", "-o", f"rclone.program={tmp_path}/remote", "-o", "rclone.args=x"]
    subprocess.run([*repo, "forget", *args], env=s.env, capture_output=True, text=True, timeout=60, check=False)
    shutil.rmtree(tmp_path / "cache", ignore_errors=True)
    assert s.status([("cam", "system", 2)])["rows"][0]["second_copy"] is True
    assert "second copy: every byte" in s.run("check")


def test_first_store_is_gone(s, tmp_path):
    s.put("one")
    s.run("copy")
    shutil.rmtree(s.first)
    s.first.mkdir()
    assert "from the second copy" in s.run("get", "cam", "system", tmp_path / "out")
    s.run("ready")   # a new one starts, and the old copy stays and goes on
    s.put("two")
    s.run("copy")
    s.run("get", "cam", "system", tmp_path / "new", BACKUP_FROM="copy")
    assert (tmp_path / "new/etc/app.conf").read_text() == "two"


def test_damage_is_found(s, tmp_path):
    s.put("x" * 5000 + os.urandom(20000).hex())
    s.run("copy")
    pack = max((p for p in (s.first / "data").rglob("*") if p.is_file()), key=lambda p: p.stat().st_size)
    pack.chmod(0o600)
    data = bytearray(pack.read_bytes())
    data[len(data) // 2:len(data) // 2 + 64] = bytes(64)
    pack.write_bytes(data)
    shutil.rmtree(tmp_path / "cache", ignore_errors=True)
    s.run("check", ok=False)
    said = s.run("get", "cam", "system", tmp_path / "out", ok=False)
    assert "NOT complete" in said and "FROM=copy" in said
    s.run("get", "cam", "system", tmp_path / "good", BACKUP_FROM="copy")
    assert (tmp_path / "good/etc/app.conf").read_text().startswith("xxxx")


def test_second_copy_out_of_reach(s):
    s.put("one")
    (s.tmp / "remote").write_text("#!/bin/sh\necho no route to host >&2; exit 255\n")
    assert "second copy" in s.run("copy", ok=False)
    r = s.status([("cam", "system", 2)])
    assert not r["ok"] and "no route to host" in r["message"] and r["rows"][0]["state"] == "saved"


def test_judgement(s):
    s.put("one")
    s.put("one", item="apps")
    s.run("copy")
    s.put("newer", item="apps")
    expected = [("cam", "system", 2), ("cam", "apps", 2), ("pi", "system", 2), ("nas", "x", 2)]
    r = s.status(expected, [{"machine": "pi", "item": "system", "state": "off", "why": ""}, {"machine": "nas", "item": "x", "state": "failed", "why": "no login"}])
    by = {(x["machine"], x["item"]): x for x in r["rows"]}
    assert by["cam", "system"]["state"] == "saved" and by["cam", "system"]["second_copy"] is True
    assert by["cam", "apps"]["second_copy"] is False                       # the newest is not there yet
    assert by["pi", "system"]["state"] == "never saved"                     # off is no excuse if there is nothing
    assert by["nas", "x"]["why"] == "no login" and not r["ok"]
    r = s.status([("cam", "system", 1e-9), ("cam", "apps", 2)], [{"machine": "cam", "item": "apps", "state": "off"}])
    assert [x["state"] for x in r["rows"]] == ["too old", "off"]
    assert s.status([("cam", "system", 2)], everything=True)["gone"] == ["cam/apps"]


def test_silence_is_a_failure(s):
    s.put("one")
    s.run("copy")
    assert s.status([("cam", "system", 2)])["ok"]
    r = s.status([("cam", "system", 2)], ran=True)                          # no result at all: the machine went away
    assert r["rows"][0]["state"] == "failed" and "went away" in r["message"] and "need attention" in r["title"]
    assert "no such item: typo" in s.status([("cam", "system", 2)], only="typo")["message"]
    assert not s.status([])["ok"]


def test_retention(s):
    for n in range(4):
        s.put(f"n{n}")
    s.put("other", item="apps")
    s.run("prune", BACKUP_KEEP="--keep-last 2")
    r = subprocess.run(["restic", "-r", str(s.first), "snapshots", "--json"], env=s.env, capture_output=True, text=True, check=True)
    assert sorted(x["tags"][0] for x in json.loads(r.stdout)) == ["apps", "system", "system"]


def test_two_computers_share_the_second_copy(s, tmp_path):
    """One has saved everything; the other starts from nothing, and some machines are off by then."""
    s.put("one")
    s.put("old", "nas")
    s.run("copy")
    other = {"BACKUP_STORE": str(tmp_path / "other"), "RESTIC_CACHE_DIR": str(tmp_path / "cache2")}
    (tmp_path / "other").mkdir()
    chunks = lambda store: json.loads(subprocess.run(["restic", "-r", store, "cat", "config"], env=s.env, capture_output=True, text=True, check=True).stdout)["chunker_polynomial"]  # noqa: E731
    s.run("ready", **other)
    assert chunks(str(tmp_path / "other")) == chunks(str(s.first))
    s.run("put", "cam", "system", *s.tar("two"), **other)
    assert "complete, 2 items" in s.run("copy", **other)          # nas came from the first computer
    for _ in range(2):                                            # and back; a second time brings nothing new
        s.run("copy")
        s.run("copy", **other)
    count = len(json.loads(subprocess.run(["restic", "-r", str(s.second), "snapshots", "--json"], env=s.env, capture_output=True, text=True, check=True).stdout))
    assert count == 3
    assert {r["second_copy"] for r in s.status([("cam", "system", 2), ("nas", "system", 2)])["rows"]} == {True}
    s.run("get", "cam", "system", tmp_path / "out")
    assert (tmp_path / "out/etc/app.conf").read_text() == "two"


def test_restore_takes_the_newest_of_both(s, tmp_path):
    s.put("one")
    s.run("copy")
    (tmp_path / "other").mkdir()
    other = {"BACKUP_STORE": str(tmp_path / "other"), "RESTIC_CACHE_DIR": str(tmp_path / "cache2")}
    s.run("ready", **other)
    s.run("put", "cam", "system", *s.tar("two"), **other)
    s.run("copy", **other)
    assert "from the second copy" in s.run("get", "cam", "system", tmp_path / "out")
    assert (tmp_path / "out/etc/app.conf").read_text() == "two"


def test_sizes_are_tracked(s):
    s.put("x" * 400_000)
    s.run("copy")
    r = s.status([("cam", "system", 2)])
    row = r["rows"][0]
    assert row["bytes"] > 400_000 and row["bytes_before"] is None and r["ok"]
    assert "second copy: 1 kB used, 50.0 GB free" in "\n".join(r["lines"]) and r["space"]["this computer"]["used"] > 0
    s.put("x" * 500_000)
    s.run("copy")
    text = "\n".join(s.status([("cam", "system", 2)])["lines"])
    assert "+102 kB" in text or "+100 kB" in text, text
    assert "look at it" not in text
    s.put("x")                                                     # most of it is gone: saved, but the owner is told
    s.run("copy")
    r = s.status([("cam", "system", 2)])
    assert r["ok"] and "less than half" in "\n".join(r["lines"])


def test_room_is_checked_before_saving(s, tmp_path):
    path, sha = s.tar("x" * 300_000)
    s.run("room", 300_000)
    for env in ({"BACKUP_HOST_FREE": "200000"}, {"BACKUP_HOST_FREE": "3000000", "BACKUP_MIN_FREE_MB": "3"}):   # a virtual disk says more than there is
        assert "not enough room for the store" in s.run("room", 300_000, ok=False, **env)
        assert "not enough room for the store" in s.run("put", "cam", "system", path, sha, ok=False, **env)
    assert s.status([("cam", "system", 2)])["rows"][0]["state"] == "never saved"


def test_second_copy_without_room(s):
    s.put(os.urandom(200_000).hex())
    (s.tmp / "space").write_text("free=100000\nused=7\n")
    assert "not enough room for the second copy: 100 kB free" in s.run("copy", ok=False)
    (s.tmp / "space").write_text("free=900000\nused=7\n")
    s.run("copy")
    (s.tmp / "space").write_text("free=100000\nused=7\n")
    s.run("copy")                                                  # nothing new to send: no room is needed
    (s.tmp / "space").write_bytes(b"\x00\x00\x1e\x04\x00\x00\x00\x00\x00\x00\x05\x00\x10\x00\x00\x00\x03\x00\x00\x00\xfa\x00\x06")   # an older version: HTTP/2
    s.put("more")
    s.run("copy")
    r = s.status([("cam", "system", 2)])                           # prepared by an older version
    assert r["ok"] and "does not say how much room" in "\n".join(r["lines"])


def test_little_room_left_needs_attention(s):
    s.put("one")
    s.run("copy")
    (s.tmp / "space").write_text("free=5000000\nused=7\n")
    s.env["BACKUP_MIN_FREE_MB"] = "10"
    r = s.status([("cam", "system", 2)])
    assert not r["ok"] and "second copy: only 5.0 MB free" in r["message"]
