"""The program of the role pxe_standby, without a network boot: what it copies, what it refuses, when it takes over."""
import hashlib
import http.server
import json
import threading
from functools import partial
from importlib.machinery import SourceFileLoader
from pathlib import Path

import pytest

p = SourceFileLoader("standby", "/src/ansible/collection/roles/pxe_standby/files/homelab-pxe-standby").load_module()


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a):
        pass


@pytest.fixture
def s(tmp_path):
    for d in ("main", "here"):
        (tmp_path / d).mkdir()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), partial(Quiet, directory=tmp_path / "main"))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    yield {"primary": f"http://127.0.0.1:{server.server_port}", "http_dir": str(tmp_path / "here"), "tftp_dir": str(tmp_path / "here"),
           "state": str(tmp_path / "files.json"), "misses": 3, "timeout": 1, "main": tmp_path / "main"}
    server.shutdown()


def entry(s, name, text="x" * 100, mtime=1):
    f = s["main"] / name
    f.parent.mkdir(exist_ok=True)
    f.write_text(text)
    return {"path": name, "size": len(text), "mtime": mtime, "sha256": hashlib.sha256(text.encode()).hexdigest()}


def test_copies_once_then_only_what_changed(s, capsys):
    files = [entry(s, "a/one"), entry(s, "two")]
    assert p.plan(s, files) == ["a/one", "two"]
    p.copy(s, files)
    assert p.plan(s, files) == [] and p.problems(s, read=True) == []
    files[1] = entry(s, "two", "y" * 100, mtime=2)
    capsys.readouterr()
    p.copy(s, files)
    assert capsys.readouterr().out == "copied two\n"


def test_what_the_main_server_dropped_goes_but_the_menu_stays(s):
    p.copy(s, [entry(s, "a"), entry(s, "b")])
    here = Path(s["http_dir"])
    (here / "boot.ipxe").write_text("menu")
    p.copy(s, [entry(s, "a")])
    assert sorted(f.name for f in here.iterdir()) == ["a", "boot.ipxe"] and list(json.loads(Path(s["state"]).read_text())) == ["a"]


def test_a_wrong_file_is_refused_and_the_old_one_stays(s):
    p.copy(s, [entry(s, "a", "old")])
    new = entry(s, "a", "new", mtime=2)
    (s["main"] / "a").write_text("bad")
    with pytest.raises(SystemExit, match="checksum"):
        p.copy(s, [new])
    assert [f.name for f in Path(s["http_dir"]).iterdir()] == ["a"] and (Path(s["http_dir"]) / "a").read_text() == "old"
    assert p.plan(s, [new]) == ["a"]


@pytest.mark.parametrize("name", ["../x", "/etc/passwd", "a/../../x", ""])
def test_a_path_outside_is_refused(s, name):
    with pytest.raises(SystemExit, match="refused"):
        p.plan(s, [{"path": name, "size": 1, "mtime": 1}])


def test_no_room(s, monkeypatch):
    monkeypatch.setattr(p.shutil, "disk_usage", lambda _: type("U", (), {"free": 1 << 20}))
    with pytest.raises(SystemExit, match="not enough room"):
        p.copy(s, [entry(s, "a")])


def test_damage_is_found(s):
    p.copy(s, [entry(s, "a"), entry(s, "b"), entry(s, "c")])
    here = Path(s["http_dir"])
    (here / "a").write_text("z" * 100)
    (here / "b").write_text("short")
    (here / "c").unlink()
    assert p.problems(s) == ["b: missing or cut short", "c: missing or cut short"]
    assert p.problems(s, read=True)[0] == "a: damaged"


def test_takes_over_late_and_steps_back_at_once(s):
    missed, active, did = 0, False, []
    for answers in (True, False, False, True, False, False, False, False, True, True):
        missed, verb = p.step(s, missed, answers, active)
        active = {"start": True, "stop": False, None: active}[verb]
        did.append(verb)
    assert did == [None] * 6 + ["start", None, "stop", None]


def test_a_menu_that_is_something_else_is_no_answer(s):
    (s["main"] / "boot.ipxe").write_text("<html>")
    assert not p.menu_answers(s)
    (s["main"] / "boot.ipxe").write_text("#!ipxe\n")
    assert p.menu_answers(s)
