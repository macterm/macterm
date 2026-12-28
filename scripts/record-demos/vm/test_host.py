"""Tests of host.sh (host_up, host_ssh, host_down) and of its part in lib.sh,
with no VM and no podman.

A fake `vm` runs each guest command with sh in a folder that stands for the
guest's home. Fakes of `route`, `ssh` and `sudo` (the guest's) and of `podman`
and `ifconfig` (the Mac's) are first on PATH and write each call to a log.
The guest's hosts file is a file of the test (HOST_GUEST_HOSTS).
"""

import os
import re
import shutil
import stat
import subprocess
import tempfile
import textwrap
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HOST = os.path.join(HERE, "host.sh")
LIB = os.path.join(HERE, "lib.sh")
RECORD_DEMOS = os.path.join(HERE, "..", "record-demos.sh")
MARKER = "macterm-demo-container"

FAKES = {
    # vm -s <slot> ssh <command>: the command runs in the guest's home.
    # VM_REFUSES: another session holds the slot.
    "vm": """
        [ -z "$VM_REFUSES" ] || exit 4
        [ "$3" != status ] || exit 0
        [ "$1" = -s ] && [ "$3" = ssh ] || { echo "fake vm: $*" >&2; exit 2; }
        echo "vm $2: $4" >>"$LOG"
        HOME="$GUEST_HOME" exec sh -c "$4"
    """,
    "route": """
        printf '   route to: default\\ndestination: default\\n    gateway: %s\\n' "$GATEWAY"
    """,
    # The guest's ssh to the alias. The last word is the command that the
    # host's shell runs: the fake runs it with sh, as the container would,
    # except the two commands of the container that it answers itself.
    "ssh": """
        echo "ssh $*" >>"$LOG"
        for last; do :; done
        case "$last" in
          "cat /etc/macterm-demo") echo "$HOST_MARKER_ANSWER" ;;
          "zmx version") echo "zmx 0.8.1" ;;
          true) ;;
          *) sh -c "$last" >>"$LOG.remote" ;;
        esac
    """,
    "sudo": """
        [ "$1" = -n ] && shift
        exec "$@"
    """,
    "dscacheutil": "",
    "podman": """
        echo "podman $*" >>"$LOG"
        case "$1" in run) [ -z "$PODMAN_RUN_FAILS" ] ;; esac
    """,
    "ifconfig": """
        printf 'en0: flags=8863<UP> mtu 1500\\n\\tinet 10.0.0.5 netmask 0xffffff00\\n'
        printf 'bridge0: flags=8863<UP> mtu 1500\\n\\tinet 169.254.1.1 netmask 0xffff0000\\n'
        printf 'bridge100: flags=8863<UP> mtu 1500\\n\\tinet 192.168.64.1 netmask 0xffffff00\\n'
    """,
}

HOSTS = "127.0.0.1\tlocalhost\n::1 localhost\n"


class HostTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.dir)
        self.bin = os.path.join(self.dir, "bin")
        self.guest = os.path.join(self.dir, "guest")
        self.context = os.path.join(self.dir, "remote")
        self.log = os.path.join(self.dir, "log")
        self.hosts = os.path.join(self.dir, "hosts")
        for d in (self.bin, self.guest, self.context):
            os.makedirs(d)
        for name, body in FAKES.items():
            path = os.path.join(self.bin, name)
            with open(path, "w") as f:
                f.write("#!/bin/sh\n" + textwrap.dedent(body))
            os.chmod(path, os.stat(path).st_mode | stat.S_IXUSR)
        open(os.path.join(self.context, "Containerfile"), "w").close()
        open(self.log, "w").close()
        with open(self.hosts, "w") as f:
            f.write(HOSTS)

    def env(self, **extra):
        env = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"], LOG=self.log,
                   GUEST_HOME=self.guest, GATEWAY="192.168.64.1", HOST_MARKER_ANSWER=MARKER,
                   HOST_DIR=self.context, HOST_GUEST_HOSTS=self.hosts,
                   MACTERM_VM=os.path.join(self.bin, "vm"))
        env.update(extra)
        return env

    def run_host(self, *args, **extra):
        run = subprocess.run(["bash", HOST] + list(args), capture_output=True, text=True, env=self.env(**extra))
        return run.returncode, run.stderr

    def run_lib(self, script, **extra):
        run = subprocess.run(["bash", "-c", 'source "$LIB"\n' + script], capture_output=True, text=True,
                             env=self.env(LIB=LIB, TAKE_TIMED="1", **extra))
        return run.returncode, run.stdout, run.stderr

    def calls(self, prefix):
        with open(self.log) as f:
            return [line.rstrip("\n") for line in f if line.startswith(prefix)]

    def read(self, *path):
        with open(os.path.join(*path)) as f:
            return f.read()

    def guest_config(self):
        return self.read(self.guest, ".ssh", "config")

    def test_up_publishes_on_the_bridge_and_writes_the_alias(self):
        code, err = self.run_host("-s", "1", "up")
        self.assertEqual(code, 0, err)
        run = self.calls("podman run")
        self.assertEqual(len(run), 1)
        self.assertIn("--name macterm-demo-vm-1", run[0])
        self.assertIn("--hostname demo-box", run[0])
        self.assertIn("-p 192.168.64.1:2221:22", run[0])
        config = self.guest_config()
        self.assertTrue(config.startswith("# >>> demo-box (macterm take) >>>\nHost demo-box\n"))
        self.assertIn("  HostName demo-box\n  Port 2221\n  User demo\n", config)
        self.assertIn("  IdentityFile ~/.ssh/demo-box-macterm-take\n", config)
        self.assertEqual(self.read(self.context, "id_ed25519"),
                         self.read(self.guest, ".ssh", "demo-box-macterm-take"))
        self.assertEqual(self.read(self.hosts), HOSTS + "192.168.64.1 demo-box # macterm take\n")
        self.assertIn("host up: demo@demo-box = 192.168.64.1:2221, key login, zmx 0.8.1", err)
        self.assertEqual(self.calls("podman rm -f"), ["podman rm -f macterm-demo-vm-1"])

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

    def test_up_again_replaces_its_own_lines_and_keeps_the_rest(self):
        os.makedirs(os.path.join(self.guest, ".ssh"))
        with open(os.path.join(self.guest, ".ssh", "config"), "w") as f:
            f.write("Host other\n  HostName other.example\n")
        for auth in ("key", "password", "key"):
            code, err = self.run_host("-s", "1", "up", auth)
            self.assertEqual(code, 0, err)
        config = self.guest_config()
        self.assertEqual(config.count("Host demo-box"), 1)
        self.assertIn("<<<\n\nHost other\n", config)
        self.assertTrue(config.endswith("Host other\n  HostName other.example\n"))
        self.assertEqual(self.read(self.hosts).count("demo-box"), 1)

    def test_host_ssh_gives_the_host_the_words_as_they_are(self):
        code, out, err = self.run_lib("TAKE_SLOT=1\nhost_ssh sh -c 'echo \"a b\"; echo c' && host_ssh printf '%s|' 'x y' z")
        self.assertEqual(code, 0, err)
        self.assertEqual(self.read(self.log + ".remote"), "a b\nc\nx y|z|")

    def test_each_slot_has_its_own_container_and_port(self):
        self.assertEqual(self.run_host("-s", "1", "up")[0], 0)
        code, err = self.run_host("-s", "2", "up")
        self.assertEqual(code, 0, err)
        self.assertIn("--name macterm-demo-vm-2", self.calls("podman run")[1])
        self.assertIn("-p 192.168.64.1:2222:22", self.calls("podman run")[1])
        code, err = self.run_host("-s", "2", "down")
        self.assertEqual(code, 0, err)
        self.assertEqual(self.calls("podman rm -f"), ["podman rm -f macterm-demo-vm-1",
                                                      "podman rm -f macterm-demo-vm-2",
                                                      "podman rm -f macterm-demo-vm-2"])

    def test_a_wrong_marker_refuses_and_removes_the_container_and_the_alias(self):
        os.makedirs(os.path.join(self.guest, ".ssh"))
        with open(os.path.join(self.guest, ".ssh", "config"), "w") as f:
            f.write("Host other\n")
        code, err = self.run_host("-s", "1", "up", HOST_MARKER_ANSWER="a-real-machine")
        self.assertNotEqual(code, 0)
        self.assertIn("is not the demo container (marker 'a-real-machine')", err)
        self.assertEqual(self.calls("podman rm -f"), ["podman rm -f macterm-demo-vm-1"] * 2)
        self.assertEqual(self.guest_config(), "Host other\n")
        self.assertEqual(self.read(self.hosts), HOSTS)
        self.assertFalse(os.path.exists(os.path.join(self.guest, ".ssh", "demo-box-macterm-take")))

    def test_a_failed_run_removes_what_it_made(self):
        code, err = self.run_host("-s", "1", "up", PODMAN_RUN_FAILS="1")
        self.assertNotEqual(code, 0)
        self.assertIn("podman run failed", err)
        self.assertEqual(self.calls("podman rm -f"), ["podman rm -f macterm-demo-vm-1"] * 2)
        self.assertEqual(self.read(self.hosts), HOSTS)

    def test_a_gateway_that_is_not_a_vm_bridge_of_the_mac_is_refused(self):
        for gateway, iface in (("10.0.0.5", "en0:"), ("169.254.1.1", "bridge0:")):
            code, err = self.run_host("-s", "1", "up", GATEWAY=gateway)
            self.assertNotEqual(code, 0)
            self.assertIn("%s is not the address of a bridge of this Mac ('%s')" % (gateway, iface), err)
        self.assertEqual(self.calls("podman"), [])

    def test_a_gateway_that_is_not_an_address_is_refused(self):
        code, err = self.run_host("-s", "1", "up", GATEWAY="")
        self.assertNotEqual(code, 0)
        self.assertIn("the guest has no IPv4 default gateway", err)
        self.assertEqual(self.calls("podman"), [])

    def test_up_before_take_begin_is_refused(self):
        code, _, err = self.run_lib("host_up")
        self.assertNotEqual(code, 0)
        self.assertIn("host_up before take_begin", err)
        self.assertEqual(self.calls("podman"), [])

    def test_down_removes_the_container_and_the_alias(self):
        code, err = self.run_host("-s", "1", "up")
        self.assertEqual(code, 0, err)
        code, err = self.run_host("-s", "1", "down")
        self.assertEqual(code, 0, err)
        self.assertEqual(self.calls("podman rm -f"), ["podman rm -f macterm-demo-vm-1"] * 2)
        self.assertEqual(self.guest_config(), "")
        self.assertEqual(self.read(self.hosts), HOSTS)
        self.assertFalse(os.path.exists(os.path.join(self.guest, ".ssh", "demo-box-macterm-take")))

    def test_down_on_the_slot_of_another_session_keeps_its_container(self):
        code, _ = self.run_host("-s", "1", "down", VM_REFUSES="1")
        self.assertEqual(code, 4)
        self.assertEqual(self.calls("podman"), [])

    def test_bad_calls_are_refused(self):
        for args in ((), ("up",), ("-s", "1"), ("-s", "1", "start")):
            code, err = self.run_host(*args)
            self.assertNotEqual(code, 0, args)
            self.assertIn("host.sh -s <slot> up [key|password] | down", err, args)
        code, err = self.run_host("-s", "1", "up", "agent")
        self.assertNotEqual(code, 0)
        self.assertIn("host_up [key|password]", err)

    def test_take_end_takes_the_host_down_before_the_vm(self):
        code, _, err = self.run_lib("TAKE_SLOT=1\nHOST_UP=1\nVM=/bin/echo\ntake_vm() { :; }\ntake_end\n")
        self.assertEqual(code, 0, err)
        self.assertEqual(self.calls("podman"), ["podman rm -f macterm-demo-vm-1"])
        self.assertIn("-s 1 down", err)

    def test_take_end_with_no_host_runs_no_podman(self):
        code, _, err = self.run_lib("TAKE_SLOT=1\nVM=/bin/echo\ntake_end\n")
        self.assertEqual(code, 0, err)
        self.assertEqual(self.calls("podman"), [])

    def test_the_image_is_the_one_of_record_demos(self):
        # host.sh and record-demos.sh share one image: the same name, password
        # and marker.
        with open(RECORD_DEMOS) as f:
            demos = f.read()
        with open(HOST) as f:
            host = f.read()
        for theirs, ours in (("RIMAGE", "HOST_IMAGE"), ("RPASSWORD", "HOST_PASSWORD"), ("RMARKER", "HOST_MARKER")):
            a = re.search(r"^%s=(\S+)" % theirs, demos, re.M).group(1)
            b = re.search(r"^%s=(\S+)" % ours, host, re.M).group(1)
            self.assertEqual(a, b, ours)


if __name__ == "__main__":
    unittest.main()
