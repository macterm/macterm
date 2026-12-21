"""The first launch after the update from 1.33.2 keeps each v1 session that
runs a program, and ends each idle one (research 0983, issue 0994).

The fixture is what 1.33.2 leaves behind: daemons of its zmx 0.8.1 in v1's
socket folder (`ZMX_DIR`), and the `projects.json` and `workspaces_v3.json`
whose panes name them. The app carries that zmx as its v1 client
(`Contents/Resources/v1/macterm-v1`). The fixture runs a copy with the name
`zmx`, because the app finds a v1 daemon by its argv (`zmx __daemon <name>`).
Two sessions have a program in front (`sleep`). One waits at its prompt.

The launch imports the v1 files, then:

- the idle session ends, and its pane gets a v2 session of the same name;
- each busy pane shows the screen of its v1 session and says outdated. The
  server does not know a v1 session, so `pane dump` cannot read the pane:
  the test reads the app's surface with `pane hit`;
- a restart (`pane restart`: the Outdated pill, then Restart in its dialog)
  gives the pane a v2 session and ends the v1 daemon;
- a close of the other busy pane ends its v1 daemon.

The test has its own instance, because the v1 import runs only at the first
launch, and it sets `MACTERM_BENCHMARK_V1_SESSIONS=1`: any other hermetic run
leaves v1 sessions alone (`BenchmarkControl.handlesV1Sessions`).
"""

import fcntl
import json
import os
import pty
import re
import select
import shutil
import signal
import struct
import subprocess
import termios
import time
import uuid
from pathlib import Path

from _harness import MactermHarness, wait_for

DIAG_ROOT = Path(__file__).resolve().parents[2] / "build" / "e2e" / "diagnostics"

DETACH = b"\x1c"  # Ctrl-\: the zmx client detaches, and the daemon runs on.


def _read_until(fd, text, timeout=20.0):
    """Read the pty of a v1 client until its output has `text`. With an
    empty `text`, wait for the first output."""
    seen = b""
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        ready, _, _ = select.select([fd], [], [], 0.25)
        if not ready:
            continue
        try:
            chunk = os.read(fd, 4096)
        except OSError:
            break
        if not chunk:
            break
        seen += chunk
        if text.encode() in seen and seen.strip():
            return
    raise AssertionError(f"the v1 client never printed {text!r}: {seen[-400:]!r}")


def _start_v1_session(zmx, env, name, line, marker):
    """Make a v1 session with zmx 0.8.1, as a pane of 1.33.2 did: `attach`
    makes the session when the name has none. Type `line` into its shell,
    wait for `marker`, then detach."""
    pid, fd = pty.fork()
    if pid == 0:
        try:
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
            os.execve(zmx, [zmx, "attach", name, "/bin/sh"], env)
        finally:
            os._exit(127)
    try:
        _read_until(fd, "")
        os.write(fd, (line + "\n").encode())
        _read_until(fd, marker)
        os.write(fd, DETACH)
        deadline = time.monotonic() + 10
        while time.monotonic() < deadline:
            done, _ = os.waitpid(pid, os.WNOHANG)
            if done:
                return
            time.sleep(0.1)
        # The client did not detach. A SIGTERM ends the client only.
        os.kill(pid, signal.SIGTERM)
        os.waitpid(pid, 0)
    finally:
        os.close(fd)


def _daemons(name):
    """The pids of the v1 daemons of `name`."""
    listing = subprocess.run(["ps", "-axww", "-o", "pid=,command="], capture_output=True, text=True).stdout
    pattern = re.compile(rf"^\s*(\d+)\s+\S*zmx __daemon {re.escape(name)}(\s|$)")
    return [int(m.group(1)) for m in map(pattern.match, listing.splitlines()) if m]


def _end_fixture(names):
    """Stop each fixture daemon that the test did not see end, before the
    home with the copy of zmx goes."""
    for name in names:
        for pid in _daemons(name):
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass


def _pane(name, path):
    """A pane of v1's tabs file. v1 gave a pane the id of its session."""
    pane_id = str(uuid.uuid4()).upper()
    return {
        "type": "pane",
        "pane": {"id": pane_id, "projectPath": path, "sessionID": pane_id, "sessionName": name},
    }


def _split(direction, first, second):
    return {
        "type": "split",
        "split": {"id": str(uuid.uuid4()).upper(), "direction": direction, "ratio": 0.5, "first": first, "second": second},
    }


def _write_v1_files(data_dir, project_id, folder, restart, close, idle):
    """The files of 1.33.2: one project, and one tab with the three panes."""
    os.makedirs(data_dir, exist_ok=True)
    tab_id = str(uuid.uuid4()).upper()
    project = {"id": project_id, "name": "V1 Update", "path": folder, "sortOrder": 0, "createdAt": 0}
    root = _split(
        "horizontal",
        _pane(restart, folder),
        _split("vertical", _pane(close, folder), _pane(idle, folder)),
    )
    tabs = {
        "version": 7,
        "workspaces": [{"projectID": project_id, "activeTabID": tab_id, "tabs": [{"id": tab_id, "splitRoot": root}]}],
        "windows": [{"activeProjectID": project_id, "activeTabID": tab_id, "isKey": True}],
    }
    with open(os.path.join(data_dir, "projects.json"), "w") as f:
        json.dump([project], f)
    with open(os.path.join(data_dir, "workspaces_v3.json"), "w") as f:
        json.dump(tabs, f)


