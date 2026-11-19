"""Tests for bin/docker-ctl (list parsing, actions, prune kinds, error kinds) against a fake docker script.

The real docker is never called: QS_DOCKER_BIN points at a fake that logs its arguments and prints canned output.
python3 -I -m unittest discover -s config/quickshell/bin/tests
"""
import importlib.machinery
import importlib.util
import io
import json
import os
import stat
import tempfile
import unittest
from contextlib import redirect_stdout

BIN = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "docker-ctl")

# the fake: appends its argv to log.txt, prints stdout.txt / writes stderr.txt, exits with the code in exit.txt (default 0)
FAKE = """#!/usr/bin/env python3
import os, sys
d = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(d, "log.txt"), "a") as f:
    f.write(" ".join(sys.argv[1:]) + "\\n")
def read(n):
    try:
        return open(os.path.join(d, n)).read()
    except OSError:
        return ""
sys.stdout.write(read("stdout.txt"))
sys.stderr.write(read("stderr.txt"))
sys.exit(int(read("exit.txt") or 0))
"""

T = "\t"
LIST = "\n".join([
    T.join(["a1", "web-1", "nginx:1.27", "running", "Up 3 hours", "0.0.0.0:8080->80/tcp, [::]:8080->80/tcp, 443/tcp", "shop"]),
    T.join(["b2", "db-1", "mariadb:11", "exited", "Exited (0) 6 days ago", "", "shop"]),
    T.join(["c3", "tool", "alpine", "running", "Up 5 minutes (healthy)", "", ""]),
    T.join(["d4", "api-1", "php:8", "running", "Up 1 hour", "0.0.0.0:9000-9002->9000-9002/tcp", "app"]),
]) + "\n"


