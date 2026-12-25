#!/usr/bin/env python3
"""Installs and configures TrueNAS without questions (ADR 0033). Run on the Proxmox node.

unattended.py install    drive the installer that the VM started from the network
unattended.py configure  basic settings of the new system: network, SSH keys, SNMP
Settings come as JSON on stdin, so that the password is neither on the command line nor in a file.
"""
import ipaddress
import json
import ssl
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

import websocket  # python3-websocket


def log(text):
    print(f"[truenas] {text}", file=sys.stderr, flush=True)


def die(text):
    log(f"ERROR: {text}")
    sys.exit(1)


class Rpc:
    """JSON-RPC over a websocket: the installer's API and TrueNAS's own both speak it."""

    def __init__(self, url):
        # The certificate is the one TrueNAS made for itself a minute ago; there is nothing to compare it with.
        self.ws = websocket.create_connection(
            url, timeout=10, sslopt={"cert_reqs": ssl.CERT_NONE, "check_hostname": False})
        self.n = 0
        self.step = None

    def call(self, method, *params, timeout=60):
        self.n += 1
        self.ws.settimeout(timeout)
        self.ws.send(json.dumps({"jsonrpc": "2.0", "id": self.n, "method": method, "params": list(params)}))
        while True:
            msg = json.loads(self.ws.recv())
            if msg.get("method") == "installation_progress":
                p = msg["params"]
                p = p[0] if isinstance(p, list) else p
                step = (int(10 * (p.get("progress") or 0)), p.get("message"))
                if step != self.step:
                    log(f"{step[0] * 10}% {step[1]}")
                self.step = step
            if msg.get("id") != self.n or "method" in msg:
                continue
            if msg.get("error"):
                err = msg["error"]
                raise RuntimeError(f"{method}: {err.get('message')} {json.dumps(err.get('data'))[:400]}")
            return msg.get("result")

    def job(self, method, *params, timeout=300):
        job = self.call(method, *params)
        end = time.time() + timeout
        while time.time() < end:
            state = self.call("core.get_jobs", [["id", "=", job]])[0]
            if state["state"] == "SUCCESS":
                return state["result"]
            if state["state"] in ("FAILED", "ABORTED"):
                raise RuntimeError(f"{method}: {state['error']}")
            time.sleep(1)
        raise RuntimeError(f"{method}: no result in {timeout} s")


def address_of(mac, network):
    """The IPv4 address that a MAC address has on this network right now."""
    hosts = [str(h) for h in ipaddress.ip_network(network, strict=False).hosts()]
    if len(hosts) > 1022:
        die(f"{network} is too large to search")
    with ThreadPoolExecutor(64) as pool:
        list(pool.map(lambda h: subprocess.run(["ping", "-c1", "-W1", h], capture_output=True, check=False), hosts))
    out = subprocess.run(["ip", "-j", "-4", "neigh"], capture_output=True, text=True, check=True).stdout
    return [n["dst"] for n in json.loads(out) if n.get("lladdr", "").lower() == mac.lower()]


def connect(urls, seconds):
    end = time.time() + seconds
    while time.time() < end:
        for url in urls():
            try:
                return Rpc(url)
            except (OSError, websocket.WebSocketException):
                pass
        time.sleep(3)
    return None


def install(cfg):
    log("looking for the installer")
    rpc = connect(lambda: [f"ws://{a}:8080/ws" for a in address_of(cfg["mac"], cfg["address"])], 900)
    if rpc is None:
        die("the installer did not answer; see the VM's console")
    info = rpc.call("system_info")
    log(f"installer of TrueNAS {info['version']}")
    rpc.call("adopt")  # from now on it obeys only this connection
    disks = rpc.call("list_disks")
    # The data disks are attached after the installation. Anything unexpected here stops it.
    if len(disks) != 1:
        die(f"the VM must have exactly one disk now, it has {[d['name'] for d in disks]}")
    disk = disks[0]
    if set(disk["zfs_members"]) - {"boot-pool"}:  # boot-pool: left by an installation that was cut off
        die(f"{disk['name']} already holds a pool: {disk['zfs_members']}")
    nics = [n["name"] for n in rpc.call("list_network_interfaces")]
    if len(nics) != 1:
        die(f"expected one network card, found {nics}")
    addr = ipaddress.ip_interface(cfg["address"])
    log(f"installing on {disk['name']} ({disk['size'] // 10**9} GB), address {addr}")
    rpc.call("install", {
        "disks": [disk["name"]],
        "set_pmbr": not info["efi"],
        "authentication": {"username": "truenas_admin", "password": cfg["password"]},
        "post_install": {"network_interfaces": [{
            "name": nics[0], "ipv4_dhcp": False, "ipv6_auto": False,
            "aliases": [{"type": "INET", "address": str(addr.ip), "netmask": addr.network.prefixlen}]}]},
    }, timeout=1800)
    log("installed")


def configure(cfg):
    ip = str(ipaddress.ip_interface(cfg["address"]).ip)
    end = time.time() + 900
    rpc = None
    while rpc is None:
        rpc = connect(lambda: [f"wss://{ip}/api/current"], max(1, end - time.time()))
        if rpc is None:
            die(f"TrueNAS does not answer at {ip}")
        try:
            login = rpc.call("auth.login_ex", {
                "mechanism": "PASSWORD_PLAIN", "username": "truenas_admin", "password": cfg["password"]})
            if login["response_type"] != "SUCCESS":
                die(f"login failed: {login['response_type']}")
            if not rpc.call("system.ready"):
                raise RuntimeError("still starting")
        except (OSError, RuntimeError, websocket.WebSocketException) as e:
            if time.time() > end:
                die(f"TrueNAS is not ready: {e}")
            rpc = None
            time.sleep(5)
    log(f"configuring {rpc.call('system.version')}")
    rpc.call("network.configuration.update", {
        "hostname": cfg["hostname"], "domain": cfg["domain"], "ipv4gateway": cfg["gateway"], "nameserver1": cfg["dns"]})
    rpc.call("system.general.update", {"timezone": cfg["timezone"]})
    user = rpc.call("user.query", [["username", "=", "truenas_admin"]])[0]
    old = [k.strip() for k in (user["sshpubkey"] or "").splitlines() if k.strip()]
    keys = old + [k for k in cfg["keys"] if k not in old]  # keys are added, never removed
    if keys != old:
        rpc.call("user.update", user["id"], {"sshpubkey": "\n".join(keys)})
    services = ["ssh"]
    if cfg.get("snmp_community"):
        rpc.call("snmp.update", {"community": cfg["snmp_community"], "location": cfg.get("snmp_location", "")})
        services.append("snmp")
    for name in services:
        svc = rpc.call("service.query", [["service", "=", name]])[0]
        rpc.call("service.update", svc["id"], {"enable": True})
        if svc["state"] != "RUNNING":
            rpc.job("service.control", "START", name)
    log(f"configured: {len(keys)} SSH keys, services {', '.join(services)}")


if __name__ == "__main__":
    verbs = {"install": install, "configure": configure}
    if len(sys.argv) != 2 or sys.argv[1] not in verbs:
        sys.exit(__doc__)
    try:
        verbs[sys.argv[1]](json.load(sys.stdin))
    except (RuntimeError, OSError, websocket.WebSocketException) as error:
        die(str(error))
