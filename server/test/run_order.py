"""The steps of the run order tests (test/run_order_v2.bats, issue 1542): an
app that made a pane with a start command, and `macterm pane run` for the
same pane at once. The app holds the start command until the server asks it
for the pane's view (`pane.surface`), as `PaneSession.heldInput` does. The
shell writes each line that it reads to a file, so the test reads the order
in which the lines reached the shell.

Run it by hand to count: `python3 run_order.py <case> <runs>`, with
`MACTERM_RUNTIME_DIR`, `MACTERM_STATE_DIR` and `ZMX` set and a server up."""

import os
import signal
import subprocess
import sys
import time

from v2client import Client, ServerClient, CONTROL

ZMX = os.environ.get("ZMX", "zmx")


class App:
    """The app: it serves the app actions and owns the panes."""

    def __init__(self):
        self.app = ServerClient(level=3)
        self.app.call("app.serve")
        self.done = set()
        self.views = {}
        self.held = {}
        self.project = None
        # Seconds before each answer to `pane.surface`: a slow app.
        self.delay = 0

    def pane(self, session):
        """A local pane of the model that names `session`, in a tab of its
        own."""
        if self.project is None:
            self.project = "p-order-%d" % os.getpid()
            self.app.call("project.create", id=self.project, name="Order", path="/tmp")
        tab = "t-" + session
        self.app.call("tab.create", project=self.project, id=tab, root={"t": "pane", "a": {"id": "a-" + session, "session": session}})

    def start(self, session, out, start_command, slow=0.3):
        """Makes the session as the app does after it made the pane, with a
        shell that starts slowly, then attaches a view that holds
        `start_command`."""
        script = "sleep %s; stty -echo; while IFS= read -r l; do printf '%%s\\n' \"$l\" >> %s; done" % (slow, out)
        self.app.call("session.create", id=session, command=[b"/bin/sh", b"-c", script.encode()])
        view = Client(session)
        view.attach()
        view.wait_msg("state")
        self.views[session] = view
        self.held[session] = start_command

    def serve(self):
        """Answers each request of the server that has no answer yet. The
        answer to `pane.surface` with input comes after the view wrote the
        held start command, as `PaneSession.flushHeldInput` does."""
        for v in self.app.control():
            if not isinstance(v, dict) or "m" not in v or v["id"] in self.done:
                continue
            self.done.add(v["id"])
            if v["m"] != "pane.surface":
                self.app.send_msg(CONTROL, {"re": v["id"], "err": {"code": "unknown_method", "message": "No such action."}})
                continue
            sid = v["a"]["id"]
            if sid not in self.views:
                self.app.send_msg(CONTROL, {"re": v["id"], "err": {"code": "not_found", "message": "No pane."}})
                continue
            time.sleep(self.delay)
            held = self.held.pop(sid, None)
            if held and v["a"].get("input"):
                self.views[sid].type(held)
            self.app.send_msg(CONTROL, {"re": v["id"], "ok": {"surface": {"read_only": False, "option_as_alt": "true"}}})

    def pump(self, until, timeout=10, what="condition"):
        deadline = time.time() + timeout
        while not until():
            assert time.time() < deadline, "timed out waiting for %s" % what
            self.serve()
            self.app._read(0.02)
        self.serve()

    def pump_for(self, seconds):
        """Serves the server's requests for this time: the CLI asks the app
        for the project's view before it sends its input."""
        end = time.time() + seconds
        self.pump(lambda: time.time() >= end, timeout=seconds + 5)

    def pid(self, session):
        return {x["id"]: x for x in self.app.call("session.list")["sessions"]}[session]["pid"]


def pane_run(session, text):
    return subprocess.Popen([ZMX, "pane", "run", "--session", session, "--", text],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def finished(proc):
    out, err = proc.communicate()
    return proc.returncode, out.decode(), err.decode()


def lines(path, count, timeout=10):
    deadline = time.time() + timeout
    while True:
        text = open(path).read() if os.path.exists(path) else ""
        if len(text.splitlines()) >= count:
            return text.splitlines()
        assert time.time() < deadline, "the shell read %r" % text
        time.sleep(0.02)


def late_session(app, n, tmp):
    """`pane run` comes before the app made the pane's session."""
    session = "order-late-%d-%d" % (os.getpid(), n)
    out = os.path.join(tmp, session + ".txt")
    app.pane(session)
    proc = pane_run(session, "echo B")
    # The app makes the session after the CLI sent its input.
    app.pump_for(0.3)
    app.start(session, out, b"echo A\n")
    app.pump(lambda: proc.poll() is not None, what="pane run")
    code, _, err = finished(proc)
    assert code == 0, err
    assert "zmx" not in err, err
    return lines(out, 2)


def both_ready(app, n, tmp):
    """The start command and the input of `pane run` are both in the
    session's sockets when it reads them: the session is stopped while the
    app and the server write. The session reads the server's socket first
    in its loop. On macOS the poll after the stop gave the app's socket
    first on main too, so this case is a guard, not a test that fails on
    main."""
    session = "order-ready-%d-%d" % (os.getpid(), n)
    out = os.path.join(tmp, session + ".txt")
    app.pane(session)
    app.start(session, out, b"echo A\n", slow=0)
    pid = app.pid(session)
    os.kill(pid, signal.SIGSTOP)
    try:
        proc = pane_run(session, "echo B")
        app.pump(lambda: proc.poll() is not None, what="pane run")
    finally:
        os.kill(pid, signal.SIGCONT)
    code, _, err = finished(proc)
    assert code == 0, err
    return lines(out, 2)


CASES = {"late_session": late_session, "both_ready": both_ready}


def run(case, runs, tmp):
    app = App()
    wrong = []
    for n in range(runs):
        got = CASES[case](app, n, tmp)
        if got != ["echo A", "echo B"]:
            wrong.append((n, got))
    return wrong


if __name__ == "__main__":
    case, runs = sys.argv[1], int(sys.argv[2])
    tmp = os.environ.get("ORDER_DIR") or os.path.join(os.environ["MACTERM_RUNTIME_DIR"], "order")
    os.makedirs(tmp, exist_ok=True)
    wrong = run(case, runs, tmp)
    print("%s: %d of %d wrong %r" % (case, len(wrong), runs, wrong))
    sys.exit(1 if wrong else 0)
