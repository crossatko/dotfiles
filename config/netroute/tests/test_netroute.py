"""Unit tests of config/netroute/bin/netroute (pure logic, fixtures, fake programs). No root, no host changes.

python3 -I -m unittest discover -s config/netroute/tests
"""

import importlib.machinery
import importlib.util
import json
import os
import stat
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
BIN = os.path.join(HERE, "..", "bin", "netroute")


def load():
    loader = importlib.machinery.SourceFileLoader("netroute", BIN)
    spec = importlib.util.spec_from_loader("netroute", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


nr = load()


def write(path, text, mode=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    if mode:
        os.chmod(path, mode)


def fake_iface(sysfs, name, driver=None, wireless=False, virtual=False, type_="1", uevent=""):
    d = os.path.join(sysfs, name)
    write(os.path.join(d, "type"), type_ + "\n")
    write(os.path.join(d, "uevent"), uevent)
    if wireless:
        os.makedirs(os.path.join(d, "wireless"))
    if not virtual:
        dev = os.path.join(sysfs, "_devices", name)
        os.makedirs(dev)
        if driver:
            drv = os.path.join(sysfs, "_drivers", driver)
            os.makedirs(drv, exist_ok=True)
            os.symlink(drv, os.path.join(dev, "driver"))
        os.symlink(dev, os.path.join(d, "device"))


class Slots(unittest.TestCase):
    def test_marks_tables(self):
        self.assertEqual(nr.mark_of("lan"), 0x01000000)
        self.assertEqual(nr.mark_of("tether"), 0x02000000)
        self.assertEqual(nr.table_of("wifi"), 1003)
        for id_ in nr.SLOTS:
            m = nr.mark_of(id_)
            self.assertEqual(m & ~nr.MARK_MASK, 0)
            self.assertEqual(m & 0x00FF0000, 0, "Tailscale's mark bits")
            self.assertNotEqual(m, 0x6D6F6C65 & nr.MARK_MASK, "Mullvad's mark")


class Rules(unittest.TestCase):
    def test_parse(self):
        r = nr.parse_rules({"rules": {"steam": "tether", "brave": "lan", "bad name": "lan", "x": "nope",
                                      "../x": "lan", "zsh": "lan", "firefox": 3}})
        self.assertEqual(r, {"steam": "tether", "brave": "lan"})
        self.assertEqual(nr.parse_rules(None), {})
        self.assertEqual(nr.parse_rules({"rules": []}), {})

    def test_published_only_own_files(self):
        with tempfile.TemporaryDirectory() as t:
            uid = os.getuid()
            write(os.path.join(t, str(uid), "netroute", "rules.json"), json.dumps({"rules": {"steam": "wifi"}}))
            # a file in another uid's dir that this uid owns is ignored
            write(os.path.join(t, str(uid + 1), "netroute", "rules.json"), json.dumps({"rules": {"x": "lan"}}))
            self.assertEqual(nr.published_rules(t), {uid: {"steam": "wifi"}})

    def test_read_json_refuses_odd_files(self):
        with tempfile.TemporaryDirectory() as t:
            fifo = os.path.join(t, "fifo")
            os.mkfifo(fifo)
            self.assertIsNone(nr.read_json(fifo))              # would block a plain open()
            good = os.path.join(t, "good.json")
            write(good, '{"rules": {}}')
            link = os.path.join(t, "link.json")
            os.symlink(good, link)
            self.assertIsNone(nr.read_json(link))
            self.assertEqual(nr.read_json(good, owner=os.getuid()), {"rules": {}})
            self.assertIsNone(nr.read_json(good, owner=os.getuid() + 1))
            big = os.path.join(t, "big.json")
            write(big, '{"x": "' + "a" * nr.RULES_MAX + '"}')
            self.assertIsNone(nr.read_json(big))
            deep = os.path.join(t, "deep.json")
            write(deep, "[" * 50000 + "]" * 50000)
            self.assertIsNone(nr.read_json(deep))


class Uplinks(unittest.TestCase):
    def test_classify_and_assign(self):
        with tempfile.TemporaryDirectory() as t:
            fake_iface(t, "eth0", driver="r8169")
            fake_iface(t, "eth1", driver="igc")
            fake_iface(t, "usb0", driver="rndis_host")
            fake_iface(t, "wlan0", driver="iwlwifi", wireless=True)
            fake_iface(t, "wwan0", driver="foo", uevent="DEVTYPE=wwan\n")
            fake_iface(t, "docker0", virtual=True)
            fake_iface(t, "lo", virtual=True, type_="772")
            fake_iface(t, "tailscale0", virtual=True, type_="65534")
            kinds = {n: nr.classify(n, t) for n in os.listdir(t) if not n.startswith("_")}
            self.assertEqual(kinds, {"eth0": "lan", "eth1": "lan", "usb0": "tether", "wlan0": "wifi",
                                     "wwan0": "tether", "docker0": None, "lo": None, "tailscale0": None})
            ids = nr.assign_ids({k: v for k, v in kinds.items() if v}, {})
            self.assertEqual(ids, {"eth0": "lan", "eth1": "lan2", "usb0": "tether", "wwan0": "tether2",
                                   "wlan0": "wifi"})

    def test_override_wins(self):
        ids = nr.assign_ids({"eth0": "lan", "eth1": "lan"}, nr.read_conf("eth1 lan  # the fast one\nbogus x\n"))
        self.assertEqual(ids, {"eth1": "lan", "eth0": "lan2"})

    def test_renamed_tether_keeps_id(self):
        a = nr.assign_ids({"eth0": "lan", "usb0": "tether"}, {})
        b = nr.assign_ids({"eth0": "lan", "enp0s20u3": "tether"}, {})
        self.assertEqual(a["usb0"], "tether")
        self.assertEqual(b["enp0s20u3"], "tether")


MAIN4 = [
    {"dst": "default", "gateway": "198.51.100.1", "dev": "usb0", "protocol": "dhcp", "prefsrc": "198.51.100.10",
     "metric": 101, "flags": []},
    {"dst": "default", "gateway": "192.0.2.1", "dev": "eth0", "protocol": "dhcp", "prefsrc": "192.0.2.10",
     "metric": 102, "flags": []},
    {"dst": "192.0.2.0/24", "dev": "eth0", "protocol": "kernel", "scope": "link", "prefsrc": "192.0.2.10",
     "metric": 102, "flags": []},
    {"dst": "198.51.100.0/24", "dev": "usb0", "protocol": "kernel", "scope": "link", "prefsrc": "198.51.100.10",
     "metric": 101, "flags": []},
    {"dst": "172.17.0.0/16", "dev": "docker0", "protocol": "kernel", "scope": "link", "flags": ["linkdown"]},  # privacy-ok: Docker's default bridge
]


class Tables(unittest.TestCase):
    def test_routes_of_one_link(self):
        r = nr.table_routes(MAIN4, "usb0")
        self.assertEqual(r, [
            ["198.51.100.0/24", "dev", "usb0", "src", "198.51.100.10", "metric", "101"],
            ["default", "via", "198.51.100.1", "dev", "usb0", "src", "198.51.100.10", "metric", "101"],
        ])

    def test_down_uplink_is_empty(self):
        t = nr.desired_tables({"eth0": "lan"}, MAIN4, [])
        self.assertEqual(t[1002], {"4": [], "6": []})        # tether absent: falls through to main
        self.assertEqual(len(t[1001]["4"]), 2)
        self.assertEqual(set(t), {1001 + i for i in range(len(nr.SLOTS))})
        cmds = nr.table_cmds(1002, "4", [])
        self.assertEqual(cmds, [["-4", "route", "flush", "table", "1002"]])

    def test_rule_cmds(self):
        cmds = nr.rule_cmds([], "4")
        self.assertEqual(len(cmds), 2 * len(nr.SLOTS))
        self.assertIn(["-4", "rule", "add", "priority", "5300", "fwmark", "0x2000000/0xf000000", "lookup", "main",
                       "suppress_prefixlength", "0"], cmds)
        self.assertIn(["-4", "rule", "add", "priority", "5310", "fwmark", "0x2000000/0xf000000", "lookup", "1002"],
                      cmds)
        existing = [{"priority": 5300, "fwmark": "0x2000000", "fwmask": "0xf000000", "table": "main"},
                    {"priority": 5310, "fwmark": "0x2000000", "fwmask": "0xf000000", "table": "1002"},
                    {"priority": 5270, "table": "52"}]
        self.assertEqual(len(nr.rule_cmds(existing, "4")), 2 * len(nr.SLOTS) - 2)
        dels = nr.rule_del_cmds(existing, "6")
        self.assertEqual(dels, [["-6", "rule", "del", "priority", "5300", "fwmark", "0x2000000/0xf000000"],
                                ["-6", "rule", "del", "priority", "5310", "fwmark", "0x2000000/0xf000000"]])

    def test_rules_after_tailscale(self):
        self.assertGreater(nr.PRIO_LOCAL, 5270)
        self.assertLess(nr.PRIO_TABLE, 32766)


class Nft(unittest.TestCase):
    def test_render(self):
        rel = nr.slice_rel(1000, "tether")
        text = nr.render_nft([("tether", rel, 1)])
        self.assertIn('socket cgroupv2 level 5 "user.slice/user-1000.slice/user@1000.service/netroute.slice/'
                      'netroute-tether.slice" meta mark set meta mark & 0xf0ffffff | 0x02000000', text)
        self.assertIn("masquerade", text)
        self.assertIn("ct mark set ct mark & 0xf0ffffff | 0x02000000", text)
        self.assertIn("ct mark & 0x0f000000 == 0x02000000 meta mark set meta mark & 0xf0ffffff | 0x02000000", text)
        self.assertTrue(text.startswith("table inet netroute\ndelete table inet netroute\n"))
        self.assertEqual(rel.count("/") + 1, nr.CG_LEVEL)

    def test_find_slices(self):
        with tempfile.TemporaryDirectory() as t:
            os.makedirs(os.path.join(t, nr.slice_rel(1000, "wifi")))
            os.makedirs(os.path.join(t, nr.user_base(1001)))
            s = nr.find_slices(t)
            self.assertEqual([(i, r) for i, r, _ in s], [("wifi", nr.slice_rel(1000, "wifi"))])


def P(ppid, uid, names, cg):
    return {"ppid": ppid, "uid": uid, "names": set(names), "cgroup": cg}


SESSION = "/user.slice/user-1000.slice/session-2.scope"
APPSCOPE = "/user.slice/user-1000.slice/user@1000.service/app.slice/app-brave-1.scope"


class Moves(unittest.TestCase):
    def procs(self):
        return {
            1: P(0, 0, ["systemd"], "/init.scope"),
            100: P(1, 1000, ["Hyprland"], SESSION),
            200: P(100, 1000, ["steam"], SESSION),
            201: P(200, 1000, ["steamwebhelper"], SESSION),
            202: P(201, 1000, ["steamwebhelper"], SESSION),
            300: P(1, 1000, ["brave"], APPSCOPE),
            400: P(100, 1000, ["kitty"], SESSION),
            500: P(1, 1001, ["steam"], "/user.slice/user-1001.slice/session-5.scope"),
            600: P(1, 1000, ["systemd"], "/user.slice/user-1000.slice/user@1000.service/init.scope"),
            700: P(1, 1000, ["steam"], "/system.slice/foo.service"),
        }

    def test_in_with_children(self):
        rules = {1000: {"steam": "tether", "brave": "lan"}}
        m = nr.plan_moves(self.procs(), rules, {}, {})
        leaf = nr.leaf_rel(1000, "tether", "steam")
        self.assertEqual(m, [(200, leaf, "in"), (201, leaf, "in"), (202, leaf, "in"),
                             (300, nr.leaf_rel(1000, "lan", "brave"), "in")])

    def test_already_in_leaf_stays(self):
        procs = self.procs()
        leaf = "/" + nr.leaf_rel(1000, "tether", "steam")
        for p in (200, 201, 202):
            procs[p]["cgroup"] = leaf
        procs[203] = P(1, 1000, ["reaper"], leaf)     # reparented child: still the app's
        procs[204] = P(202, 1000, ["firefox"], leaf)  # another app started inside: inherits
        m = nr.plan_moves(procs, {1000: {"steam": "tether", "firefox": "wifi"}}, {}, {})
        self.assertEqual(m, [])

    def test_switch_and_back(self):
        procs = self.procs()
        leaf = "/" + nr.leaf_rel(1000, "tether", "steam")
        for p in (200, 201, 202):
            procs[p]["cgroup"] = leaf
        procs[203] = P(1, 1000, ["reaper"], leaf)
        m = nr.plan_moves(procs, {1000: {"steam": "wifi"}}, {}, {})
        self.assertEqual([x[2] for x in m], ["switch"] * 4)
        self.assertTrue(all(x[1] == nr.leaf_rel(1000, "wifi", "steam") for x in m))
        homes = {200: SESSION.lstrip("/")}
        app_homes = {(1000, "steam"): "user.slice/user-1000.slice/session-9.scope"}
        m = nr.plan_moves(procs, {}, homes, app_homes)
        self.assertEqual(m, [(200, SESSION.lstrip("/"), "back"), (201, SESSION.lstrip("/"), "back"),
                             (202, SESSION.lstrip("/"), "back"),
                             (203, "user.slice/user-1000.slice/session-9.scope", "back")])

    def test_parse_leaf(self):
        self.assertEqual(nr.parse_leaf(nr.leaf_rel(1000, "lan", "brave")), (1000, "lan", "brave"))
        self.assertIsNone(nr.parse_leaf(nr.holder_rel(1000, "lan") + "/holder"))
        self.assertIsNone(nr.parse_leaf(nr.leaf_rel(1000, "lan", "brave").replace("user@1000", "user@1001")))

    def test_read_proc(self):
        with tempfile.TemporaryDirectory() as t:
            d = os.path.join(t, "42")
            write(os.path.join(d, "status"), "Name:\tsteamwebhelper\nPPid:\t7\nUid:\t1000\t1000\t1000\t1000\n")
            write(os.path.join(d, "cgroup"), "0::" + SESSION + "\n")
            with open(os.path.join(d, "cmdline"), "wb") as f:
                f.write(b"/home/user/.steam/steamwebhelper\0--x\0")
            os.symlink("/opt/x/steamwebhelper (deleted)", os.path.join(d, "exe"))
            write(os.path.join(d, "stat"), "42 (steam web) S 7 42 42 0 -1 0 0 0 0 0 0 0 0 0 20 0 30 0 "
                  "123456 1 2 3\n")
            p = nr.read_proc(t, "42")
            self.assertEqual(p, {"ppid": 7, "uid": 1000, "names": {"steamwebhelper"}, "cgroup": SESSION,
                                 "start": "123456"})
            self.assertEqual(set(nr.scan(t)), {42})
            # setuid: effective uid differs -> not the user's process
            write(os.path.join(d, "status"), "Name:\tpasswd\nPPid:\t7\nUid:\t1000\t0\t0\t0\n")
            self.assertEqual(nr.read_proc(t, "42")["uid"], -1)

    def test_spine_never_moves(self):
        procs = {
            50: P(1, 1000, ["session-supervi", "session-supervisor.sh"], SESSION),
            60: P(50, 1000, ["start-hyprland"], SESSION),
            100: P(60, 1000, ["Hyprland"], SESSION),
            200: P(100, 1000, ["steam"], SESSION),
        }
        self.assertEqual(nr.session_critical(procs), {50, 60, 100})
        # a rule naming the starter script would otherwise pull Hyprland and everything below it along
        m = nr.plan_moves(procs, {1000: {"session-supervisor.sh": "lan", "steam": "tether"}}, {}, {})
        self.assertEqual(m, [(200, nr.leaf_rel(1000, "tether", "steam"), "in")])

    def test_only_from_session_and_app_scopes(self):
        procs = {
            200: P(1, 1000, ["steam"], "/user.slice/user-1000.slice/user@1000.service/app.slice/steam.service"),
            201: P(1, 1000, ["steam"], APPSCOPE),
        }
        m = nr.plan_moves(procs, {1000: {"steam": "lan"}}, {}, {})
        self.assertEqual([x[0] for x in m], [201])


class Hardening(unittest.TestCase):
    def test_v6_unreachable_only_with_v4(self):
        main6 = [{"dst": "2001:db8::/64", "dev": "usb0", "metric": 100}]     # privacy-ok: documentation prefix
        t = nr.desired_tables({"eth0": "lan", "usb0": "tether"}, MAIN4, main6)
        self.assertEqual(t[1002]["6"][-1], ["unreachable", "default", "metric", "4096"])
        self.assertEqual(t[1001]["6"], [nr.UNREACHABLE_V6])                   # lan: IPv4 only, no IPv6 at all
        self.assertEqual(t[1003], {"4": [], "6": []})                         # wifi absent: falls through
        main6.append({"dst": "default", "gateway": "fe80::1", "dev": "usb0", "metric": 100})
        t = nr.desired_tables({"usb0": "tether"}, MAIN4, main6)
        self.assertNotIn(nr.UNREACHABLE_V6, t[1002]["6"])

    def test_tables_match_kernel(self):
        want = [["198.51.100.0/24", "dev", "usb0", "metric", "101"],
                ["default", "via", "198.51.100.1", "dev", "usb0", "metric", "101"], nr.UNREACHABLE_V6]
        kernel = [{"dst": "198.51.100.0/24", "dev": "usb0", "metric": 101},
                  {"dst": "default", "gateway": "198.51.100.1", "dev": "usb0", "metric": 101},
                  {"type": "unreachable", "dst": "default", "metric": 4096}]
        self.assertTrue(nr.tables_match(kernel, want))
        self.assertFalse(nr.tables_match(kernel[:2], want))                  # flushed by the kernel
        self.assertFalse(nr.tables_match([], want))
        self.assertTrue(nr.tables_match([], []))

    def test_unreachable_route_matches_kernel_json(self):
        kernel = [{"type": "unreachable", "dst": "default", "dev": "lo", "metric": 4096, "flags": [], "pref": "medium"}]
        self.assertTrue(nr.tables_match(kernel, [nr.UNREACHABLE_V6]))

    def test_v6_reject_rules(self):
        direct = nr.v6_direct_prefixes(
            [{"dst": "default", "gateway": "fe80::1", "dev": "eth0"}, {"dst": "2001:db8:aaaa::/48", "dev": "eth0"},
             {"dst": "fe80::/64", "dev": "eth0"}, {"dst": "bad", "dev": "x"}, {"dst": "2001:db8::5", "dev": "x"}],
            [{"dst": "fd7a:115c:a1e0::/48", "dev": "ts0"}])
        self.assertEqual(direct, ["2001:db8::5/128", "2001:db8:aaaa::/48", "fd7a:115c:a1e0::/48", "fe80::/64"])
        rel = nr.slice_rel(1000, "tether")
        text = nr.render_nft([("tether", rel, 1), ("lan", nr.slice_rel(1000, "lan"), 2)], ("tether",), direct)
        self.assertIn("elements = { 2001:db8::5/128,", text)
        self.assertEqual(text.count("reject with icmpv6 no-route"), 1)        # only the slot with a v6 block
        self.assertIn("hook output priority -200", text)
        self.assertNotIn("no-route", nr.render_nft([("tether", rel, 1)]))

    def test_vpn_and_ipv6_detection(self):
        with tempfile.TemporaryDirectory() as t:
            sysfs = os.path.join(t, "net")
            os.makedirs(os.path.join(sysfs, "eth0"))
            os.environ["NETROUTE_SYSFS_NET"] = sysfs
            os.environ["NETROUTE_IF_INET6"] = os.path.join(t, "if_inet6")
            os.environ["NETROUTE_IPV6_DISABLE"] = os.path.join(t, "disable_ipv6")
            try:
                self.assertFalse(nr.vpn_active())
                os.makedirs(os.path.join(sysfs, "wg0-mullvad"))
                self.assertTrue(nr.vpn_active())
                self.assertEqual(nr.families(), ("4",))                      # no if_inet6
                write(os.path.join(t, "if_inet6"), "")
                self.assertEqual(nr.families(), ("4", "6"))
                write(os.path.join(t, "disable_ipv6"), "1\n")
                self.assertEqual(nr.families(), ("4",))
            finally:
                for k in ("NETROUTE_SYSFS_NET", "NETROUTE_IF_INET6", "NETROUTE_IPV6_DISABLE"):
                    del os.environ[k]

    def test_move_back_when_pid_changes_after_write(self):
        with tempfile.TemporaryDirectory() as t:
            cg = os.path.join(t, "cg")
            src = "user.slice/user-1000.slice/session-1.scope"
            leaf = nr.leaf_rel(1000, "tether", "steam")
            for rel in (src, leaf):
                write(os.path.join(cg, rel, "cgroup.procs"), "")
            info = {"ppid": 100, "uid": 1000, "names": {"steam"}, "cgroup": "/" + src, "start": "1"}
            seen = []

            def fake_read(proc, pid):
                seen.append(pid)
                return dict(info, start="1" if len(seen) < 2 else "2")       # pre-check, then after the write

            saved = (nr.scan, nr.read_proc, nr.published_rules)
            nr.scan = lambda proc: {42: dict(info)}
            nr.read_proc = fake_read
            nr.published_rules = lambda d: {1000: {"steam": "tether"}}
            try:
                r = nr.Root()
                r.cgroot, r.state_dir = cg, os.path.join(t, "state")
                r.move_procs()
            finally:
                nr.scan, nr.read_proc, nr.published_rules = saved
            with open(os.path.join(cg, src, "cgroup.procs")) as f:
                self.assertEqual(f.read(), "42")                              # put back
            self.assertNotIn(42, r.homes)


class Status(unittest.TestCase):
    def test_status_json(self):
        with tempfile.TemporaryDirectory() as t:
            sysfs = os.path.join(t, "net")
            fake_iface(sysfs, "eth0", driver="r8169")
            fake_iface(sysfs, "usb0", driver="cdc_ncm")
            fakebin = os.path.join(t, "bin")
            write(os.path.join(fakebin, "ip"), "#!/bin/bash\n"
                  "case \"$*\" in\n"
                  "  *'route show default'*) echo '%s' ;;\n"
                  "  *'link show'*) echo '[{\"ifname\":\"eth0\",\"operstate\":\"UP\"},{\"ifname\":\"usb0\",\"operstate\":\"UP\"}]' ;;\n"
                  "  *) echo '[]' ;;\n"
                  "esac\n" % json.dumps([r for r in MAIN4 if r["dst"] == "default"]), 0o755)
            write(os.path.join(fakebin, "nmcli"), "#!/bin/bash\necho 'eth0:connected:Wired connection 1'\n"
                  "echo 'usb0:connected:Phone\\: USB'\n", 0o755)
            rules = os.path.join(t, "netroute.json")
            write(rules, json.dumps({"version": 1, "rules": {"steam": "tether", "brave": "wifi"}}))
            state = os.path.join(t, "state")
            import time
            write(os.path.join(state, "state.json"), json.dumps({"time": int(time.time()),
                  "vpn": True, "moved": {"%d/tether/steam" % os.getuid(): 3, "1/lan/x": 1}}))
            old = dict(os.environ)
            os.environ.update({"NETROUTE_SYSFS_NET": sysfs, "NETROUTE_IP": os.path.join(fakebin, "ip"),
                               "NETROUTE_NMCLI": os.path.join(fakebin, "nmcli"), "NETROUTE_RULES_FILE": rules,
                               "NETROUTE_STATE_DIR": state, "NETROUTE_CONF": os.path.join(t, "none")})
            try:
                s = nr.status()
            finally:
                os.environ.clear()
                os.environ.update(old)
            ups = {u["id"]: u for u in s["uplinks"]}
            self.assertEqual(list(ups), ["lan", "tether", "wifi"])
            self.assertEqual(ups["tether"]["state"], "up")
            self.assertTrue(ups["tether"]["default"])            # lowest metric
            self.assertFalse(ups["lan"]["default"])
            self.assertEqual(ups["tether"]["connection"], "Phone: USB")
            self.assertEqual(ups["wifi"]["state"], "nolink")
            self.assertTrue(s["root"])
            self.assertIs(s["vpn"], True)
            self.assertEqual(s["moved"], {"steam": 3})
            self.assertEqual(s["rules"], {"steam": "tether", "brave": "wifi"})


class Scripts(unittest.TestCase):
    def test_executable(self):
        for p in (BIN, os.path.join(HERE, "..", "..", "..", "system", "etc", "NetworkManager", "dispatcher.d",
                                    "90-netroute")):
            self.assertTrue(os.stat(p).st_mode & stat.S_IXUSR, p)


if __name__ == "__main__":
    unittest.main()
