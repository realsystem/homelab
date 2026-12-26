#!/usr/bin/env python3
"""Read and validate the VM inventory. Also an Ansible dynamic inventory (--list)."""
import ipaddress
import json
import os
import re
import shlex
import sys

import yaml

HERE = os.path.dirname(os.path.abspath(__file__))
PATH = os.environ.get("INVENTORY") or os.path.join(HERE, "..", "inventory.yml")
DOC_NETS = [ipaddress.ip_network(n) for n in ("192.0.2.0/24", "198.51.100.0/24", "203.0.113.0/24")]
REQUIRED = ("host", "proxmox_node", "vmid", "role", "ip", "cores", "memory_mb", "os_disk_gib")


def load():
    with open(PATH, encoding="utf-8") as handle:
        return yaml.safe_load(handle)


def pci(address):
    """One spelling for a PCI address: with its domain, lower case."""
    address = str(address).lower()
    return address if address.count(":") == 2 else f"0000:{address}"


def bulk_disks(vm):
    return [d for d in vm.get("extra_disks") or [] if d.get("purpose") == "bulk"]


def validate(inv):
    errors = []
    cluster, nodes, vms = inv.get("cluster", {}), inv.get("proxmox_nodes", {}), inv.get("vms", [])
    for key in ("template_vmid", "image_url", "vm_storage", "snippet_storage", "mgmt_bridge",
                "storage_bridge", "gateway", "nameservers", "admin_user", "ssh_public_key_file"):
        if not cluster.get(key):
            errors.append(f"cluster.{key} is required")
    seen_ids, seen_hosts, seen_ips = {cluster.get("template_vmid")}, set(), set()
    seen_disks = set()
    examples_ok = os.environ.get("ALLOW_DOC_ADDRESSES")
    for vm in vms:
        name = vm.get("host", "?")
        errors += [f"{name}: {k} is required" for k in REQUIRED if vm.get(k) in (None, "")]
        if not re.fullmatch(r"[a-z0-9]([a-z0-9-]*[a-z0-9])?", str(name)):
            errors.append(f"{name}: host must be a lowercase DNS label")
        if vm.get("vmid") in seen_ids or name in seen_hosts:
            errors.append(f"{name}: duplicate vmid or host")
        seen_ids.add(vm.get("vmid"))
        seen_hosts.add(name)
        if vm.get("proxmox_node") not in nodes:
            errors.append(f"{name}: proxmox_node is not listed in proxmox_nodes")
        if not isinstance(vm.get("onboot", True), bool):
            errors.append(f"{name}: onboot must be true or false")
        if vm.get("role") not in ("server", "agent"):
            errors.append(f"{name}: role must be server or agent")
        for key in ("ip", "storage_ip"):
            if not vm.get(key):
                continue
            try:
                iface = ipaddress.ip_interface(vm[key])
            except ValueError:
                errors.append(f"{name}: {key} is not address/prefix")
                continue
            if "/" not in vm[key]:
                errors.append(f"{name}: {key} needs a prefix length")
            if iface.ip in seen_ips:
                errors.append(f"{name}: duplicate address {iface.ip}")
            seen_ips.add(iface.ip)
            if not examples_ok and any(iface.ip in n for n in DOC_NETS):
                errors.append(f"{name}: {key} is still an example address")
        for disk in vm.get("extra_disks") or []:
            if not re.fullmatch(r"[A-Za-z0-9-]{1,20}", str(disk.get("serial", ""))) or not disk.get("size_gib"):
                errors.append(f"{name}: extra_disks need size_gib and a serial of at most 20 characters")
        for path in vm.get("disk_passthrough") or []:
            if not path.startswith("/dev/disk/by-id/"):
                errors.append(f"{name}: disk_passthrough must use /dev/disk/by-id/")
            if "EXAMPLE" in path and not examples_ok:
                errors.append(f"{name}: {path} is still an example disk")
        # One physical disk or controller attached twice is a corrupted pool.
        for item in (vm.get("disk_passthrough") or []) + [
                f"{vm.get('proxmox_node')}:{pci(p)}" for p in vm.get("hostpci") or []]:
            if item in seen_disks:
                errors.append(f"{name}: {item} is listed twice")
            seen_disks.add(item)
        serials = [d.get("serial") for d in vm.get("extra_disks") or []]
        if len(serials) != len(set(serials)):
            errors.append(f"{name}: extra_disks serials must differ")
    for machine in inv.get("machines") or []:
        name = machine.get("host", "?")
        if not re.fullmatch(r"[a-z0-9]([a-z0-9-]*[a-z0-9])?", str(name)) or name in seen_hosts:
            errors.append(f"{name}: host must be a lowercase DNS label that is used once")
        seen_hosts.add(name)
        try:
            iface = ipaddress.ip_interface(machine.get("ip"))
            if "/" not in str(machine["ip"]) or iface.ip in seen_ips:
                errors.append(f"{name}: ip needs a prefix length and must be used once")
            seen_ips.add(iface.ip)
            if not examples_ok and any(iface.ip in n for n in DOC_NETS):
                errors.append(f"{name}: ip is still an example address")
        except ValueError:
            errors.append(f"{name}: ip is not address/prefix")
        if not re.fullmatch(r"([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}", str(machine.get("boot_mac"))):
            errors.append(f"{name}: boot_mac must be the MAC address of the card it boots from the network with")
        # It ends up in a shell command and a file name pattern of the installer.
        if not re.fullmatch(r"[A-Za-z0-9_-]{4,}", str(machine.get("disk_serial"))):
            errors.append(f"{name}: disk_serial must be the ID_SERIAL_SHORT of its system disk")
        if machine.get("firmware", "uefi") not in ("uefi", "bios"):
            errors.append(f"{name}: firmware must be uefi or bios")
    servers = [v for v in vms if v.get("role") == "server"]
    if len(servers) != 1:
        errors.append("exactly one server: ADR 0001 (two etcd members lower availability)")
    elif sum(d.get("purpose") == "fast" for d in servers[0].get("extra_disks") or []) != 1:
        errors.append("the server needs exactly one extra disk with purpose: fast")
    if len(servers) == 1:
        physical, virtual = servers[0].get("hostpci") or servers[0].get("disk_passthrough"), bulk_disks(servers[0])
        if not physical and not virtual:
            errors.append("the server needs the bulk pool's disks: set hostpci (their controller), disk_passthrough, "
                          "or one extra disk with purpose: bulk")
        if len(virtual) > 1 or (physical and virtual):
            errors.append("the bulk pool is either physical disks or exactly one extra disk with purpose: bulk")
    return errors


