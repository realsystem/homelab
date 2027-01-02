"""Collects one backup item on the machine it belongs to and packs it into one tar file. Standard library only: sent over SSH, run by
python3 as root, leaves nothing behind but the file it names. The last line of this program's input is main(SPEC) as JSON.

Prints one JSON object: {"ok": true, "file": ..., "sha256": ..., ...} or {"ok": false, "error": ...}. Exit code 0 either way, because
Ansible hides the output of a failed task that holds a secret, and the reason must not get lost.

SPEC  name, workdir, owner (may read the result), timeout, never (patterns that are never copied), and any of
  paths      files, folders and patterns. A SQLite database is copied through SQLite, so that it is consistent while in use
  exclude    patterns, matched against the absolute path and every folder above it
  commands   {file name: shell command}: its output becomes the file
  prepare    shell command that puts files into $OUT
  cli        a switch: {serial or host, port, baud, user, password, enter, commands, leave, pager, error, prompt}
  snmp       {host, community, roots}: reference only, cannot be loaded back
  required   patterns that must be in the result, and not be empty
  contains   {pattern: regular expression} that a file must match
"""
import fcntl
import fnmatch
import glob
import hashlib
import io
import json
import os
import pwd
import re
import select
import shutil
import signal
import socket
import sqlite3
import stat
import subprocess
import tarfile
import tempfile
import termios
import time

KNOWN = {"name", "workdir", "owner", "timeout", "never", "paths", "exclude", "commands", "prepare", "cli", "snmp", "required", "contains", "lock_file",
         "lock_seconds", "enabled", "max_age_days", "min_free_mb"}
MAGIC = b"SQLite format 3\x00"


class Problem(Exception):
    """Expected: the text goes to the owner."""


def matches(path, patterns):
    """True if the path or a folder above it matches. Patterns are absolute, or a bare name such as *.log."""
    parts = path.rstrip("/").split("/")
    above = ["/".join(parts[:n]) for n in range(2, len(parts) + 1)]
    return any(fnmatch.fnmatchcase(p if "/" in pattern else p.rsplit("/", 1)[-1], pattern.rstrip("/")) for pattern in patterns for p in above)


def room(path, need, keep):
    """Collecting must not fill the disk of a machine that works."""
    free = shutil.disk_usage(path).free
    if free - need < keep:
        raise Problem(f"not enough room on the machine: {free >> 20} MB free in {path}, this needs {need >> 20} MB more, and {keep >> 20} MB must stay free")


# ---------------------------------------------------------------- databases

def is_sqlite(path):
    try:
        with open(path, "rb") as f:
            return f.read(16) == MAGIC
    except OSError:
        return False


def copy_sqlite(source, target):
    """A consistent copy that never creates a file next to the original: one that belongs to root would lock the program out."""
    for _ in range(5):
        before = os.stat(source)
        wal, shm = os.path.exists(source + "-wal"), os.path.exists(source + "-shm")
        with open(source, "rb") as f:
            wal_mode = f.read(20)[18:20] == b"\x02\x02"
        if wal_mode and not (wal and shm):
            # Nobody has it open. SQLite would create the missing files, so work on a copy
            shutil.copyfile(source, target)
            if wal:
                shutil.copyfile(source + "-wal", target + "-wal")
            after = os.stat(source)
            if (before.st_mtime_ns, before.st_size) != (after.st_mtime_ns, after.st_size) or os.path.exists(source + "-shm") != shm:
                for suffix in ("", "-wal"):
                    if os.path.exists(target + suffix):
                        os.unlink(target + suffix)
                continue
        else:
            src = sqlite3.connect(f"file:{glob_url(source)}?mode=ro", uri=True, timeout=30)
            dst = sqlite3.connect(target)
            try:
                src.backup(dst)
            finally:
                dst.close()
                src.close()
        break
    else:
        raise Problem(f"{source}: changes all the time, no consistent copy")
    db = sqlite3.connect(target)
    try:
        db.execute("PRAGMA journal_mode=DELETE").fetchall()
        result = db.execute("PRAGMA integrity_check(1)").fetchone()[0]
    except sqlite3.DatabaseError as e:
        raise Problem(f"{source}: damaged: {e}") from None
    finally:
        db.close()
    if result != "ok":
        raise Problem(f"{source}: damaged: {result[:200]}")


