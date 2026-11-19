"""Integration test of the root part in an unprivileged user + network namespace (`unshare -Urn`): real `ip` rules
and tables, the real nftables ruleset, a real socket of this process's cgroup getting the mark, the reroute through
the uplink, masquerade, LAN routes kept, a tailnet route kept, and the fall back to the default route when the
uplink goes away. Never touches the host network. Skipped when user namespaces or nft are not available.

python3 -I -m unittest discover -s config/netroute/tests
"""

import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from test_netroute import load  # noqa: E402

INSIDE = os.environ.get("NETROUTE_NETNS_INSIDE") == "1"


def sh(*a):
    subprocess.run(a, check=True, capture_output=True, text=True)


def out(*a):
    return subprocess.run(a, check=True, capture_output=True, text=True).stdout


def own_cgroup():
    with open("/proc/self/cgroup") as f:
        for line in f:
            if line.startswith("0::"):
                return line[3:].strip().lstrip("/")
    return ""


def can_unshare():
    if not shutil.which("unshare") or not shutil.which("nft") or not shutil.which("ip"):
        return False
    return subprocess.run(["unshare", "-Urn", "true"], capture_output=True).returncode == 0


@unittest.skipIf(INSIDE, "outer runner only")
class Outer(unittest.TestCase):
    @unittest.skipUnless(can_unshare(), "no unprivileged user + net namespaces, or no nft / ip")
    def test_in_namespace(self):
        env = dict(os.environ, NETROUTE_NETNS_INSIDE="1")
        p = subprocess.run(["unshare", "-Urn", sys.executable, "-I", os.path.abspath(__file__), "-v"],
                           env=env, capture_output=True, text=True, timeout=120)
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("OK (skipped=1)", p.stderr)      # every Inside test ran, only this outer one skipped
        inside = [m for m in dir(Inside) if m.startswith("test_")]
        self.assertEqual(p.stderr.count(" ... ok\n"), len(inside))