def shell_vars(inv, host):
    vm = next((v for v in inv["vms"] if v["host"] == host), None)
    if vm is None:
        sys.exit(f"unknown host: {host}")
    cluster = inv["cluster"]
    startup = vm.get("startup") or {}
    out = {
        "VM_HOST": vm["host"], "VM_NODE": vm["proxmox_node"], "VM_ID": vm["vmid"], "VM_ROLE": vm["role"],
        "VM_IP": vm["ip"], "VM_STORAGE_IP": vm.get("storage_ip") or "",
        "VM_STORAGE_VLAN": vm.get("storage_vlan") or "", "VM_CORES": vm["cores"],
        "VM_MEMORY": vm["memory_mb"], "VM_OS_GIB": vm["os_disk_gib"],
        "VM_STARTUP": ",".join(f"{k}={startup[k]}" for k in ("order", "up", "down") if k in startup),
        "VM_ONBOOT": int(vm.get("onboot", True)),
        "VM_EXTRA_DISKS": " ".join(f"{d['size_gib']}:{d['serial']}" for d in vm.get("extra_disks") or []),
        "VM_HOSTPCI": " ".join(vm.get("hostpci") or []),
        "VM_PASSTHROUGH": " ".join(vm.get("disk_passthrough") or []),
        "NODE_SSH": inv["proxmox_nodes"][vm["proxmox_node"]]["ssh"],
    }
    for key in ("template_vmid", "vm_storage", "snippet_storage", "mgmt_bridge", "storage_bridge",
                "storage_mtu", "gateway", "searchdomain", "admin_user", "ssh_public_key_file", "image_url"):
        out[f"C_{key.upper()}"] = cluster.get(key) or ""
    # A node may keep VM disks on a storage of its own (for example an SSD).
    out["C_VM_STORAGE"] = inv["proxmox_nodes"][vm["proxmox_node"]].get("vm_storage") or cluster["vm_storage"]
    out["C_NAMESERVERS"] = " ".join(cluster.get("nameservers") or [])
    return "\n".join(f"{k}={shlex.quote(str(v))}" for k, v in out.items())