def glob_url(path):
    return path.replace("%", "%25").replace("?", "%3f").replace("#", "%23")


# ---------------------------------------------------------------- files

class Archive:
    def __init__(self, path, work, never, keep=0):
        self.tar = tarfile.open(path, "w", format=tarfile.PAX_FORMAT)  # noqa: SIM115
        self.work, self.never, self.keep = work, never, keep
        self.names, self.skipped, self.databases, self.sizes = set(), [], [], {}

    def add(self, source, name, info_from=None):
        """One file, folder or link. The size in the header is the size of what follows, even if the file grows meanwhile."""
        if name in self.names:
            return
        info = self.tar.gettarinfo(info_from or source, arcname=name)
        if info is None:  # a socket
            return
        info.type = tarfile.REGTYPE if info.islnk() else info.type  # hard links: each one whole
        info.linkname = info.linkname if info.issym() else ""
        if info.isreg():
            with open(source, "rb") as f:
                limit = os.fstat(f.fileno()).st_size
                room(self.work, limit * (1 if limit <= 1 << 24 else 2), self.keep)  # a large one is there twice for a moment
                if limit <= 1 << 24:
                    data = f.read(1 << 24)  # some file systems report sizes that are not true
                    info.size = len(data)
                    self.tar.addfile(info, io.BytesIO(data))
                else:
                    copy = os.path.join(self.work, "part")
                    with open(copy, "wb") as out:  # only what was there at the start: a log can grow faster than this copies
                        while limit > 0 and (block := f.read(min(limit, 1 << 20))):
                            out.write(block)
                            limit -= len(block)
                    info.size = os.path.getsize(copy)
                    with open(copy, "rb") as again:
                        self.tar.addfile(info, again)
                    os.unlink(copy)
        elif info.isdir() or info.issym():
            self.tar.addfile(info)
        else:
            return  # devices, pipes
        self.names.add(name)
        self.sizes["/" + name] = info.size

    def add_tree(self, path, exclude):
        path = os.path.abspath(path)
        if matches(path, self.never):
            self.skipped.append(path)
            return
        if matches(path, exclude) or path == self.work:
            return
        try:
            mode = os.lstat(path).st_mode
            if stat.S_ISREG(mode):
                if re.search(r"-(wal|shm|journal)$", path) and is_sqlite(path.rsplit("-", 1)[0]):
                    return
                if is_sqlite(path):
                    copy = os.path.join(self.work, "db")
                    room(self.work, sum(os.path.getsize(path + x) for x in ("", "-wal") if os.path.exists(path + x)), self.keep)
                    copy_sqlite(path, copy)
                    self.add(copy, path[1:], info_from=path)
                    os.unlink(copy)
                    self.databases.append(path)
                    return
            self.add(path, path[1:])
            if stat.S_ISDIR(mode):
                for name in sorted(os.listdir(path)):
                    self.add_tree(os.path.join(path, name), exclude)
        except FileNotFoundError:
            return  # deleted meanwhile; `required` notices what matters

    def add_text(self, name, data):
        path = os.path.join(self.work, "text")
        with open(path, "wb") as f:
            f.write(data)
        self.add(path, name)
        os.unlink(path)


def shell(command, limit, env=None):
    r = subprocess.run(["/bin/sh", "-c", command], stdin=subprocess.DEVNULL, capture_output=True, timeout=limit,
                       env={**os.environ, "LC_ALL": "C.UTF-8", "SYSTEMD_PAGER": "cat", "PATH": "/usr/sbin:/usr/bin:/sbin:/bin:/usr/local/sbin:/usr/local/bin", **(env or {})})
    if r.returncode:
        raise Problem(f"'{command[:80]}' ended with {r.returncode}: {r.stderr.decode(errors='replace').strip()[-300:]}")
    return r.stdout


