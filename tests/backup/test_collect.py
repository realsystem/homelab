"""The collector, run as the role runs it: the program and its settings on standard input."""
import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import threading
import time
from pathlib import Path

import pytest

HERE = Path(__file__).resolve().parent
COLLECT = next(p for p in (HERE / "collect.py", HERE / "../../ansible/collection/roles/backup/files/collect.py") if p.exists())


def collect(tmp, **spec):
    spec = {"name": "x", "workdir": str(tmp / "work"), **spec}
    text = COLLECT.read_text() + f"\nmain(json.loads({json.dumps(json.dumps(spec))}))\n"
    r = subprocess.run([sys.executable, "-"], input=text, capture_output=True, text=True, timeout=120)
    assert r.returncode == 0, r.stderr
    return json.loads(r.stdout)


def names(answer):
    with tarfile.open(answer["file"]) as t:
        return {m.name for m in t}


def read(answer, name):
    with tarfile.open(answer["file"]) as t:
        return t.extractfile(str(name).lstrip("/")).read()


@pytest.fixture
def src(tmp_path):
    d = tmp_path / "src"
    (d / "sub").mkdir(parents=True)
    (d / "a.conf").write_text("one")
    (d / "empty").write_text("")
    (d / "sub/b.log").write_text("log")
    (d / "sub/secret-admin.key").write_text("KEY")
    (d / "link").symlink_to("a.conf")
    (d / "broken").symlink_to("/nowhere")
    (d / ".hidden").write_text("h")
    os.chmod(d / "a.conf", 0o640)
    os.link(d / "a.conf", d / "hard")
    return d


def test_files(tmp_path, src):
    a = collect(tmp_path, paths=[str(src)], exclude=["*.log"], never=["*admin*.key"], commands={"facts/id.txt": "id -u"}, required=[f"{src}/a.conf", "facts/id.txt"])
    assert a["ok"], a
    n = names(a)
    assert {f"{src}/a.conf"[1:], f"{src}/link"[1:], f"{src}/broken"[1:], f"{src}/.hidden"[1:], "facts/id.txt"} <= n
    assert not any("b.log" in x or "admin" in x for x in n) and a["left_out"] == [f"{src}/sub/secret-admin.key"]
    assert read(a, src / "hard") == b"one"                       # hard links: each one whole
    assert hashlib.sha256(Path(a["file"]).read_bytes()).hexdigest() == a["sha256"]
    with tarfile.open(a["file"]) as t:
        assert t.getmember(f"{src}/a.conf"[1:]).mode == 0o640
    assert oct(os.stat(a["file"]).st_mode)[-3:] == "600" and os.listdir(tmp_path / "work") == [os.path.basename(a["file"])]


@pytest.mark.parametrize("spec, why", [
    ({"required": ["/nowhere/x"]}, "/nowhere/x is missing or empty"),
    ({"required": ["SRC/empty"]}, "missing or empty"),
    ({"contains": {"SRC/a.conf": "^two"}}, "does not contain what it must"),
    ({"commands": {"x": "echo no-such-thing >&2; exit 4"}}, "ended with 4: no-such-thing"),
    ({"prepare": "exit 3"}, "ended with 3"),
    ({"timeout": 1, "commands": {"x": "sleep 20"}}, "not finish"),
    ({"prepare": "dd if=/dev/zero of=$OUT/x bs=1M count=1 status=none; exit 1"}, "ended with 1"),
])
def test_refused_and_nothing_left(tmp_path, src, spec, why):
    spec = json.loads(json.dumps(spec).replace("SRC", str(src)))
    a = collect(tmp_path, paths=[str(src)], **spec)
    assert not a["ok"] and why in a["error"], a
    assert os.listdir(tmp_path / "work") == []


def test_mistakes_in_the_list(tmp_path, src):
    assert "unknown setting: path, requierd" in collect(tmp_path, path=[str(src)], requierd=["x"])["error"]
    assert "nothing was found" in collect(tmp_path, paths=["/no/such/folder"])["error"]


def test_big_file_that_grows(tmp_path, src):
    big, stop = src / "big", threading.Event()
    big.write_bytes(b"x" * (40 << 20))

    def grow():
        with open(big, "ab") as f:
            while not stop.is_set():
                f.write(b"y" * 65536)
    t = threading.Thread(target=grow)
    t.start()
    try:
        a = collect(tmp_path, paths=[str(src)])
    finally:
        stop.set()
        t.join()
    assert a["ok"] and len(read(a, big)) >= 40 << 20


