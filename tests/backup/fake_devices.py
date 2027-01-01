#!/usr/bin/env python3
"""Stand-ins for a switch on a serial line, a switch on telnet and an SNMP device, for tests. fake_devices.py FOLDER [cut|login|slow|busy]
Writes FOLDER/serial (a link to a terminal), and uses the local ports 2323 (telnet) and 1161 (SNMP)."""
import os
import pty
import socket
import sys
import threading
import time
import tty

folder, mode = sys.argv[1], set(sys.argv[2:])
RUN = ["spanning-tree priority 4096", "hostname made-up"] + [f"interface gigabitethernet1/0/{n}\n  description port-{n}" for n in range(1, 60)] + ["snmp-server community made-up-rw rw", "! end"]
TEXT = {"show running-config": RUN, "show startup-config": RUN, "show config": RUN, "show version": ["SW version 1.2.3"], "show vlan": ["1 default"], "show vlans": ["1 DEFAULT_VLAN"]}


def switch(read, write, style):
    """A person's view: echo, a page every 24 lines, a prompt at the end."""
    prompt, page = ("console>", "More: <space>,  Quit: q or CTRL+Z, One line: <return> ") if style == "dell" else ("made-up# ", "-- MORE --, next page: Space, next line: Enter, quit: Control-C")
    state = {"prompt": prompt, "page": True}

    def line(echo=True):
        out = b""
        while True:
            c = read(1)
            if not c:
                raise EOFError
            if c in (b"\r", b"\n"):
                if c == b"\n" and not out:
                    continue
                write(b"\r\n")
                return out.decode("latin1").strip("\x00")
            if c[0] >= 240:  # telnet option: 2 more
                if c == b"\xff":
                    read(2)
                continue
            out += c
            if echo:
                write(c)
    if style == "hp":
        write(b"\xff\xfd\x18\xff\xfb\x01\x1b[2J\x1b[1;1HWelcome\r\nPress any key to continue")
        read(1)
        write(b"\r\nPassword: ")
        if line(False) != "made-up-switch-password":
            write(b"Invalid password\r\n")
            raise EOFError
        write(prompt.encode())
    while True:
        command = line()
        if command == "enable":
            state["prompt"] = "console# "
        elif command == "disable":
            state["prompt"] = "console>"
            with open(f"{folder}/left", "w") as f:
                f.write("disable")
        elif command == "no page":
            state["page"] = False
        elif command in TEXT:
            lines = "\n".join(TEXT[command]).split("\n")
            for n, text in enumerate(lines, 1):
                write(text.encode() + b"\r\n")
                if "cut" in mode and n == 40:
                    raise EOFError
                if state["page"] and n % 23 == 0 and n < len(lines):
                    for part in (page[:9], page[9:]):  # arrives in pieces
                        write(part.encode())
                        time.sleep(0.05)
                    read(1)
                    write(b"\r" + b" " * len(page) + b"\r" if style == "dell" else b"\x1b[1;1H\x1b[2K")
                if "slow" in mode and n % 30 == 0:
                    time.sleep(0.8)
        elif command:
            write(b"% Unrecognized command\r\n")
        write(state["prompt"].encode())


def serial():
    while True:
        master, slave = pty.openpty()
        tty.setraw(slave)
        link = f"{folder}/serial"
        if os.path.lexists(link):
            os.unlink(link)
        os.symlink(os.ttyname(slave), link)
        if "busy" not in mode:
            os.close(slave)

        def read(n, fd=master):
            while True:
                try:
                    return os.read(fd, n)
                except OSError:  # nobody has it open
                    time.sleep(0.05)
        try:
            switch(read, lambda b, fd=master: os.write(fd, b), "dell")
        except EOFError:
            time.sleep(3600)


def telnet():
    s = socket.create_server(("127.0.0.1", 2323))
    while True:
        c, _ = s.accept()

        def one(c=c):
            try:
                switch(c.recv, c.sendall, "hp")
            except (EOFError, OSError):
                c.close()
        threading.Thread(target=one, daemon=True).start()


def snmp():
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from collect import dec_oid, enc_oid, tlv, untlv
    tree = {"1.3.6.1.2.1.1.1.0": (4, b"made-up PDU"), "1.3.6.1.2.1.1.3.0": (0x43, b"\x01\x02\x03"), "1.3.6.1.2.1.2.1.0": (2, b"\x05")}
    tree |= {f"1.3.6.1.4.1.318.1.1.12.3.3.1.1.2.{n}": (4, f"Outlet {n}".encode()) for n in range(1, 200)}
    table = sorted((tuple(map(int, k.split("."))), v) for k, v in tree.items())
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.bind(("127.0.0.1", 1161))
    count = 0
    while True:
        data, who = s.recvfrom(65535)
        count += 1
        if count % 50 == 0:  # drops a question now and then, as the real one does
            continue
        _, body, _ = untlv(data)
        _, version, at = untlv(body)
        _, community, at = untlv(body, at)
        if community != b"made-up-community":
            continue
        _, pdu, _ = untlv(body, at)
        _, number, at = untlv(pdu)
        _, _, at = untlv(pdu, at)
        _, _, at = untlv(pdu, at)
        oid = dec_oid(untlv(untlv(untlv(pdu, at)[1])[1])[1])
        found = next(((k, v) for k, v in table if k > oid), None)
        name, value = (found[0], tlv(*found[1])) if found else (oid, b"\x82\x00")
        item = tlv(48, tlv(6, enc_oid(".".join(map(str, name)))) + value)
        answer = tlv(0xa2, tlv(2, number) + b"\x02\x01\x00\x02\x01\x00" + tlv(48, item))
        s.sendto(tlv(48, tlv(2, version) + tlv(4, community) + answer), who)


for f in (serial, telnet, snmp):
    threading.Thread(target=f, daemon=True).start()
print("ready", flush=True)
time.sleep(float(os.environ.get("SECONDS_TO_LIVE", "3600")))