# ---------------------------------------------------------------- switches

class Line:
    """A command line over a serial port or telnet. Sends nothing but the commands of the spec, the login and answers to a pager."""

    def __init__(self, spec):
        self.prompt = re.compile(spec.get("prompt", r"[\w./() -]+[>#] ?$"))
        self.pager = re.compile(spec.get("pager", r"-- ?MORE ?--.*|--More--.*|More: <space>.*"), re.I)
        self.sock = self.fd = None
        if spec.get("serial"):
            found = sorted(glob.glob(spec["serial"]))
            if len(found) != 1:
                raise Problem(f"serial port {spec['serial']}: {len(found)} found, expected 1")
            self.fd = open_serial(os.path.realpath(found[0]), int(spec.get("baud", 9600)))
        else:
            try:
                self.sock = socket.create_connection((spec["host"], int(spec.get("port", 23))), 10)
            except OSError as e:
                raise Problem(f"{spec['host']} does not answer: {e}") from None
            self.sock.setblocking(False)
            self.fd = self.sock.fileno()

    def close(self):
        self.sock.close() if self.sock else os.close(self.fd)

    def send(self, text):
        os.write(self.fd, text.encode() + (b"\r\n" if self.sock else b"\r"))

    def _data(self, raw):
        """Telnet: refuse every option. Returns the text."""
        if not self.sock:
            return raw
        out, i = b"", 0
        while i < len(raw):
            if raw[i] == 255 and i + 1 < len(raw):
                if raw[i + 1] in (251, 252, 253, 254) and i + 2 < len(raw):
                    if raw[i + 1] in (251, 253):
                        os.write(self.fd, bytes([255, 254 if raw[i + 1] == 251 else 252, raw[i + 2]]))
                    i += 3
                    continue
                i += 2
                continue
            out += raw[i:i + 1]
            i += 1
        return out

    def read(self, until, limit=40, quiet=1.0):
        """Everything up to a prompt that stays the last thing for `quiet` seconds, as a terminal would show it. Pages are turned."""
        raw, end, last, pages = "", time.time() + limit, time.time(), 0
        while time.time() < end:
            ready, _, _ = select.select([self.fd], [], [], 0.2)
            if ready:
                try:
                    part = os.read(self.fd, 4096)
                except OSError:
                    part = b""
                if not part:
                    raise Problem("the switch closed the connection")
                raw += self._data(part).decode("latin1")
                last = time.time()
                continue
            at = raw.rfind("\n") + 1
            tail = shown(raw[at:])
            if self.pager.search(tail):
                if time.time() - last > 0.3:  # complete
                    raw = raw[:at] + self.pager.sub("", tail).rstrip()
                    os.write(self.fd, b" ")
                    pages, last = pages + 1, time.time()
                continue
            if time.time() - last > quiet and until.search(tail):
                return "\n".join(shown(x) for x in raw.split("\n")), pages
        raise Problem(f"no prompt after {limit} seconds, last text: {shown(raw.strip()[-60:])!r}")


def shown(line):
    """What a terminal shows of this line: a return goes back to its start, what follows overwrites, a backspace steps back.
    A jump of the cursor counts only when something is written there: switches also jump around after the prompt."""
    cells, at, jump = [], 0, None
    for m in re.finditer(r"\x1b\[(?:\d*);?(\d*)H|(\x1b\[2?K)|\x1b\[[0-9;?]*[A-Za-z]|\x1b[A-Z]|[\x00\x07]|(.)", line, re.S):
        column, clear, c = m.groups()
        if column is not None:
            jump = max(int(column or 1), 1) - 1
        elif clear:
            cells, at = [], 0
        elif c == "\r":
            at, jump = 0, None
        elif c == "\x08":
            at = max(0, at - 1)
        elif c:
            if jump is not None:
                cells, at, jump = (cells + [" "] * (jump - len(cells)) if jump else []), jump, None
            cells[at:at + 1] = [c]
            at += 1
    return "".join(cells)