def machine_vars(inv, host):
    machine = next((m for m in inv.get("machines") or [] if m["host"] == host), None)
    if machine is None:
        sys.exit(f"{host} is not listed under machines")
    server = next(v for v in inv["vms"] if v["role"] == "server")
    out = {
        "M_IP": machine["ip"], "M_BOOT_MAC": machine["boot_mac"], "M_DISK_SERIAL": machine["disk_serial"],
        "M_FIRMWARE": machine.get("firmware", "uefi"), "C_ADMIN_USER": inv["cluster"]["admin_user"],
        "C_SEARCHDOMAIN": inv["cluster"].get("searchdomain") or "home.arpa", "SERVER_IP": server["ip"].split("/")[0],
    }
    return "\n".join(f"{k}={shlex.quote(str(v))}" for k, v in out.items())


def ansible_inventory(inv):
    cluster = inv["cluster"]
    hostvars = {}
    for vm in inv["vms"]:
        hostvars[vm["host"]] = {
            "ansible_host": vm["ip"].split("/")[0], "ansible_user": cluster["admin_user"], "vm": vm,
        }
    server = [v["host"] for v in inv["vms"] if v["role"] == "server"]
    agent = [v["host"] for v in inv["vms"] if v["role"] == "agent"]
    machines = inv.get("machines") or []
    # A physical worker may be off, so playbooks see only the ones named by the caller (rebuild/worker.sh).
    for machine in machines:
        if machine["host"] in os.environ.get("HOMELAB_MACHINES", "").split():
            hostvars[machine["host"]] = {
                "ansible_host": machine["ip"].split("/")[0], "ansible_user": cluster["admin_user"],
                "vm": {**machine, "physical": True},
            }
            agent.append(machine["host"])
    # Names and firewall are for all of them, on or off.
    addresses = {v["host"]: v["ip"].split("/")[0] for v in inv["vms"] + machines}
    workers = [a for h, a in addresses.items() if h not in server]
    return {
        "_meta": {"hostvars": hostvars},
        "all": {"vars": {"pve_cluster": cluster, "pve_addresses": addresses, "pve_workers_v4": workers}},
        "server": {"hosts": server},
        "agent": {"hosts": agent},
        "k3s_cluster": {"children": ["server", "agent"]},
    }


def main(argv):
    command = argv[1] if len(argv) > 1 else "validate"
    inv = load()
    errors = validate(inv)
    if errors:
        sys.exit("inventory invalid:\n  " + "\n  ".join(errors))
    if command == "validate":
        print("inventory ok")
    elif command == "--list":
        print(json.dumps(ansible_inventory(inv)))
    elif command == "--host":
        print("{}")
    elif command == "hosts":
        role = argv[2] if len(argv) > 2 else ""
        ordered = sorted(inv["vms"], key=lambda v: (v["role"] != "server", v["vmid"]))
        print("\n".join(v["host"] for v in ordered if not role or v["role"] == role))
    elif command == "vars":
        print(shell_vars(inv, argv[2]))
    elif command == "machine":
        print(machine_vars(inv, argv[2]))
    else:
        sys.exit("usage: inventory.py validate | hosts [role] | vars <host> | machine <host> | --list")


if __name__ == "__main__":
    main(sys.argv)
