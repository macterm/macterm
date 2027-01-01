"""Unit tests of the slot rules and `gh` of vm: python3 -m unittest discover -s scripts/vm

They need no VM: each test has a throwaway HOME, so the locks are its own, and
a false tart and ssh, which write their arguments to a log.
"""
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import unittest

VM = os.path.join(os.path.dirname(os.path.abspath(__file__)), "vm")

# A clone is a file in $HOME/vms with its state.
TART = """#!/bin/bash
echo "tart $*" >>"$HOME/calls"
vms="$HOME/vms"
case "$1" in
  list) for f in "$vms"/*; do [ -f "$f" ] && echo "local $(basename "$f") $(cat "$f")"; done; true ;;
  clone) echo stopped >"$vms/$3" ;;
  run)
    # $HOME/tart-fails: the count of runs that fail at the start.
    fails=$(cat "$HOME/tart-fails" 2>/dev/null || echo 0)
    if [ "$fails" -gt 0 ]; then
      echo $((fails - 1)) >"$HOME/tart-fails"
      echo "Error: Internal Virtualization error."
      exit 1
    fi
    echo running >"$vms/$2"; echo "vnc://:secret@127.0.0.1:5901" ;;
  stop) echo stopped >"$vms/$2" ;;
  delete) rm "$vms/$2" ;;
  ip) echo 192.168.64.9 ;;
esac
"""
# The command that writes the sign-in of gh runs, in the guest's home.
SSH = """#!/bin/bash
echo "ssh $*" >>"$HOME/calls"
case "${*: -1}" in *hosts.yml*) HOME="$HOME/guest" exec sh -c "${*: -1}" ;; esac
"""
SCP = """#!/bin/bash
echo "scp $*" >>"$HOME/calls"
"""
SLEEP = """#!/bin/bash
exec /bin/sleep 0.05
"""


class SlotTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = os.path.realpath(temp.name)
        self.bin = os.path.join(self.home, "bin")
        self.folder("vms")
        self.script(".local/bin/tart", TART)
        self.script("bin/ssh", SSH)
        self.script("bin/scp", SCP)
        self.script("bin/gh", "")
        self.script("bin/sleep", SLEEP)

    def folder(self, path):
        path = os.path.join(self.home, path)
        os.makedirs(path, exist_ok=True)
        return path

    def script(self, path, text):
        self.folder(os.path.dirname(path))
        path = os.path.join(self.home, path)
        with open(path, "w") as file:
            file.write(text)
        os.chmod(path, 0o755)

    def vm(self, *args, session="a", cwd="work", **env):
        """Run vm in `cwd` as `session` (None: a plain terminal)."""
        env.update(HOME=self.home, PATH=self.bin + ":/usr/bin:/bin:/usr/sbin:/sbin")
        if session:
            env["CLAUDE_CODE_HOST_SESSION_ID"] = session
        return subprocess.run(
            ["bash", VM, *args], cwd=self.folder(cwd), env=env, timeout=60,
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True,
        )

    def ok(self, *args, **options):
        result = self.vm(*args, **options)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result

    def refused(self, *args, code=4, **options):
        """vm stops with `code` and touches no VM. Gives its error."""
        before = self.changes()
        result = self.vm(*args, **options)
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertEqual(self.changes(), before)
        return result.stderr

    def changes(self):
        """The calls that act on a VM."""
        try:
            with open(os.path.join(self.home, "calls")) as file:
                return [line for line in file.read().splitlines() if not line.startswith("tart list")]
        except FileNotFoundError:
            return []

    def lock(self, slot):
        return os.path.join(self.home, ".local/share/macterm-vm/run/slot-%d/lock" % slot)

    def old_lock(self, slot, owner):
        """A lock of a vm that recorded only the owner."""
        os.makedirs(self.lock(slot))
        with open(os.path.join(self.lock(slot), "owner"), "w") as file:
            file.write(owner + "\n")

    def test_refuses_every_command_on_the_slot_of_another_session(self):
        self.ok("fresh", session="a", cwd="a")
        self.ok("fresh", session="b", cwd="b")
        for command in (
            ["ssh", "true"], ["open", "Macterm"], ["install", "X.app"], ["shot", "x.png"], ["type", "x"],
            ["key", "enter"], ["click", "1", "1"], ["steps"], ["gh"], ["ip"], ["status"], ["up"], ["down"], ["fresh"],
        ):
            with self.subTest(command=command):
                error = self.refused("-s", "1", *command, session="b", cwd="b")
                self.assertIn("slot 1 belongs to %s/a; your slot: 2" % self.home, error)
        self.ok("-s", "1", "ssh", "true", session="a")

    def test_the_error_says_when_the_caller_has_no_slot(self):
        self.ok("fresh", session="a")
        self.assertIn("your slot: none", self.refused("-s", "1", "down", session="b"))

    def test_two_sessions_in_one_folder_are_two_owners(self):
        self.ok("fresh", session="a", cwd="same")
        self.refused("-s", "1", "down", session="b", cwd="same")

    def test_a_session_passes_from_every_folder(self):
        self.ok("fresh", cwd="s/1/scratchpad/r1303")
        self.ok("-s", "1", "ssh", "true", cwd="s/1/scratchpad")
        self.ok("-s", "1", "ssh", "true", cwd="dev/.claude/worktrees/x")

    def test_the_session_id_of_the_cli_counts_too(self):
        self.ok("fresh", session=None, cwd="one", CLAUDE_CODE_SESSION_ID="c")
        self.ok("ssh", "true", session=None, cwd="two", CLAUDE_CODE_SESSION_ID="c")
        self.refused("-s", "1", "ssh", "true", session=None, cwd="one", CLAUDE_CODE_SESSION_ID="d")

    def test_the_session_id_of_the_app_wins(self):
        self.ok("fresh", session="a", CLAUDE_CODE_SESSION_ID="c")
        self.ok("ssh", "true", session="a", CLAUDE_CODE_SESSION_ID="d")
        self.refused("-s", "1", "ssh", "true", session="b", CLAUDE_CODE_SESSION_ID="c")

    def test_folders_decide_without_a_session_id(self):
        cases = [
            ("s/1/scratchpad/r1303", "s/1/scratchpad", True),
            ("s/1/scratchpad", "s/1/scratchpad/r1303/deep", True),
            ("s/1/scratchpad", "s/2/scratchpad", False),
            ("p/scratchpad-a/x/scratchpad", "p/scratchpad-b/y/scratchpad", False),
            ("dev/.claude/worktrees/x/scripts", "dev/.claude/worktrees/x", True),
            ("dev/.claude/worktrees/x", "dev/.claude/worktrees/x2", False),
            ("dev", "dev/.claude/worktrees/x", False),
            ("dev", "dev", True),
        ]
        for owner, caller, passes in cases:
            with self.subTest(owner=owner, caller=caller):
                self.ok("fresh", session=None, cwd=owner)
                if passes:
                    self.ok("-s", "1", "ssh", "true", session=None, cwd=caller)
                else:
                    self.refused("-s", "1", "ssh", "true", session=None, cwd=caller)
                self.ok("-s", "1", "down", session=None, cwd=owner)

    def test_folders_decide_for_a_lock_of_an_older_vm(self):
        self.old_lock(1, self.home + "/s/1/scratchpad/r1303")
        self.ok("-s", "1", "status", session="a", cwd="s/1/scratchpad")
        self.refused("-s", "1", "status", session="b", cwd="s/2/scratchpad")

    def test_a_lock_with_no_owner_is_not_yours(self):
        os.makedirs(self.lock(1))
        self.assertIn("belongs to ?", self.refused("-s", "1", "down"))

    def test_a_named_claim_belongs_to_its_session_and_folder(self):
        # A demo take gives VM_OWNER to `fresh` only.
        self.ok("fresh", session=None, cwd="demo", VM_OWNER="take-1")
        self.ok("-s", "1", "ssh", "true", session=None, cwd="demo")
        self.assertIn("belongs to take-1", self.refused("-s", "1", "down", session=None, cwd="other"))

    def test_uses_your_slot_without_s(self):
        self.ok("fresh", session="a")
        self.ok("fresh", session="b")
        self.assertIn("slot 2 running", self.ok("status", session="b").stdout)
        self.assertIn("slot 2 down", self.ok("down", session="b").stdout)
        self.assertIn("slot 1 running", self.ok("status", session="a").stdout)

    def test_never_uses_the_slot_of_another_session_without_s(self):
        self.ok("fresh", session="a")
        self.assertIn("you have no slot", self.refused("down", code=1, session="b"))

    def test_asks_for_s_with_two_slots_of_yours(self):
        self.ok("fresh")
        self.ok("fresh")
        self.assertIn("you have slots 1 2", self.refused("down", code=2))
        self.ok("-s", "2", "down")

    def test_fresh_on_a_named_slot(self):
        self.ok("-s", "2", "fresh", session="a")
        self.ok("-s", "2", "fresh", session="a")
        self.refused("-s", "2", "fresh", session="b")

    def tart_fails(self, count):
        with open(os.path.join(self.home, "tart-fails"), "w") as file:
            file.write("%d\n" % count)

    def test_fresh_tries_again_when_tart_does_not_start(self):
        self.tart_fails(1)
        result = self.ok("fresh")
        self.assertIn("Internal Virtualization error.; one more try", result.stderr)
        self.assertIn("slot 1 up", result.stdout)
        self.assertEqual(len([line for line in self.changes() if line.startswith("tart run")]), 2)

    def test_fresh_frees_the_slot_when_tart_fails_two_times(self):
        self.tart_fails(2)
        result = self.vm("fresh")
        self.assertEqual(result.returncode, 5, result.stderr)
        self.assertIn("tart did not start macterm-run-1, and slot 1 is free again: "
                      "Error: Internal Virtualization error.", result.stderr)
        self.assertFalse(os.path.exists(self.lock(1)))
        self.assertIn("tart delete macterm-run-1", self.changes())
        self.assertIn("slot 1 free", self.ok("slots").stdout)

    def test_up_gives_the_text_of_tart(self):
        self.ok("fresh")
        with open(os.path.join(self.home, "vms/macterm-run-1"), "w") as file:
            file.write("stopped\n")
        self.tart_fails(1)
        result = self.vm("up")
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("tart did not start macterm-run-1: Error: Internal Virtualization error.", result.stderr)
        # `up` keeps the claim: the session can try again.
        self.assertTrue(os.path.exists(self.lock(1)))

    def test_force_deletes_the_vm_of_another_session_and_names_it(self):
        self.ok("fresh", session="a", cwd="a")
        result = self.ok("-s", "1", "down", "--force", session="b", cwd="b")
        self.assertIn("deleting macterm-run-1, the VM of %s/a" % self.home, result.stderr)
        self.assertIn("tart delete macterm-run-1", self.changes())
        self.assertFalse(os.path.exists(self.lock(1)))

    def test_force_names_a_vm_that_no_session_claimed(self):
        with open(os.path.join(self.home, "vms/macterm-run-1"), "w") as file:
            file.write("stopped\n")
        self.assertIn("deleting macterm-run-1, which no session claimed", self.ok("-s", "1", "down", "--force").stderr)

    def test_force_needs_the_slot(self):
        self.ok("fresh")
        self.refused("down", "--force", code=2)

    def test_down_refuses_an_unknown_argument(self):
        self.ok("fresh")
        self.refused("-s", "1", "down", "--forse", code=2)

    def test_down_stops_the_vnc_calls_of_its_slot_only(self):
        self.ok("fresh")
        # The vnc.py of another copy of the tool.
        self.script("old/vnc.py", "import time\ntime.sleep(60)\n")
        calls = []
        for slot in (1, 2):
            file = os.path.join(self.home, self.STATE, "run/slot-%d/vnc" % slot)
            call = subprocess.Popen([sys.executable, os.path.join(self.home, "old/vnc.py"), "5901", file, "key", "a"])
            self.addCleanup(call.wait)
            self.addCleanup(call.kill)
            calls.append(call)
        self.ok("-s", "1", "down")
        self.assertEqual(calls[0].wait(timeout=10), -signal.SIGTERM)
        self.assertIsNone(calls[1].poll())

    def test_up_maps_the_keys_that_the_vnc_server_drops(self):
        self.ok("fresh")
        maps = [line for line in self.changes() if "hidutil" in line]
        self.assertEqual(len(maps), 1)
        text = maps[0][maps[0].index("--set '") + 7:-1]
        pairs = re.findall(r'Src":0x7000000(\w\w),"HIDKeyboardModifierMappingDst":0x7000000(\w\w)', text)
        self.assertEqual(pairs, [("E4", "4A"), ("E5", "4D"), ("E6", "4B"), ("E7", "4E")])
        json.loads(re.sub(r"0x\w+", "1", text))

    def test_an_error_of_a_vnc_call_shows(self):
        self.ok("fresh")
        self.script(self.STATE + "venv/bin/python", "#!/bin/sh\necho 'unknown key' >&2\nexit 1\n")
        result = self.vm("key", "pagedwn")
        self.assertEqual((result.returncode, result.stderr), (1, "unknown key\n"))

    def test_gh_signs_in_with_the_first_token_and_never_shows_it(self):
        self.ok("fresh")
        # The first source wins: remove them one by one.
        self.script(self.STATE + "gh-token", " file-token \r\n")
        self.script(self.STATE + "gh-token-command", "#!/bin/sh\necho command-token\n")
        self.gh_signs_in("file-token", GITHUB_PAT_MCP="env-token")
        os.remove(os.path.join(self.home, self.STATE, "gh-token"))
        self.gh_signs_in("env-token", GITHUB_PAT_MCP="env-token")
        self.gh_signs_in("command-token")

    STATE = ".local/share/macterm-vm/"

    def gh_signs_in(self, token, **env):
        self.folder("guest")
        result = self.ok("gh", **env)
        self.assertIn("gh installed and signed in", result.stdout)
        hosts = os.path.join(self.home, "guest/.config/gh/hosts.yml")
        with open(hosts) as file:
            self.assertEqual(file.read(), "github.com:\n    oauth_token: %s\n"
                                          "    git_protocol: https\n    user: macterm-vm\n" % token)
        self.assertEqual(os.stat(hosts).st_mode & 0o777, 0o600)
        self.assertNotIn("-token", (result.stdout + result.stderr + "".join(self.changes())))

    def test_a_trace_of_gh_does_not_show_the_token(self):
        self.ok("fresh")
        result = self.ok("gh", GITHUB_PAT_MCP="fake-token", SHELLOPTS="xtrace")
        self.assertIn("+ pick_slot", result.stderr)
        self.assertNotIn("fake-token", result.stderr)

    def test_gh_goes_to_the_path_of_the_guest(self):
        self.ok("fresh")
        self.ok("gh")
        calls = self.changes()
        self.assertTrue(any(line.startswith("scp ") and self.bin + "/gh " in line for line in calls))
        self.assertTrue(any("install -m 755 /tmp/gh /usr/local/bin/gh" in line for line in calls))

    def test_gh_without_a_token_is_not_signed_in(self):
        self.ok("fresh")
        self.assertIn("not signed in: no token", self.ok("gh").stdout)
        self.script(self.STATE + "gh-token", "\n")
        self.assertIn("not signed in: no token", self.ok("gh").stdout)
        self.assertFalse(any("hosts.yml" in line for line in self.changes()))

    def test_gh_stops_when_the_token_cannot_be_read(self):
        self.ok("fresh")
        self.script(self.STATE + "gh-token-command", "#!/bin/sh\nexit 1\n")
        result = self.vm("gh")
        self.assertEqual(result.returncode, 1)
        self.assertIn("the token cannot be read", result.stderr)
        self.assertFalse(any("hosts.yml" in line for line in self.changes()))


if __name__ == "__main__":
    unittest.main()