def load():
    loader = importlib.machinery.SourceFileLoader("docker_ctl_under_test", BIN)
    spec = importlib.util.spec_from_loader(loader.name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class DockerCtl(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.fake = os.path.join(self.tmp.name, "docker")
        with open(self.fake, "w") as f:
            f.write(FAKE)
        os.chmod(self.fake, os.stat(self.fake).st_mode | stat.S_IXUSR)
        os.environ["QS_DOCKER_BIN"] = self.fake
        os.environ["QS_DOCKER_SYSTEMCTL"] = os.path.join(self.tmp.name, "no-systemctl")   # skips the systemd check
        self.saved_host = os.environ.pop("DOCKER_HOST", None)
        self.saved_ctx = os.environ.pop("DOCKER_CONTEXT", None)
        self.saved_cfg = os.environ.get("DOCKER_CONFIG")
        os.environ["DOCKER_CONFIG"] = self.tmp.name   # no config.json = the default context
        self.mod = load()

    def tearDown(self):
        os.environ.pop("QS_DOCKER_BIN", None)
        os.environ.pop("QS_DOCKER_SYSTEMCTL", None)
        os.environ.pop("DOCKER_CONTEXT", None)
        if self.saved_ctx is not None:
            os.environ["DOCKER_CONTEXT"] = self.saved_ctx
        if self.saved_cfg is None:
            os.environ.pop("DOCKER_CONFIG", None)
        else:
            os.environ["DOCKER_CONFIG"] = self.saved_cfg
        if self.saved_host is not None:
            os.environ["DOCKER_HOST"] = self.saved_host
        self.tmp.cleanup()

    def put(self, name, text):
        with open(os.path.join(self.tmp.name, name), "w") as f:
            f.write(text)

    def calls(self):
        try:
            with open(os.path.join(self.tmp.name, "log.txt")) as f:
                return f.read().splitlines()
        except OSError:
            return []

    def run_main(self, *args):
        buf = io.StringIO()
        with redirect_stdout(buf):
            code = self.mod.main(list(args))
        return code, json.loads(buf.getvalue())

    def test_list_order_and_fields(self):
        self.put("stdout.txt", LIST)
        code, out = self.run_main("list")
        self.assertEqual(code, 0)
        self.assertTrue(out["ok"])
        self.assertEqual((out["running"], out["stopped"], out["total"]), (3, 1, 4))
        # running first; projects alphabetical, no project last; then the stopped ones
        self.assertEqual([c["name"] for c in out["containers"]], ["api-1", "web-1", "tool", "db-1"])
        web = out["containers"][1]
        self.assertEqual((web["id"], web["image"], web["state"], web["project"]), ("a1", "nginx:1.27", "running", "shop"))
        self.assertTrue(web["running"])
        self.assertEqual(web["status"], "Up 3 hours")
        self.assertFalse(out["containers"][3]["running"])
        self.assertEqual(self.calls()[0].split()[:3], ["ps", "-a", "--format"])

    def test_ports(self):
        p = self.mod.short_ports
        self.assertEqual(p("0.0.0.0:8080->80/tcp, [::]:8080->80/tcp, 443/tcp"), ["8080:80"])
        self.assertEqual(p("0.0.0.0:9000-9002->9000-9002/tcp"), ["9000-9002:9000"])
        self.assertEqual(p("3306/tcp"), [])
        self.assertEqual(p(""), [])
        many = ", ".join("0.0.0.0:%d->%d/tcp" % (8000 + i, i + 1) for i in range(6))
        self.assertEqual(len(p(many)), 3)

    def test_list_empty_and_garbage_lines(self):
        self.put("stdout.txt", "\nnot a row\n")
        code, out = self.run_main("list")
        self.assertEqual((code, out["total"], out["containers"]), (0, 0, []))

    def test_actions(self):
        for action in ("stop", "start", "restart"):
            code, out = self.run_main(action, "a1")
            self.assertEqual((code, out), (0, {"ok": True, "action": action, "id": "a1"}))
        self.assertEqual(self.calls(), ["stop a1", "start a1", "restart a1"])

    def test_action_rejects_bad_id(self):
        for bad in ("-f", "a b", "a;rm", ""):
            code, out = self.run_main("stop", bad)
            self.assertEqual((code, out["ok"], out["kind"]), (1, False, "failed"))
        self.assertEqual(self.calls(), [])

    def test_action_failure_shows_docker_message(self):
        self.put("exit.txt", "1")
        self.put("stderr.txt", "Error response from daemon: No such container: zz\nsecond line\n")
        code, out = self.run_main("restart", "zz")
        self.assertEqual((code, out["ok"], out["kind"]), (1, False, "failed"))
        self.assertEqual(out["error"], "Error response from daemon: No such container: zz")

    def test_prune_kinds(self):
        want = {
            "containers": "container prune -f",
            "images": "image prune -f",
            "networks": "network prune -f",
            "buildcache": "builder prune -f",
            "volumes": "volume prune -a -f",
            "all": "system prune -f",
        }
        self.put("stdout.txt", "Deleted things\n\nTotal reclaimed space: 1.234GB\n")
        for kind, argv in want.items():
            code, out = self.run_main("prune", kind)
            self.assertEqual((code, out), (0, {"ok": True, "kind": kind, "reclaimed": "1.234GB"}))
            self.assertEqual(self.calls()[-1], argv)
        self.assertNotIn("system prune -a", " ".join(self.calls()))
        self.assertNotIn("--volumes", " ".join(self.calls()))

    def test_prune_without_reclaimed_line(self):
        self.put("stdout.txt", "Deleted Networks:\nnet-1\n")
        code, out = self.run_main("prune", "networks")
        self.assertEqual((code, out["reclaimed"]), (0, ""))

    def test_prune_unknown_kind(self):
        code, out = self.run_main("prune", "everything")
        self.assertEqual((code, out["ok"]), (1, False))
        self.assertEqual(self.calls(), [])

    def test_daemon_unreachable(self):
        self.put("exit.txt", "1")
        self.put("stderr.txt", "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?\n")
        code, out = self.run_main("list")
        self.assertEqual((code, out["ok"], out["kind"]), (1, False, "daemon"))

    def test_permission_denied_counts_as_daemon(self):
        self.put("exit.txt", "1")
        self.put("stderr.txt", "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock\n")
        code, out = self.run_main("list")
        self.assertEqual(out["kind"], "daemon")

    def test_missing_binary(self):
        os.environ["QS_DOCKER_BIN"] = os.path.join(self.tmp.name, "no-such-docker")
        code, out = self.run_main("list")
        self.assertEqual((code, out["ok"], out["kind"]), (1, False, "missing"))

    def fake_systemctl(self, load, active):
        path = os.path.join(self.tmp.name, "systemctl")
        with open(path, "w") as f:
            f.write("#!/bin/sh\necho LoadState=%s\necho ActiveState=%s\n" % (load, active))
        os.chmod(path, 0o755)
        os.environ["QS_DOCKER_SYSTEMCTL"] = path

    def test_stopped_service_is_daemon_down_and_docker_is_not_called(self):
        self.fake_systemctl("loaded", "inactive")
        code, out = self.run_main("list")
        self.assertEqual((code, out["ok"], out["kind"]), (1, False, "daemon"))
        self.assertEqual(self.calls(), [])   # calling docker would socket-activate the daemon

    def test_running_service_calls_docker(self):
        self.fake_systemctl("loaded", "active")
        self.put("stdout.txt", LIST)
        code, out = self.run_main("list")
        self.assertEqual((code, out["ok"]), (0, True))

    def test_unknown_service_or_docker_host_skips_the_check(self):
        self.put("stdout.txt", LIST)
        self.fake_systemctl("not-found", "inactive")
        self.assertTrue(self.run_main("list")[1]["ok"])
        self.fake_systemctl("loaded", "inactive")
        os.environ["DOCKER_HOST"] = "tcp://192.0.2.10:2375"
        self.assertTrue(self.run_main("list")[1]["ok"])

    def test_non_default_context_in_config_skips_the_check(self):
        self.put("stdout.txt", LIST)
        self.fake_systemctl("loaded", "inactive")
        self.put("config.json", json.dumps({"currentContext": "rootless"}))
        self.assertTrue(self.run_main("list")[1]["ok"])

    def test_default_context_env_does_the_check(self):
        self.fake_systemctl("loaded", "inactive")
        self.put("config.json", json.dumps({"currentContext": "rootless"}))
        os.environ["DOCKER_CONTEXT"] = "default"
        code, out = self.run_main("list")
        self.assertEqual((code, out["kind"]), (1, "daemon"))

    def test_malformed_config_is_the_default_context(self):
        self.fake_systemctl("loaded", "inactive")
        self.put("config.json", "{not json")
        code, out = self.run_main("list")
        self.assertEqual((code, out["kind"]), (1, "daemon"))

    def test_unexpected_exception_still_answers_json(self):
        def boom():
            raise RuntimeError("kaput")
        self.mod.cmd_list = boom
        code, out = self.run_main("list")
        self.assertEqual((code, out["ok"], out["kind"]), (1, False, "failed"))
        self.assertIn("kaput", out["error"])

    def test_usage(self):
        for args in ([], ["list", "x"], ["stop"], ["wat"]):
            code, out = self.run_main(*args)
            self.assertEqual((code, out["ok"]), (1, False))
        self.assertEqual(self.calls(), [])


if __name__ == "__main__":
    unittest.main()
