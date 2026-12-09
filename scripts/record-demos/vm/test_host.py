"""Tests of host.sh (host_up, host_down) and of its part in lib.sh, with no
VM and no podman.

A fake `vm` runs each guest command with sh in a folder that stands for the
guest's home. Fakes of `route` and `ssh` (the guest's) and of `podman` and
`ifconfig` (the Mac's) are first on PATH and write each call to a log.
"""

import os
import shutil
import stat
import subprocess
import tempfile
import textwrap
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HOST = os.path.join(HERE, "host.sh")
LIB = os.path.join(HERE, "lib.sh")
MARKER = "macterm-demo-container"

FAKES = {
    # vm -s <slot> ssh <command>: the command runs in the guest's home.
    "vm": """
        [ "$1" = -s ] && [ "$3" = ssh ] || { echo "fake vm: $*" >&2; exit 2; }
        echo "vm $2: $4" >>"$LOG"
        HOME="$GUEST_HOME" exec sh -c "$4"
    """,
    "route": """
        printf '   route to: default\\ndestination: default\\n    gateway: %s\\n' "$GATEWAY"
    """,
    # The guest's ssh to the alias: answers as the container does.
    "ssh": """
        echo "ssh $*" >>"$LOG"
        case "$*" in
          *"cat /etc/macterm-demo"*) echo "$HOST_MARKER_ANSWER" ;;
          *"zmx version"*) echo "zmx 0.8.1" ;;
        esac
    """,
    "podman": """
        echo "podman $*" >>"$LOG"
    """,
    "ifconfig": """
        printf 'en0: flags=8863<UP> mtu 1500\\n\\tinet 10.0.0.5 netmask 0xffffff00\\n'
        printf 'bridge100: flags=8863<UP> mtu 1500\\n\\tinet 192.168.64.1 netmask 0xffffff00\\n'
    """,
}


class HostTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)
        self.bin = os.path.join(self.dir, "bin")
        self.guest = os.path.join(self.dir, "guest")
        self.context = os.path.join(self.dir, "remote")
        self.log = os.path.join(self.dir, "log")
        for d in (self.bin, self.guest, self.context):
            os.makedirs(d)
        for name, body in FAKES.items():
            path = os.path.join(self.bin, name)
            with open(path, "w") as f:
                f.write("#!/bin/sh\n" + textwrap.dedent(body))
            os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)
        open(os.path.join(self.context, "Containerfile"), "w").close()
        open(self.log, "w").close()

    def run_host(self, *args, gateway="192.168.64.1", marker=MARKER):
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"], LOG=self.log,
                   GUEST_HOME=self.guest, GATEWAY=gateway, HOST_MARKER_ANSWER=marker,
                   HOST_DIR=self.context, MACTERM_VM=os.path.join(self.bin, "vm"))
        run = subprocess.run(["bash", HOST] + list(args), capture_output=True, text=True, env=env)
        return run.returncode, run.stderr

    def calls(self, prefix):
        with open(self.log) as f:
            return [line.rstrip("\n") for line in f if line.startswith(prefix)]

    def guest_config(self):
        with open(os.path.join(self.guest, ".ssh", "config")) as f:
            return f.read()

    def test_up_publishes_on_the_bridge_and_writes_the_alias(self):
        code, err = self.run_host("-s", "1", "up")
        self.assertEqual(code, 0, err)
        run = [c for c in self.calls("podman run")]
        self.assertEqual(len(run), 1)
        self.assertIn("--name macterm-demo-vm", run[0])
        self.assertIn("--hostname demo-box", run[0])
        self.assertIn("-p 192.168.64.1:2222:22", run[0])
        config = self.guest_config()
        self.assertTrue(config.startswith("# >>> demo-box (macterm take) >>>\nHost demo-box\n"))
        self.assertIn("  HostName 192.168.64.1\n  Port 2222\n  User demo\n", config)
        self.assertIn("  IdentityFile ~/.ssh/demo-box-macterm-take\n", config)
        with open(os.path.join(self.context, "id_ed25519")) as a, \
                open(os.path.join(self.guest, ".ssh", "demo-box-macterm-take")) as b:
            self.assertEqual(a.read(), b.read())
        self.assertIn("host up: demo@demo-box = 192.168.64.1:2222, key login, zmx 0.8.1", err)
        self.assertEqual(self.calls("podman rm -f macterm-demo-vm"), ["podman rm -f macterm-demo-vm"])

    def test_a_password_alias_still_checks_with_the_key(self):
        code, err = self.run_host("-s", "1", "up", "password")
        self.assertEqual(code, 0, err)
        config = self.guest_config()
        self.assertIn("  PreferredAuthentications password\n", config)
        self.assertNotIn("IdentityFile", config)
        check = [c for c in self.calls("ssh ") if "/etc/macterm-demo" in c]
        self.assertEqual(len(check), 1)
        self.assertIn("-o PreferredAuthentications=publickey", check[0])
        self.assertIn("-o IdentityFile=~/.ssh/demo-box-macterm-take", check[0])

    def test_up_keeps_the_rest_of_the_guest_config_and_replaces_its_own_block(self):
        os.makedirs(os.path.join(self.guest, ".ssh"))
        with open(os.path.join(self.guest, ".ssh", "config"), "w") as f:
            f.write("Host other\n  HostName other.example\n")
        for auth in ("key", "password"):
            code, err = self.run_host("-s", "1", "up", auth)
            self.assertEqual(code, 0, err)
        config = self.guest_config()
        self.assertEqual(config.count("Host demo-box"), 1)
        self.assertIn("PreferredAuthentications password", config)
        self.assertTrue(config.endswith("Host other\n  HostName other.example\n"))

    def test_a_wrong_marker_refuses_and_removes_the_container_and_the_alias(self):
        os.makedirs(os.path.join(self.guest, ".ssh"))
        with open(os.path.join(self.guest, ".ssh", "config"), "w") as f:
            f.write("Host other\n")
        code, err = self.run_host("-s", "1", "up", marker="a-real-machine")
        self.assertNotEqual(code, 0)
        self.assertIn("is not the demo container (marker 'a-real-machine')", err)
        self.assertEqual(self.calls("podman rm -f macterm-demo-vm"), ["podman rm -f macterm-demo-vm"] * 2)
        self.assertEqual(self.guest_config().strip(), "Host other")
        self.assertFalse(os.path.exists(os.path.join(self.guest, ".ssh", "demo-box-macterm-take")))

    def test_a_gateway_that_is_not_a_bridge_of_the_mac_is_refused(self):
        code, err = self.run_host("-s", "1", "up", gateway="10.0.0.5")
        self.assertNotEqual(code, 0)
        self.assertIn("10.0.0.5 is not the address of a bridge of this Mac ('en0:')", err)
        self.assertEqual(self.calls("podman"), [])

    def test_a_gateway_that_is_not_an_address_is_refused(self):
        code, err = self.run_host("-s", "1", "up", gateway="")
        self.assertNotEqual(code, 0)
        self.assertIn("the guest has no IPv4 default gateway", err)
        self.assertEqual(self.calls("podman"), [])

    def test_down_removes_the_container_and_the_alias(self):
        code, err = self.run_host("-s", "1", "up")
        self.assertEqual(code, 0, err)
        code, err = self.run_host("-s", "1", "down")
        self.assertEqual(code, 0, err)
        self.assertEqual(self.calls("podman rm -f macterm-demo-vm"), ["podman rm -f macterm-demo-vm"] * 2)
        self.assertNotIn("demo-box", self.guest_config())
        self.assertFalse(os.path.exists(os.path.join(self.guest, ".ssh", "demo-box-macterm-take")))

    def test_bad_calls_are_refused(self):
        for args in ((), ("up",), ("-s", "1"), ("-s", "1", "start")):
            code, err = self.run_host(*args)
            self.assertNotEqual(code, 0, args)
            self.assertIn("host.sh -s <slot> up [key|password] | down", err, args)
        code, err = self.run_host("-s", "1", "up", "agent")
        self.assertNotEqual(code, 0)
        self.assertIn("host_up [key|password]", err)

    def test_take_end_takes_the_host_down_before_the_vm(self):
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"], LOG=self.log,
                   GUEST_HOME=self.guest, HOST_DIR=self.context, TAKE_TIMED="1",
                   MACTERM_VM=os.path.join(self.bin, "vm"))
        script = 'source "$LIB"\nTAKE_SLOT=1\nHOST_UP=1\ntake_vm() { :; }\nVM=/bin/echo\ntake_end\n'
        run = subprocess.run(["bash", "-c", script], capture_output=True, text=True, env=dict(env, LIB=LIB))
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(self.calls("podman"), ["podman rm -f macterm-demo-vm"])
        self.assertIn("-s 1 down", run.stderr)

    def test_take_end_with_no_host_runs_no_podman(self):
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"], LOG=self.log,
                   HOST_DIR=self.context, TAKE_TIMED="1", LIB=LIB)
        run = subprocess.run(["bash", "-c", 'source "$LIB"\nTAKE_SLOT=1\nVM=/bin/echo\ntake_end\n'],
                             capture_output=True, text=True, env=env)
        self.assertEqual(run.returncode, 0, run.stderr)
        self.assertEqual(self.calls("podman"), [])


if __name__ == "__main__":
    unittest.main()