@pytest.mark.parametrize("journal", ["WAL", "DELETE"])
def test_database_in_use(tmp_path, src, journal):
    """Two tables that always change together: a copy of the plain files would sometimes show one without the other."""
    path, stop = src / "app.db", threading.Event()
    db = sqlite3.connect(path, check_same_thread=False, timeout=30)
    db.execute(f"PRAGMA journal_mode={journal}")
    db.executescript("CREATE TABLE a(n); CREATE TABLE b(n); INSERT INTO a VALUES(0); INSERT INTO b VALUES(0);")

    def write():
        n = 0
        while not stop.is_set():
            n += 1
            with db:
                db.execute("INSERT INTO a VALUES(?)", (n,))
                db.execute("INSERT INTO b VALUES(?)", (n,))
            time.sleep(0.0005)
    t = threading.Thread(target=write)
    t.start()
    try:
        time.sleep(0.2)
        for _ in range(4):
            a = collect(tmp_path, paths=[str(src)], required=[str(path)])
            assert a["ok"] and a["databases"] == 1, a
            out = tmp_path / "copy.db"
            out.write_bytes(read(a, path))
            c = sqlite3.connect(out)
            assert c.execute("PRAGMA integrity_check").fetchone()[0] == "ok"
            x, y = (c.execute(f"SELECT max(n), count(*) FROM {t_}").fetchone() for t_ in "ab")
            c.close()
            assert x == y and x[0] > 0
            assert not any(n.endswith(("-wal", "-shm", "-journal")) for n in names(a))
    finally:
        stop.set()
        t.join()


def test_database_at_rest_gets_no_new_files(tmp_path, src):
    db = sqlite3.connect(src / "q.db")
    db.execute("PRAGMA journal_mode=WAL")
    db.executescript("CREATE TABLE a(n); INSERT INTO a VALUES(7);")
    db.close()
    before = sorted(os.listdir(src))
    a = collect(tmp_path, paths=[str(src)])
    assert a["ok"] and sorted(os.listdir(src)) == before


def test_database_after_a_crash(tmp_path, src):
    """Only the -wal file is left. What it holds must be in the copy, and the original must stay as it is."""
    db = sqlite3.connect(tmp_path / "live.db")
    db.execute("PRAGMA journal_mode=WAL")
    db.executescript("CREATE TABLE a(n); INSERT INTO a VALUES(7);")
    for s in ("", "-wal"):
        (src / f"c.db{s}").write_bytes((tmp_path / f"live.db{s}").read_bytes())
    db.close()
    before = sorted(os.listdir(src))
    a = collect(tmp_path, paths=[str(src)])
    (tmp_path / "copy.db").write_bytes(read(a, src / "c.db"))
    assert sqlite3.connect(tmp_path / "copy.db").execute("SELECT n FROM a").fetchall() == [(7,)] and sorted(os.listdir(src)) == before


def test_damaged_database(tmp_path, src):
    db = sqlite3.connect(src / "bad.db")
    db.execute("CREATE TABLE a(n)")
    db.executemany("INSERT INTO a VALUES(?)", [("x" * 500,)] * 2000)
    db.commit()
    db.close()
    with open(src / "bad.db", "r+b") as f:
        f.seek(40000)
        f.write(b"\xff" * 30000)
    a = collect(tmp_path, paths=[str(src)])
    assert not a["ok"] and "damaged" in a["error"]


def test_a_deploy_is_running(tmp_path, src):
    (tmp_path / "lock").write_text("mac\n")
    a = collect(tmp_path, paths=[str(src)], lock_file=str(tmp_path / "lock"), lock_seconds=100)
    assert not a["ok"] and "mac is deploying" in a["error"]
    os.utime(tmp_path / "lock", (1, 1))
    assert collect(tmp_path, paths=[str(src)], lock_file=str(tmp_path / "lock"), lock_seconds=100)["ok"]


# --- switches and SNMP

DELL = {"enter": ["enable"], "commands": {"running-config.txt": "show running-config", "version.txt": "show version"}, "leave": ["disable"]}
SWITCH_LOGIN, WRONG_LOGIN = "made-up-switch-password", "wrong-password"   # of fake_devices.py
HP = {"host": "127.0.0.1", "port": 2323, "password": SWITCH_LOGIN, "enter": ["no page"], "commands": {"running-config.txt": "show running-config"}}


@pytest.fixture
def devices(tmp_path, request):
    fake = HERE / "fake_devices.py"
    env = {**os.environ, "PYTHONPATH": str(COLLECT.parent)}
    p = subprocess.Popen([sys.executable, str(fake), str(tmp_path), *getattr(request, "param", [])], stdout=subprocess.PIPE, env=env)
    p.stdout.readline()
    time.sleep(0.5)
    yield tmp_path
    p.kill()
    p.wait()


RUN = "".join(["spanning-tree priority 4096\n", "hostname made-up\n", *[f"interface gigabitethernet1/0/{n}\n  description port-{n}\n" for n in range(1, 60)],
               "snmp-server community made-up-rw rw\n", "! end\n"])


def whole(text):
    return text == RUN  # to the last blank: what a switch wipes a page notice with must not stay


@pytest.mark.xdist_group("devices")
@pytest.mark.parametrize("devices", [[], ["slow"]], indirect=True)
def test_switches(devices):
    a = collect(devices, cli={**DELL, "serial": f"{devices}/serial"}, required=["running-config.txt", "version.txt"])
    assert a["ok"], a
    assert whole(read(a, "running-config.txt").decode()), read(a, "running-config.txt").decode()
    assert read(a, "version.txt") == b"SW version 1.2.3\n" and (devices / "left").read_text() == "disable"
    b = collect(devices, cli=HP)
    assert b["ok"] and whole(read(b, "running-config.txt").decode()), b


