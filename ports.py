#!/usr/bin/env python3
"""Helper for the Omarchy "ports" plugin.

    ports.py scan                         print listening TCP sockets as JSON
    ports.py kill <pid> <start> <signal>  signal a process, if it is still the
                                          one that was listed (TERM or KILL)

Everything here is read-only except `kill`. No argument or process text is
ever passed to a shell: `ss` is run with a fixed argv, /proc is read directly,
and the signal goes out through os.kill.
"""

import json
import os
import pwd
import re
import subprocess
import sys

SIGNALS = {"TERM": 15, "KILL": 9}
MAX_ROWS = 2000
MAX_CMDLINE = 2048

# users:(("node",pid=1234,fd=20),("node",pid=1235,fd=20))
_PROC = re.compile(r'\("((?:[^"\\]|\\.)*)",pid=(\d+),fd=\d+\)')


def split_address(local):
    """Split ss's "Local Address:Port" column into (address, port), or None.

    Handles 0.0.0.0:80, *:80, [::]:80, [::1]:631, 127.0.0.53%lo:53 and the
    bracket-less ::1:631 some ss versions print.
    """
    if not local or ":" not in local:
        return None
    if local.startswith("["):
        end = local.find("]")
        if end < 0 or local[end + 1:end + 2] != ":":
            return None
        address, port = local[1:end], local[end + 2:]
    else:
        address, _, port = local.rpartition(":")
    address = address.split("%", 1)[0]
    if address == "*" or address == "":
        address = "0.0.0.0"
    if not port.isdigit():
        return None
    port = int(port)
    if not 0 < port < 65536:
        return None
    return address, port


def is_loopback(address):
    return address == "::1" or address.startswith("127.") or address == "localhost"


def is_wildcard(address):
    return address in ("0.0.0.0", "::", "::ffff:0.0.0.0")


def parse_ss(text):
    """Parse `ss -tlnpH` output into a list of {address, port, procs} dicts.

    Malformed lines are skipped rather than raised on.
    """
    sockets = []
    for line in text.splitlines():
        fields = line.split(None, 5)
        if len(fields) < 5 or fields[0] != "LISTEN":
            continue
        parsed = split_address(fields[3])
        if parsed is None:
            continue
        procs = []
        if len(fields) > 5:
            for name, pid in _PROC.findall(fields[5]):
                procs.append({"name": name.replace('\\"', '"'), "pid": int(pid)})
        sockets.append({"address": parsed[0], "port": parsed[1], "procs": procs})
    return sockets


def read_proc(pid, uptime, clk_tck, proc_root="/proc"):
    """Best-effort details for one pid. Returns None if it has gone away."""
    base = f"{proc_root}/{pid}"
    try:
        with open(f"{base}/stat", "rb") as f:
            stat = f.read().decode("utf-8", "replace")
        # comm may contain spaces and parentheses: split after the last ")".
        rest = stat[stat.rindex(")") + 2:].split()
        start_ticks = int(rest[19])
        uid = os.stat(base).st_uid
    except (OSError, ValueError, IndexError):
        return None

    try:
        with open(f"{base}/comm", "rb") as f:
            comm = f.read().decode("utf-8", "replace").strip()
    except OSError:
        comm = ""

    try:
        with open(f"{base}/cmdline", "rb") as f:
            raw = f.read(MAX_CMDLINE * 4)
        parts = [p.decode("utf-8", "replace") for p in raw.split(b"\0") if p]
        cmdline = " ".join(parts)[:MAX_CMDLINE]
        argv0 = os.path.basename(parts[0]) if parts else ""
    except OSError:
        cmdline, argv0 = "", ""

    try:
        user = pwd.getpwuid(uid).pw_name
    except KeyError:
        user = str(uid)

    elapsed = max(0, int(uptime - start_ticks / clk_tck))
    return {
        "uid": uid,
        "user": user,
        "comm": comm,
        "argv0": argv0,
        "cmdline": cmdline,
        "start": start_ticks,
        "elapsed": elapsed,
    }


def classify(name, cmdline):
    """Label common dev servers so they stand out. Returns a kind or ''."""
    haystack = f"{name} {cmdline}".lower()
    words = set(re.findall(r"[a-z0-9_.+-]+", haystack))

    def has(*needles):
        return any(n in words or any(w.startswith(n) for w in words) for n in needles)

    if has("vite") or "/vite" in haystack:
        return "vite"
    if has("postgres", "postmaster"):
        return "postgres"
    if has("docker-proxy", "dockerd", "containerd", "docker"):
        return "docker"
    if has("node", "nodejs", "npm", "npx", "pnpm", "yarn", "next-server", "bun", "deno", "tsx"):
        return "node"
    if has("python", "python3", "uvicorn", "gunicorn", "flask", "django", "hypercorn"):
        return "python"
    if has("redis-server", "redis"):
        return "redis"
    if has("mysqld", "mariadbd", "mysql"):
        return "mysql"
    if has("nginx", "caddy", "httpd", "apache2"):
        return "web"
    if has("ruby", "rails", "puma"):
        return "ruby"
    if has("php", "php-fpm"):
        return "php"
    return ""