def open_serial(path, baud):
    device = os.stat(path).st_rdev
    for fd in glob.glob("/proc/[0-9]*/fd/*"):  # a person at the console comes first
        try:
            if os.stat(fd).st_rdev == device and int(fd.split("/")[2]) != os.getpid():
                raise Problem(f"{path} is in use by another program")
        except OSError:
            continue
    fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    fcntl.ioctl(fd, termios.TIOCEXCL)
    a = termios.tcgetattr(fd)
    a[0] = a[1] = a[3] = 0
    a[2] = termios.CS8 | termios.CREAD | termios.CLOCAL
    a[4] = a[5] = getattr(termios, f"B{baud}")
    termios.tcsetattr(fd, termios.TCSANOW, a)
    termios.tcflush(fd, termios.TCIOFLUSH)
    return fd


def cli(spec, archive):
    allowed = re.compile(spec.get("allow", r"(show|enable|disable|terminal|no page|exit)\b"))
    error = re.compile(spec.get("error", r"(?mi)^.{0,80}(unrecognized command|invalid input|unknown command|incomplete command|ambiguous)"))
    for command in [*spec.get("enter", []), *spec["commands"].values(), *spec.get("leave", [])]:
        if not allowed.match(command) or not re.fullmatch(r"[ -~]+", command):  # a line break would start a second command
            raise Problem(f"'{command}' is not a command that only reads")
    line = Line(spec)
    try:
        any_prompt = re.compile(line.prompt.pattern + r"|(?i:user ?name|login): ?$|(?i:password): ?$|(?i:press any key).*$|Quit: q.*$")
        line.send("")
        for _ in range(8):
            text, _ = line.read(any_prompt, limit=20)
            tail = text.rsplit("\n", 1)[-1]
            if re.search(r"(?i)(user ?name|login): ?$", tail) or re.search(r"(?i)password: ?$", tail):
                secret = re.search(r"(?i)password: ?$", tail)
                value = spec.get("password") if secret else spec.get("user")
                if not value:
                    raise Problem("the switch asks for a login, and none is set")
                line.send(value)
            elif re.search(r"(?i)press any key", tail):
                line.send("")
            else:
                break
        else:
            raise Problem("login refused")
        for command in spec.get("enter", []):
            line.send(command)
            text, _ = line.read(line.prompt)
            if error.search(text) and command not in spec.get("may_fail", []):
                raise Problem(f"'{command}' was refused: {text.strip()[:120]}")
        for name, command in spec["commands"].items():
            line.send(command)
            text, pages = line.read(line.prompt, limit=int(spec.get("limit", 120)))
            body = text.split("\n")[1:-1]  # without the echo and the next prompt
            body = [x.rstrip() for x in body]
            if error.search("\n".join(body[:5])):
                raise Problem(f"'{command}' was refused: {' '.join(body)[:120]}")
            if line.pager.search("\n".join(body)):
                raise Problem(f"'{command}': a page notice is left in the text")
            if not any(body):
                raise Problem(f"'{command}' printed nothing")
            archive.add_text(name, ("\n".join(body).strip("\n") + "\n").encode("latin1"))
    finally:
        try:
            for command in spec.get("leave", []):
                line.send(command)
                time.sleep(0.5)
        finally:
            line.close()


# ---------------------------------------------------------------- SNMP v1/v2c, reading only

def tlv(tag, body):
    size = bytes([len(body)]) if len(body) < 128 else bytes([0x82]) + len(body).to_bytes(2, "big")
    return bytes([tag]) + size + body


def enc_oid(oid):
    numbers = [int(n) for n in oid.strip(".").split(".")]
    out = bytes([numbers[0] * 40 + numbers[1]])
    for n in numbers[2:]:
        part = [n & 127]
        while n := n >> 7:
            part.append(128 | n & 127)
        out += bytes(reversed(part))
    return out