@unittest.skipUnless(INSIDE, "runs inside the namespace")
class Inside(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        sh("ip", "link", "set", "lo", "up")
        # eth0 = LAN (main default), usb0 = tether, ts0 = a tailnet device with Tailscale's table 52 + rule 5270
        for name, addr, gw in (("eth0", "192.0.2.10/24", "192.0.2.1"), ("usb0", "198.51.100.10/24", "198.51.100.1")):
            sh("ip", "link", "add", name, "type", "dummy")
            sh("ip", "link", "set", name, "up")
            sh("ip", "addr", "add", addr, "dev", name)
        sh("ip", "route", "add", "default", "via", "192.0.2.1", "dev", "eth0", "metric", "102")
        sh("ip", "route", "add", "default", "via", "198.51.100.1", "dev", "usb0", "metric", "200")
        sh("ip", "link", "add", "ts0", "type", "dummy")
        sh("ip", "link", "set", "ts0", "up")
        sh("ip", "addr", "add", "100.64.0.5/32", "dev", "ts0")  # privacy-ok: generic CGNAT test address
        sh("ip", "route", "add", "100.64.0.0/10", "dev", "ts0", "table", "52")  # privacy-ok: the whole CGNAT range
        sh("ip", "rule", "add", "priority", "5270", "lookup", "52")
        sysfs = os.path.join(cls.tmp, "net")
        for n in ("eth0", "usb0", "ts0", "lo"):
            os.makedirs(os.path.join(sysfs, n))
        conf = os.path.join(cls.tmp, "netroute.conf")
        with open(conf, "w") as f:
            f.write("eth0 lan\nusb0 tether\n")
        os.environ.update({"NETROUTE_SYSFS_NET": sysfs, "NETROUTE_CONF": conf,
                           "NETROUTE_STATE_DIR": os.path.join(cls.tmp, "state")})
        cls.nr = load()
        cls.cg = own_cgroup()
        # this process's own cgroup stands in for the tether slice
        level = cls.cg.count("/") + 1
        cls.nr.CG_LEVEL = level
        cls.nr.find_slices = lambda cgroot: [("tether", cls.cg, 1)]
        cls.root = cls.nr.Root()
        cls.root.sync_rules()
        cls.root.sync_tables(force=True)
        cls.root.sync_nft(force=True)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def route(self, dst, mark=None):
        a = ["ip", "route", "get", dst] + (["mark", mark] if mark else [])
        return out(*a)

    def test_1_marked_uses_tether(self):
        r = self.route("203.0.113.5", "0x02000000")
        self.assertIn("dev usb0", r)
        self.assertIn("dev eth0", self.route("203.0.113.5"))

    def test_2_lan_and_tailnet_kept(self):
        self.assertIn("dev eth0", self.route("192.0.2.50", "0x02000000"))
        self.assertIn("dev ts0", self.route("100.100.1.1", "0x02000000"))  # privacy-ok: made-up tailnet address

    def test_3_socket_in_cgroup_is_marked_and_masqueraded(self):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.sendto(b"x", ("203.0.113.5", 9))
        s.close()
        rules = out("nft", "list", "table", "inet", "netroute")
        mark_line = [l for l in rules.splitlines() if "socket cgroupv2" in l and "meta mark set" in l][0]
        masq_line = [l for l in rules.splitlines() if "masquerade" in l][0]
        self.assertNotIn("packets 0 ", mark_line)
        self.assertNotIn("packets 0 ", masq_line)

    def test_3b_strict_rp_filter_passes_with_restored_mark(self):
        for k in ("all", "usb0"):
            with open("/proc/sys/net/ipv4/conf/%s/rp_filter" % k, "w") as f:
                f.write("1")                                  # what ufw sets
        with open("/proc/sys/net/ipv4/conf/all/src_valid_mark", "w") as f:
            f.write("0")
        self.root.sync_sysctl()
        with open("/proc/sys/net/ipv4/conf/all/src_valid_mark") as f:
            self.assertEqual(f.read().strip(), "1")
        # a reply from the internet arriving on the tether: dropped without the mark, accepted with it
        bad = subprocess.run(["ip", "route", "get", "198.51.100.10", "from", "203.0.113.5", "iif", "usb0"],
                             capture_output=True, text=True)
        self.assertNotEqual(bad.returncode, 0)
        self.assertIn("local 198.51.100.10", self.route_in("0x02000000"))
        self.assertIn("ct mark & 0x0f000000 == 0x02000000", out("nft", "list", "chain", "inet", "netroute",
                                                                 "prerouting"))

    def route_in(self, mark):
        return out("ip", "route", "get", "198.51.100.10", "from", "203.0.113.5", "iif", "usb0", "mark", mark)

    def test_3c_flap_restores_table(self):
        # the kernel flushes a device's routes from every table when it loses its last address
        self.assertIn("default via 198.51.100.1", out("ip", "route", "show", "table", "1002"))
        sh("ip", "addr", "del", "198.51.100.10/24", "dev", "usb0")
        self.assertEqual(out("ip", "route", "show", "table", "1002").strip(), "")
        sh("ip", "addr", "add", "198.51.100.10/24", "dev", "usb0")            # same lease again
        sh("ip", "route", "add", "default", "via", "198.51.100.1", "dev", "usb0", "metric", "200")
        self.assertEqual(out("ip", "route", "show", "table", "1002").strip(), "")
        self.root.sync_tables()                                              # a normal tick, not forced
        self.assertIn("default via 198.51.100.1", out("ip", "route", "show", "table", "1002"))
        self.assertIn("dev usb0", self.route("203.0.113.5", "0x02000000"))

    def test_3d_missing_nft_table_is_reloaded(self):
        sh("nft", "delete", "table", "inet", "netroute")
        self.root.sync_nft()
        self.assertIn("netroute", out("nft", "list", "tables"))

    def test_3e_ipv6_without_default_is_unreachable(self):
        if not self.nr.ipv6_enabled():
            self.skipTest("no IPv6 in this namespace")
        self.root.sync_tables()
        self.assertIn("unreachable default", out("ip", "-6", "route", "show", "table", "1002"))
        self.assertIn("unreachable default", out("ip", "-6", "route", "show", "table", "1001"))
        self.assertEqual(out("ip", "-6", "route", "show", "table", "1003").strip(), "")   # wifi: absent, falls through
        r = subprocess.run(["ip", "-6", "route", "get", "2001:db8::1", "mark", "0x02000000"],  # privacy-ok: documentation prefix
                           capture_output=True, text=True)
        self.assertNotEqual(r.returncode, 0)                                 # unreachable, not another uplink

    def test_3f_settled_tables_are_not_rewritten(self):
        if not self.nr.ipv6_enabled():
            self.skipTest("no IPv6 in this namespace")
        calls = []
        real = self.root.ip
        self.root.ip = lambda args: calls.append(args)
        try:
            self.root.sync_tables()
            self.root.sync_tables()
        finally:
            self.root.ip = real
        self.assertEqual(calls, [])                                          # the kernel shows `unreachable` on lo

    def v6_connect(self, addr, timeout=1.5):
        s = socket.socket(socket.AF_INET6, socket.SOCK_STREAM)
        s.settimeout(timeout)
        t = time.monotonic()
        try:
            s.connect((addr, 80, 0, 0))
            return "connected", time.monotonic() - t
        except socket.timeout:
            return "timeout", time.monotonic() - t        # the SYN was sent: not rejected
        except OSError as e:
            return e.errno, time.monotonic() - t
        finally:
            s.close()

    def test_3g_v6_reject_is_fast_and_keeps_exemptions(self):
        if not self.nr.ipv6_enabled():
            self.skipTest("no IPv6 in this namespace")
        sh("ip", "-6", "addr", "add", "2001:db8::10/64", "dev", "eth0", "nodad")
        sh("ip", "-6", "route", "add", "default", "via", "2001:db8::1", "dev", "eth0")
        sh("ip", "-6", "addr", "add", "fd00:1::10/64", "dev", "eth0", "nodad")           # a ULA LAN
        sh("ip", "-6", "addr", "add", "fd7a:115c:a1e0::5/128", "dev", "ts0", "nodad")    # tailnet device
        sh("ip", "-6", "route", "add", "fd7a:115c:a1e0::/48", "dev", "ts0", "table", "52")
        sh("ip", "-6", "rule", "add", "priority", "5270", "lookup", "52")
        sh("ip", "-6", "route", "add", "2001:db8:aaaa::/48", "dev", "eth0")             # a global LAN prefix in main
        self.root.sync_rules()
        self.root.sync_tables()
        self.root.sync_nft()
        self.assertIn("tether", self.root.v6_block)
        self.assertIn("2001:db8:aaaa::/48", self.root.v6_direct)
        why, secs = self.v6_connect("2001:db8:ffff::9")                      # global, only via the default route
        self.assertEqual(why, 101, why)                                      # ENETUNREACH, not a 2 min hang
        self.assertLess(secs, 2.0)                                           # (the first SYN's retransmit, 1 s)
        for addr in ("fd7a:115c:a1e0::9", "fd00:1::9", "2001:db8:aaaa::9"):    # tailnet, ULA, global prefix in main
            self.assertEqual(self.v6_connect(addr)[0], "timeout", addr)
        self.assertIn("dev usb0", self.route("203.0.113.5", "0x02000000"))   # IPv4 over the slot still works
        self.assertIn("socket cgroupv2", out("nft", "list", "chain", "inet", "netroute", "v6reject"))

    def test_3h_vpn_removes_rules_and_table(self):
        sysfs = os.environ["NETROUTE_SYSFS_NET"]
        os.makedirs(os.path.join(sysfs, "wg0-mullvad"))
        try:
            self.root.sync_rules()
            self.root.sync_nft()
            self.assertNotIn("0xf000000", out("ip", "rule", "show"))
            self.assertNotIn("netroute", out("nft", "list", "tables"))
            self.assertIn("lookup 52", out("ip", "rule", "show"))
        finally:
            os.rmdir(os.path.join(sysfs, "wg0-mullvad"))
        self.root.sync_rules()
        self.root.sync_nft()
        self.assertIn("0xf000000", out("ip", "rule", "show"))
        self.assertIn("netroute", out("nft", "list", "tables"))

    def test_4_down_uplink_falls_back(self):
        sh("ip", "route", "del", "default", "via", "198.51.100.1", "dev", "usb0")
        sh("ip", "addr", "flush", "dev", "usb0")
        self.root.sync_tables()
        self.assertEqual(out("ip", "route", "show", "table", "1002").strip(), "")
        self.assertIn("dev eth0", self.route("203.0.113.5", "0x02000000"))

    def test_5_down_removes_everything(self):
        self.root.down()
        self.assertNotIn("netroute", out("nft", "list", "tables"))
        self.assertNotIn("0xf000000", out("ip", "rule", "show"))
        self.assertIn("lookup 52", out("ip", "rule", "show"))


if __name__ == "__main__":
    unittest.main()