def build_rows(sockets, details, self_uid):
    """Merge sockets and process details into display rows.

    One row per (port, pid). Addresses a process listens on for the same port
    (0.0.0.0 and ::, say) are merged; the row is "exposed" if any of them is
    reachable beyond loopback. Sockets ss could not attribute to a process
    (they belong to another user) become a row with no pid and needs_root set.
    """
    merged = {}
    for sock in sockets:
        owners = sock["procs"] or [None]
        for owner in owners:
            pid = owner["pid"] if owner else 0
            key = (sock["port"], pid)
            row = merged.get(key)
            if row is None:
                row = merged[key] = {
                    "port": sock["port"],
                    "pid": pid,
                    "ssName": owner["name"] if owner else "",
                    "addresses": [],
                }
            if sock["address"] not in row["addresses"]:
                row["addresses"].append(sock["address"])

    rows = []
    for (port, pid), row in merged.items():
        info = details.get(pid) if pid else None
        addresses = sorted(row["addresses"])
        exposed = any(not is_loopback(a) for a in addresses)
        name = (info and (info["comm"] or info["argv0"])) or row["ssName"]
        cmdline = info["cmdline"] if info else ""
        uid = info["uid"] if info else -1
        user = info.get("user", str(uid)) if info else ""
        rows.append({
            "port": port,
            "pid": pid,
            "addresses": addresses,
            "exposed": exposed,
            "wildcard": any(is_wildcard(a) for a in addresses),
            "name": name,
            "cmdline": cmdline,
            "uid": uid,
            "user": user,
            "mine": uid == self_uid,
            "system": bool(info) and (uid == 0 or uid < 1000 or pid == 1),
            "needsRoot": pid == 0 or (info is not None and uid != self_uid),
            "start": info["start"] if info else 0,
            "elapsed": info["elapsed"] if info else -1,
            "kind": classify(name, cmdline) if (info or name) else "",
        })
    rows.sort(key=lambda r: (r["port"], r["pid"]))
    return rows[:MAX_ROWS]


def scan(ss_output=None):
    if ss_output is None:
        result = subprocess.run(
            ["ss", "-tlnpH"], capture_output=True, text=True, timeout=5, check=False
        )
        if result.returncode != 0 and not result.stdout:
            raise RuntimeError(result.stderr.strip() or "ss failed")
        ss_output = result.stdout
    sockets = parse_ss(ss_output)

    with open("/proc/uptime") as f:
        uptime = float(f.read().split()[0])
    clk_tck = os.sysconf("SC_CLK_TCK")
    details = {}
    for sock in sockets:
        for proc in sock["procs"]:
            if proc["pid"] not in details:
                info = read_proc(proc["pid"], uptime, clk_tck)
                if info:
                    details[proc["pid"]] = info
    return {"uid": os.getuid(), "rows": build_rows(sockets, details, os.getuid())}


def kill(pid, start, signal_name):
    """Signal pid only if it is still the process that was listed."""
    if signal_name not in SIGNALS:
        return {"ok": False, "error": "badsignal"}
    if pid <= 1:
        return {"ok": False, "error": "refused"}
    with open("/proc/uptime") as f:
        uptime = float(f.read().split()[0])
    info = read_proc(pid, uptime, os.sysconf("SC_CLK_TCK"))
    if info is None:
        return {"ok": False, "error": "gone"}
    if info["start"] != start:
        return {"ok": False, "error": "replaced"}
    try:
        os.kill(pid, SIGNALS[signal_name])
    except ProcessLookupError:
        return {"ok": False, "error": "gone"}
    except PermissionError:
        return {"ok": False, "error": "permission"}
    except OSError as e:
        return {"ok": False, "error": e.strerror or "failed"}
    return {"ok": True}


def main(argv):
    try:
        if len(argv) == 2 and argv[1] == "scan":
            out = scan()
        elif len(argv) == 5 and argv[1] == "kill":
            out = kill(int(argv[2]), int(argv[3]), argv[4])
        else:
            print(__doc__, file=sys.stderr)
            return 2
    except (RuntimeError, OSError, ValueError, subprocess.SubprocessError) as e:
        out = {"ok": False, "error": str(e) or e.__class__.__name__, "rows": []}
    print(json.dumps(out, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