@pytest.mark.xdist_group("devices")
@pytest.mark.parametrize("devices", [["cut"]], indirect=True)
def test_switch_stops_in_the_middle(devices):
    a = collect(devices, cli=HP)
    assert not a["ok"] and ("closed" in a["error"] or "no prompt" in a["error"])
    a = collect(devices, cli={**DELL, "serial": f"{devices}/serial", "limit": 4})
    assert not a["ok"] and "no prompt after 4 seconds" in a["error"]


@pytest.mark.xdist_group("devices")
@pytest.mark.parametrize("devices", [["busy"]], indirect=True)
def test_somebody_is_at_the_console(devices):
    a = collect(devices, cli={**DELL, "serial": f"{devices}/serial"})
    assert not a["ok"] and "in use by another program" in a["error"]


@pytest.mark.xdist_group("devices")
def test_switch_refusals(devices):
    a = collect(devices, cli={**HP, "password": WRONG_LOGIN})
    assert not a["ok"] and WRONG_LOGIN not in json.dumps(a)
    a = collect(devices, cli={k: v for k, v in HP.items() if k != "password"})
    assert not a["ok"] and "asks for a login" in a["error"]
    a = collect(devices, cli={**HP, "commands": {"x": "show nothing"}})
    assert not a["ok"] and "was refused" in a["error"]
    for bad in ("configure", "reload", "write memory", "no spanning-tree", "erase startup-config", "show x\rreload"):
        a = collect(devices, cli={**HP, "commands": {"x": bad}})
        assert not a["ok"] and "only reads" in a["error"], bad


@pytest.mark.xdist_group("devices")
def test_snmp(devices):
    spec = {"host": "127.0.0.1", "port": 1161, "community": "made-up-community", "roots": ["1.3.6.1.2.1.1", "1.3.6.1.4.1.318"], "wait": 0.3}
    a = collect(devices, snmp=spec)
    assert a["ok"], a
    text = read(a, "snmp.txt").decode()
    assert text.count("Outlet") == 199 and "1.3.6.1.2.1.1.3.0 = 66051" in text and "1.3.6.1.2.1.2.1.0" not in text
    a = collect(devices, snmp={**spec, "community": "wrong-community"})
    assert not a["ok"] and "stopped answering" in a["error"] and "wrong-community" not in json.dumps(a)


def test_leftovers_of_a_run_that_was_cut_off_go_away(tmp_path, src):
    work = tmp_path / "work"
    (work / "work-old").mkdir(parents=True)
    for f in ("work-old/password", "item-old.tar", "item-in-use.tar"):
        (work / f).write_text("x")
    for f in ("work-old", "item-old.tar"):
        os.utime(work / f, (time.time() - 3700,) * 2)
    a = collect(tmp_path, paths=[str(src)], timeout="600")
    assert a["ok"], a
    assert {p.name for p in work.iterdir()} == {"item-in-use.tar", Path(a["file"]).name}


def test_a_switch_that_moves_the_cursor_around():
    """What an HP 2920 really sends: it goes on moving the cursor after the greeting and after the prompt."""
    import collect as c
    greeting = "\x1b[1;19r\x1b[1;1H\x1b[1;24r\x1b[19;1H\x1b[24;1HPress any key to continue\x1b[19;1H\x1b[?25h\x1b[24;27H"
    prompt = "\x1b[1;24r\x1b[24;1H\x1b[24;1H\x1b[2K\x1b[24;1H\x1b[?25h\x1b[24;1H\x1b[24;1Hswitch# \x1b[24;1H\x1b[24;9H\x1b[24;1H\x1b[?25h\x1b[24;9H"
    assert c.shown(greeting) == "Press any key to continue"
    assert c.shown(prompt) == "switch# " and c.shown(prompt + "show version") == "switch# show version"


def test_the_disk_of_the_machine_is_not_filled(tmp_path, src):
    free = shutil.disk_usage(tmp_path).free >> 20
    assert "not enough room on the machine" in collect(tmp_path, paths=[str(src)], min_free_mb=free + 10_000)["error"]
    with open(tmp_path / "huge", "wb") as f:       # a hole: takes no room itself
        f.truncate(shutil.disk_usage(tmp_path).free)
    answer = collect(tmp_path, paths=[str(tmp_path / "huge")], min_free_mb=1)
    assert "not enough room on the machine" in answer["error"] and os.listdir(tmp_path / "work") == []
    assert collect(tmp_path, paths=[str(src)], min_free_mb=1)["ok"]


def test_a_missing_community_is_named(tmp_path):
    assert "community is not set" in collect(tmp_path, snmp={"host": "192.0.2.1", "community": "", "roots": ["1.3.6.1.2.1.1"]})["error"]
