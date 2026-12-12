import os
import subprocess
import sys
import time
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import ports  # noqa: E402

SS = """\
LISTEN 0      511          0.0.0.0:3000       0.0.0.0:*    users:(("node",pid=4242,fd=19))
LISTEN 0      511             [::]:3000          [::]:*    users:(("node",pid=4242,fd=20))
LISTEN 0      4096       127.0.0.1:5432       0.0.0.0:*
LISTEN 0      4096      127.0.0.53%lo:53      0.0.0.0:*
LISTEN 0      128            [::1]:631           [::]:*    users:(("cupsd",pid=900,fd=7))
LISTEN 0      128                *:8080             *:*    users:(("we\\"ird",pid=77,fd=3),("we\\"ird",pid=78,fd=3))
this is not a socket line
LISTEN 0 1 bad-address:abc 0.0.0.0:*
"""


class ParseSs(unittest.TestCase):
    def test_addresses(self):
        self.assertEqual(ports.split_address("0.0.0.0:80"), ("0.0.0.0", 80))
        self.assertEqual(ports.split_address("*:80"), ("0.0.0.0", 80))
        self.assertEqual(ports.split_address("[::]:80"), ("::", 80))
        self.assertEqual(ports.split_address("[::1]:631"), ("::1", 631))
        self.assertEqual(ports.split_address("127.0.0.53%lo:53"), ("127.0.0.53", 53))
        self.assertIsNone(ports.split_address("nonsense"))
        self.assertIsNone(ports.split_address("1.2.3.4:99999"))
        self.assertIsNone(ports.split_address("1.2.3.4:0"))

    def test_parse_skips_garbage(self):
        socks = ports.parse_ss(SS)
        self.assertEqual([s["port"] for s in socks], [3000, 3000, 5432, 53, 631, 8080])

    def test_process_column(self):
        socks = ports.parse_ss(SS)
        self.assertEqual(socks[0]["procs"], [{"name": "node", "pid": 4242}])
        self.assertEqual(socks[2]["procs"], [])
        self.assertEqual([p["pid"] for p in socks[5]["procs"]], [77, 78])
        self.assertEqual(socks[5]["procs"][0]["name"], 'we"ird')


class BuildRows(unittest.TestCase):
    def rows(self):
        details = {
            4242: dict(uid=1000, comm="node", argv0="node", cmdline="node /app/vite.js", start=5, elapsed=61),
            900: dict(uid=0, comm="cupsd", argv0="cupsd", cmdline="/usr/bin/cupsd -l", start=6, elapsed=99999),
        }
        return ports.build_rows(ports.parse_ss(SS), details, 1000)

    def test_merge_addresses_and_exposure(self):
        node = [r for r in self.rows() if r["pid"] == 4242]
        self.assertEqual(len(node), 1)
        self.assertEqual(node[0]["addresses"], ["0.0.0.0", "::"])
        self.assertTrue(node[0]["exposed"])
        self.assertTrue(node[0]["mine"])
        self.assertFalse(node[0]["needsRoot"])
        self.assertEqual(node[0]["kind"], "vite")

    def test_loopback_only(self):
        cups = [r for r in self.rows() if r["pid"] == 900][0]
        self.assertFalse(cups["exposed"])
        self.assertTrue(cups["system"])
        self.assertTrue(cups["needsRoot"])

    def test_unattributed_socket_needs_root(self):
        pg = [r for r in self.rows() if r["port"] == 5432][0]
        self.assertEqual(pg["pid"], 0)
        self.assertTrue(pg["needsRoot"])
        self.assertFalse(pg["mine"])

    def test_empty(self):
        self.assertEqual(ports.build_rows([], {}, 1000), [])


class Classify(unittest.TestCase):
    def test_kinds(self):
        c = ports.classify
        self.assertEqual(c("node", "node server.js"), "node")
        self.assertEqual(c("node", "node /x/node_modules/.bin/vite --port 5173"), "vite")
        self.assertEqual(c("python3", "python3 -m http.server"), "python")
        self.assertEqual(c("docker-proxy", ""), "docker")
        self.assertEqual(c("postgres", "postgres -D /var/lib/postgres/data"), "postgres")
        self.assertEqual(c("sshd", "sshd: /usr/bin/sshd -D"), "")


class RealProc(unittest.TestCase):
    def test_read_own_process(self):
        with open("/proc/uptime") as f:
            uptime = float(f.read().split()[0])
        info = ports.read_proc(os.getpid(), uptime, os.sysconf("SC_CLK_TCK"))
        self.assertIsNotNone(info)
        self.assertEqual(info["uid"], os.getuid())
        self.assertTrue(info["user"])
        self.assertIn("python", info["cmdline"].lower() + info["comm"].lower())
        self.assertGreaterEqual(info["elapsed"], 0)

    def test_missing_pid(self):
        self.assertIsNone(ports.read_proc(2 ** 22 + 12345, 1.0, 100))


class Kill(unittest.TestCase):
    def spawn(self):
        p = subprocess.Popen(["sleep", "60"])
        time.sleep(0.05)
        with open("/proc/uptime") as f:
            up = float(f.read().split()[0])
        info = ports.read_proc(p.pid, up, os.sysconf("SC_CLK_TCK"))
        return p, info["start"]

    def test_term(self):
        p, start = self.spawn()
        self.assertEqual(ports.kill(p.pid, start, "TERM"), {"ok": True})
        p.wait(timeout=5)
        self.assertEqual(p.returncode, -15)

    def test_kill(self):
        p, start = self.spawn()
        self.assertEqual(ports.kill(p.pid, start, "KILL"), {"ok": True})
        p.wait(timeout=5)
        self.assertEqual(p.returncode, -9)

    def test_refuses_reused_pid(self):
        p, start = self.spawn()
        try:
            self.assertEqual(ports.kill(p.pid, start + 1, "TERM")["error"], "replaced")
            self.assertIsNone(p.poll())
        finally:
            p.kill()
            p.wait()

    def test_refuses_pid_1_and_bad_signal(self):
        self.assertEqual(ports.kill(1, 0, "TERM")["error"], "refused")
        self.assertEqual(ports.kill(os.getpid(), 0, "HUP")["error"], "badsignal")

    def test_gone(self):
        self.assertEqual(ports.kill(2 ** 22 + 12345, 0, "TERM")["error"], "gone")

    def test_not_permitted(self):
        # Any process we do not own: pid 2 (kthreadd) is root's and always there.
        if os.getuid() == 0 or not os.path.exists("/proc/2"):
            self.skipTest("needs a root-owned process and a non-root user")
        with open("/proc/uptime") as f:
            up = float(f.read().split()[0])
        info = ports.read_proc(2, up, os.sysconf("SC_CLK_TCK"))
        self.assertEqual(ports.kill(2, info["start"], "TERM")["error"], "permission")


class Cli(unittest.TestCase):
    def test_scan_runs(self):
        out = subprocess.run(
            [sys.executable, "-I", os.path.join(os.path.dirname(__file__), "..", "ports.py"), "scan"],
            capture_output=True, text=True, check=True,
        ).stdout
        import json
        data = json.loads(out)
        self.assertIn("rows", data)
        self.assertEqual(data["uid"], os.getuid())


if __name__ == "__main__":
    unittest.main()