def dec_oid(body):
    out, n = [body[0] // 40, body[0] % 40], 0
    for x in body[1:]:
        n = n << 7 | x & 127
        if not x & 128:
            out.append(n)
            n = 0
    return tuple(out)


def untlv(data, at=0):
    tag, size, at = data[at], data[at + 1], at + 2
    if size & 128:
        n = size & 127
        size, at = int.from_bytes(data[at:at + n], "big"), at + n
    return tag, data[at:at + size], at + size


def snmp(spec, archive):
    if not spec.get("community"):
        raise Problem("its SNMP community is not set")
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(float(spec.get("wait", 2)))
    target, lines, number = (spec["host"], int(spec.get("port", 161))), [], 0

    def following(oid):
        nonlocal number
        for _ in range(4):
            number = number % 30000 + 1
            request = tlv(2, number.to_bytes(2, "big")) + b"\x02\x01\x00\x02\x01\x00" + tlv(48, tlv(48, tlv(6, enc_oid(oid)) + b"\x05\x00"))
            s.sendto(tlv(48, b"\x02\x01" + bytes([int(spec.get("version", 1)) - 1]) + tlv(4, spec["community"].encode()) + tlv(0xa1, request)), target)
            try:
                _, body, _ = untlv(s.recvfrom(65535)[0])
                _, _, at = untlv(body)
                _, _, at = untlv(body, at)
                _, pdu, _ = untlv(body, at)
                _, got, at = untlv(pdu)
                if int.from_bytes(got, "big") != number:
                    continue
                _, status, at = untlv(pdu, at)
                _, _, at = untlv(pdu, at)
                if any(status):
                    return None
                _, item, _ = untlv(untlv(pdu, at)[1])
                _, name, at = untlv(item)
                tag, value, _ = untlv(item, at)
                return None if tag == 0x82 else (dec_oid(name), tag, value)
            except (TimeoutError, OSError, IndexError):
                continue
        raise Problem(f"{spec['host']} stopped answering after {len(lines)} values")

    for root in spec["roots"]:
        base = tuple(int(n) for n in root.strip(".").split("."))
        last, text = base, root
        while (r := following(text)) and r[0][:len(base)] == base:
            if r[0] <= last:
                raise Problem(f"{spec['host']} repeats itself at {text}")
            last, text = r[0], ".".join(map(str, r[0]))
            number_like = r[1] in (2, 0x41, 0x42, 0x43, 0x47)
            shown = int.from_bytes(r[2], "big", signed=r[1] == 2) if number_like else (
                ".".join(map(str, dec_oid(r[2]))) if r[1] == 6 and r[2] else r[2].decode("latin1") if r[1] == 4 and r[2].decode("latin1").isprintable() else r[2].hex())
            lines.append(f"{text} = {shown}")
    if not lines:
        raise Problem(f"{spec['host']}: no value")
    archive.add_text("snmp.txt", ("\n".join(lines) + "\n").encode("utf-8"))


# ---------------------------------------------------------------- all together

def busy(path, seconds):
    """Somebody deploys here right now: what is copied now may be half old, half new."""
    try:
        with open(path) as f:
            who = f.readline().strip()
        if who and time.time() - os.path.getmtime(path) < seconds:
            raise Problem(f"{who} is deploying to this machine: try again afterwards")
    except FileNotFoundError:
        pass


def collect(spec):
    started = time.time()
    if unknown := sorted(set(spec) - KNOWN):
        raise Problem(f"unknown setting: {', '.join(unknown)}")  # a misspelled one would silently save less
    if spec.get("lock_file") and any(spec.get(part) for part in ("paths", "commands", "prepare")):  # a switch does not mind
        busy(spec["lock_file"], int(spec.get("lock_seconds", 7200)))
    os.umask(0o077)
    root = spec["workdir"]
    os.makedirs(root, exist_ok=True)
    if os.stat(root).st_uid != os.getuid() or os.path.islink(root):
        raise Problem(f"{root} belongs to somebody else")
    os.chmod(root, 0o711)  # noqa: S103  the login user has to pass through to its own file
    for old in os.listdir(root):  # of a run that was cut off
        full = os.path.join(root, old)
        if time.time() - os.lstat(full).st_mtime > max(3600, 2 * int(spec.get("timeout", 600))):  # younger: maybe still in use
            shutil.rmtree(full) if os.path.isdir(full) and not os.path.islink(full) else os.unlink(full)
    keep = int(spec.get("min_free_mb", 0)) << 20
    room(root, 0, keep)
    work = tempfile.mkdtemp(prefix="work-", dir=root)
    result = tempfile.mkstemp(prefix="item-", suffix=".tar", dir=root)[1]
    try:
        archive = Archive(result, work, spec.get("never", []), keep)
        limit = int(spec.get("timeout", 600))
        if spec.get("prepare"):
            out = os.path.join(work, "out")
            os.mkdir(out)
            shell(spec["prepare"], limit, {"OUT": out})
            for name in sorted(os.listdir(out)):
                for folder, _, files in os.walk(os.path.join(out, name)):
                    for f in files:
                        archive.add(os.path.join(folder, f), os.path.relpath(os.path.join(folder, f), out))
                if os.path.isfile(os.path.join(out, name)):
                    archive.add(os.path.join(out, name), name)
            shutil.rmtree(out)
        for name, command in spec.get("commands", {}).items():
            archive.add_text(name, shell(command, limit))
        if spec.get("cli"):
            cli(spec["cli"], archive)
        if spec.get("snmp"):
            snmp(spec["snmp"], archive)
        for pattern in spec.get("paths", []):
            for path in sorted(glob.glob(pattern, include_hidden=True) if glob.has_magic(pattern) else [pattern]):
                if os.path.lexists(path):
                    archive.add_tree(path, spec.get("exclude", []))
        for pattern in spec.get("required", []):
            want = pattern if pattern.startswith("/") else "/" + pattern
            if not any(size > 0 for name, size in archive.sizes.items() if fnmatch.fnmatchcase(name, want)):
                raise Problem(f"{pattern} is missing or empty")
        if not any(archive.sizes.values()):
            raise Problem("nothing was found to save")
        archive.tar.close()
        for pattern, wanted in spec.get("contains", {}).items():
            with tarfile.open(result) as tar:
                text = [tar.extractfile(m).read().decode("utf-8", "replace") for m in tar if m.isreg() and fnmatch.fnmatchcase(m.name, pattern.lstrip("/"))]
            if not text or not all(re.search(wanted, t) for t in text):
                raise Problem(f"{pattern} does not contain what it must: {wanted}")
        digest = hashlib.sha256()
        with open(result, "rb") as f:
            while block := f.read(1 << 20):
                digest.update(block)
        os.chown(result, pwd.getpwnam(spec["owner"]).pw_uid if spec.get("owner") else os.getuid(), -1)
        return {"ok": True, "file": result, "sha256": digest.hexdigest(), "bytes": os.path.getsize(result), "files": len(archive.names),
                "databases": len(archive.databases), "left_out": archive.skipped, "seconds": round(time.time() - started, 1)}
    except BaseException:
        os.unlink(result)
        raise
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main(spec):
    def stop(*_):
        raise Problem(f"not finished after {spec.get('timeout', 600)} seconds")
    signal.signal(signal.SIGALRM, stop)
    signal.signal(signal.SIGTERM, stop)
    signal.signal(signal.SIGHUP, stop)
    signal.alarm(int(spec.get("timeout", 600)))
    try:
        answer = collect(spec)
    except Problem as e:
        answer = {"ok": False, "error": str(e)}
    except subprocess.TimeoutExpired as e:
        answer = {"ok": False, "error": f"a command did not finish in {e.timeout:.0f} seconds"}
    except Exception as e:  # noqa: BLE001  whatever it was, the owner has to read it
        answer = {"ok": False, "error": f"{type(e).__name__}: {e}"}
    signal.alarm(0)
    for name in ("password", "community"):
        for part in ("cli", "snmp"):
            secret = (spec.get(part) or {}).get(name)
            if secret and not answer["ok"]:
                answer["error"] = answer["error"].replace(secret, "***")
    print(json.dumps(answer))