def _attach_clients(name):
    """The pids of the app's v1 clients that attach to `name`
    (`V1Client.attachArguments`)."""
    listing = subprocess.run(["ps", "-axww", "-o", "pid=,command="], capture_output=True, text=True).stdout
    pattern = re.compile(rf"^\s*(\d+)\s+.*/v1/macterm-v1 attach {re.escape(name)}(\s|$)")
    return [int(m.group(1)) for m in map(pattern.match, listing.splitlines()) if m]


def _surface_shows(harness, session, word):
    """Whether the surface of the pane of `session` shows `word` at the
    start of a row. `pane hit` asks the app's terminal for the word under a
    point, so it reads the screen that the v1 client drew. A marker that
    printf printed starts a row, and `-` is not a word break."""
    for y in range(4, 900, 6):
        result = harness.cli("pane", "hit", f"10,{y}", "--session", session, check=False)
        if result.returncode != 0:
            return False
        if word in result.stdout.split(" at ", 1)[0]:
            return True
    return False


def _v2_sessions(harness):
    return {s["name"] for s in harness.cli_json("session", "list").get("sessions") or []}


def test_the_update_from_v1_keeps_the_busy_sessions_and_ends_the_idle_one(request):
    harness = MactermHarness(request.config.getoption("--app"), home_prefix="macterm-e2e-v1-home-")
    harness.env["MACTERM_BENCHMARK_V1_SESSIONS"] = "1"
    nonce = uuid.uuid4().hex[:12]
    restart, close, idle = (f"macterm-v1up-{uuid.uuid4().hex[:12]}" for _ in range(3))
    names = [restart, close, idle]
    try:
        bundled = os.path.join(harness.app, "Contents", "Resources", "v1", "macterm-v1")
        assert os.path.exists(bundled), "the app carries no v1 client: run `mise run setup`"
        zmx = os.path.join(harness.home, "v1", "zmx")
        os.makedirs(os.path.dirname(zmx))
        shutil.copy2(bundled, zmx)
        os.makedirs(harness.env["ZMX_DIR"])
        env = {
            "HOME": harness.home,
            "PATH": harness.env["PATH"],
            "SHELL": "/bin/sh",
            "TERM": "xterm-256color",
            "ZMX_DIR": harness.env["ZMX_DIR"],
        }
        # Each marker comes from printf at run time, so the typed line does
        # not have it.
        for name, kind in [(restart, "restart"), (close, "close")]:
            _start_v1_session(zmx, env, name, f"printf {kind}-%s\\\\n {nonce}; sleep 600", f"{kind}-{nonce}")
        _start_v1_session(zmx, env, idle, f"printf idle-%s\\\\n {nonce}", f"idle-{nonce}")
        for name in names:
            assert _daemons(name), f"the fixture has no v1 daemon for {name}"

        project_id = str(uuid.uuid4()).upper()
        folder = os.path.join(harness.home, "project")
        os.makedirs(folder)
        _write_v1_files(harness.data_dir, project_id, folder, restart, close, idle)

        # The window of the v1 file shows the tab, so each pane gets a surface.
        harness.launch()
        harness.wait_for_socket()

        # The idle session ends. Its pane gets a v2 session of the same name.
        wait_for(lambda: not _daemons(idle), timeout=60, message="the idle v1 session to end")
        wait_for(lambda: idle in _v2_sessions(harness), timeout=60, message="a v2 session for the idle pane")

        # The busy sessions run on, and their panes show them, outdated.
        for name, kind in [(restart, "restart"), (close, "close")]:
            assert _daemons(name), f"the busy v1 session {name} ended"
            wait_for(lambda: _attach_clients(name), timeout=60, message=f"a v1 client for the {kind} pane")
            wait_for(
                lambda: _surface_shows(harness, name, f"{kind}-{nonce}"),
                timeout=60,
                message=f"the {kind} pane to show the screen of its v1 session",
            )
        rows = {p["session"]: p for p in harness.cli_json("pane", "list", "--project", project_id).get("panes") or []}
        assert rows[restart].get("outdated") is True, rows[restart]
        assert rows[close].get("outdated") is True, rows[close]
        assert rows[idle].get("outdated") is False, rows[idle]
        assert restart not in _v2_sessions(harness)

        # A restart gives a v2 session in a new pane, and ends the v1 daemon.
        fresh = harness.cli_json("pane", "restart", "--session", restart)["session"]
        assert fresh != restart
        wait_for(lambda: not _daemons(restart), timeout=30, message="the restarted v1 session to end")
        wait_for(lambda: fresh in _v2_sessions(harness), timeout=60, message="a v2 session for the restarted pane")
        rows = {p["session"]: p for p in harness.cli_json("pane", "list", "--project", project_id).get("panes") or []}
        assert restart not in rows
        assert rows[fresh].get("outdated") is False, rows[fresh]
        assert _daemons(close), "the restart ended the other busy v1 session"

        # A close ends the v1 daemon of the pane.
        harness.cli("pane", "close", "--session", close, "--force")
        wait_for(lambda: not _daemons(close), timeout=30, message="the closed pane's v1 session to end")
    except Exception:
        harness.dump_diagnostics(DIAG_ROOT / request.node.name)
        raise
    finally:
        _end_fixture(names)
        harness.cleanup()
