#!/usr/bin/env bats
# The events of a v2 session (src/events.zig, src/session.zig): title, cwd,
# foreground, marks, progress, bell, the heartbeat, the run status and the
# program status (OSC 7501), from a shell that a test types into. test/v2client.py is the client; `zmx
# connect` runs on a pty (test/ptyrun.py).

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

@test "events: title, cwd, bell, progress and the heartbeat" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import time
from v2client import Client
c = Client("s1")
c.attach()
c.wait_msg("state")
c.type("printf '\\033]2;my title\\007\\033]7;file://h/tmp/a%%20b\\007\\007\\033]9;4;1;42\\007'; printf 'done-%s\\n' 1\r")
c.wait_output("done-1")
assert c.wait_msg("title")["title"] == b"my title"
assert c.wait_msg("cwd")["url"] == b"file://h/tmp/a%20b"
c.wait_msg("bell")
assert c.wait_msg("progress") == {"state": "set", "percent": 42}
# The heartbeat: a new one after a quiet window.
beats = len(c.messages("activity"))
time.sleep(0.6)
c.type("printf 'beat-%s\\n' 2\r")
c.wait_output("beat-2")
c.wait_msg("activity", count=beats + 1)
# A progress report that sets work starts a run.
assert c.wait_msg("status")["state"] == "running"

# In one write, an event goes after the output before its sequence and
# before the output after it.
c.type("printf '%s-1\\n\\033]2;between\\007%s-2\\n' aa bb\r")
c.wait_output("bb-2")
c.wait(lambda: any(m["a"]["title"] == b"between" for m in c.messages("title")), what="the title")
def frame_at(pred):
    return next(i for i, (ch, kind, v) in enumerate(c.frames) if ch == 1 and pred(kind, v))
title_at = frame_at(lambda kind, v: kind == 0 and v["t"] == "title" and v["a"]["title"] == b"between")
before_at = frame_at(lambda kind, v: kind == 1 and b"aa-1" in v)
after_at = frame_at(lambda kind, v: kind == 1 and b"bb-2" in v)
assert before_at < title_at < after_at, (before_at, title_at, after_at)
PY
}

@test "events: marks carry the command and the exit code, and the status follows them" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach()
c.wait_msg("state")
c.type("printf '\\033]133;A\\007$ \\033]133;B\\007'; printf '\\033]133;C;cmdline_url=make%%20test\\007'; sleep 0.2; printf '%s-%s\\n\\033]133;D;3\\007' tail 9\r")
end = c.wait_msg("mark", count=4)
kinds = [m["a"]["kind"] for m in c.messages("mark")]
assert kinds[:4] == ["prompt", "input", "output", "end"], kinds
assert c.messages("mark")[2]["a"]["command"] == b"make test"
# A failed command's end carries the end of its output.
assert end == {"kind": "end", "command": b"make test", "exit_code": 3, "output_tail": b"tail-9"}, end
# The command's last output comes before its end mark, also in one write.
end_at = next(i for i, (ch, kind, v) in enumerate(c.frames) if kind == 0 and ch == 1 and v["t"] == "mark" and v["a"]["kind"] == "end")
assert b"tail-9" in b"".join(v for ch, kind, v in c.frames[:end_at] if kind == 1)
assert c.wait_msg("status", count=1) == {"state": "running", "failed": False, "source": "mark", "raw": False}
# A nonzero exit code that no key of the terminal caused is a failed run. The end keeps the source of the run.
assert c.wait_msg("status", count=2) == {"state": "done", "failed": True, "source": "mark", "raw": False}
PY
}

@test "events: a command on the alternate screen is a full-screen run, and a report of work comes and goes" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach()
c.wait_msg("state")
# A script in canonical mode, as top's screen or a shell script with smcup.
c.type("printf '\\033]133;C\\007'; printf '\\033[?1049h\\033]9;4;3\\007'; sleep 1; printf '\\033]9;4;0\\007'; sleep 1; printf '\\033[?1049l'; sleep 1; printf '\\033]133;D;0\\007'\r")
c.wait(lambda: any(m["a"] == {"state": "remove"} for m in c.messages("progress")), what="the removal of the report")
assert c.messages("progress")[0]["a"] == {"state": "indeterminate"}
c.wait(lambda: c.messages("status")[-1]["a"]["state"] == "done", timeout=8, what="the end mark")
states = [(m["a"]["state"], m["a"]["source"], m["a"]["raw"]) for m in c.messages("status")]
# The report does not take the run from the mark. The run is full screen
# from smcup to rmcup, also after the report went, and a plain command after.
assert states == [("running", "mark", False), ("running", "mark", True), ("running", "mark", False), ("done", "mark", False)], states
PY
}

@test "events: top is a full-screen run of its mark" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import time
from v2client import Client
c = Client("s1")
c.attach()
c.wait_msg("state")
# top redraws each second, so it is never quiet: only the full-screen
# test keeps its run from the spinner (`raw`, the app's `commandRuns`).
c.type("printf '\\033]133;C\\007'; TERM=xterm-256color top\r")
c.wait(lambda: any(m["a"]["raw"] for m in c.messages("status")), timeout=5, what="the full-screen run")
time.sleep(4)
assert c.messages("status")[-1]["a"] == {"state": "running", "failed": False, "source": "mark", "raw": True}, c.messages("status")
c.type("q")
c.wait(lambda: not c.messages("status")[-1]["a"]["raw"], timeout=5, what="the end of top")
PY
}

@test "events: a title flood coalesces, and the newest title arrives" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import time
from v2client import Client
c = Client("s1")
c.attach()
c.wait_msg("state")
start = time.time()
c.type("awk 'BEGIN { for (i = 0; i < 5000; i++) printf \"\\033]0;t%d\\007\", i }'; printf 'flood-%s\\n' done\r")
c.wait_output("flood-done")
elapsed_ms = (time.time() - start) * 1000
c.wait(lambda: any(m["a"]["title"] == b"t4999" for m in c.messages("title")), what="the newest title")
titles = [m["a"]["title"] for m in c.messages("title")]
# At most one title at once and one at the end of each 16 ms window.
assert len(titles) <= 2 * (elapsed_ms / 16 + 2), (len(titles), elapsed_ms)
assert len(titles) < 1000, len(titles)
assert titles[-1] == b"t4999", titles[-3:]
PY
}

@test "events: the foreground follows the program that holds the pty" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach(foreground=True)
first = c.wait_msg("foreground")
assert first["idle"] is True, first
c.type("sleep 30\r")
def last():
    return c.messages("foreground")[-1]["a"]
# The group can change before the child `exec`s sleep. On Linux, the name
# also changes before the args. `exec` sets `comm` first, and
# `/proc/<pid>/cmdline` reads empty until the kernel sets the arguments.
# The next read (`poll_interval_ms`) sends the args. Wait for both.
c.wait(
    lambda: b"sleep" in last()["comm"] and last()["args"] == b"sleep 30",
    what="the sleep foreground with its args",
)
assert last()["idle"] is False, last()
c.type(b"\x03")
c.wait(lambda: last()["idle"] is True, what="the idle foreground")
PY
}

@test "events: a client that connects later gets the current state" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
a = Client("s1")
a.attach()
a.wait_msg("state")
a.type("printf '\\033]2;kept\\007\\033]7;file:///srv\\007\\033]9;4;3\\007'; printf 'set-%s\\n' 1\r")
a.wait_output("set-1")
a.wait_msg("status")

b = Client("s1")
b.wait_msg("state")
assert b.wait_msg("title")["title"] == b"kept"
assert b.wait_msg("cwd")["url"] == b"file:///srv"
assert b.wait_msg("progress")["state"] == "indeterminate"
assert b.wait_msg("status")["state"] == "running"
b.attach(foreground=True)
assert b.wait_msg("foreground")["idle"] is True
PY
}

@test "events: only a client that asks gets the foreground" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
a = Client("s1")
a.attach()
b = Client("s1")
b.attach(foreground=True)
b.wait_msg("foreground")
b.type("sleep 30\r")
b.wait(lambda: b"sleep" in b.messages("foreground")[-1]["a"]["comm"], what="the sleep foreground")
assert a.messages("foreground") == [], a.messages("foreground")
# A refresh drops the queue: the client that asked gets the foreground
# again, and the other client still gets none.
count = len(b.messages("foreground"))
b.pane("refresh")
b.wait_msg("foreground", count=count + 1)
ends = len(a.messages("snapshot.end"))
a.pane("refresh")
a.wait_msg("snapshot.end", count=ends + 1)
assert a.messages("foreground") == [], a.messages("foreground")
PY
}

# An idle session with only clients that did not ask for the foreground
# does not wake, once `submit_window_ms` after the last Return is over (the
# session reads the foreground in that time, for a program that prints
# nothing). With a client that asked, it wakes each 500 ms. macOS counts
# each wakeup of the session's poll as an interrupt wakeup
# (`proc_pid_rusage`, as scripts/_harness.py reads it), Linux as a voluntary
# context switch.
@test "events: an idle session wakes only for a client that wants the foreground" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  SESSION_PID=$(python3 "$BATS_TEST_DIRNAME/v2client.py" pid s1) python3 - <<'PY'
import ctypes, os, struct, sys, time
from v2client import Client
pid = int(os.environ["SESSION_PID"])
def switches():
    if sys.platform == "darwin":
        buf = ctypes.create_string_buffer(512)
        # RUSAGE_INFO_V2; ri_interrupt_wkups is at offset 40.
        assert ctypes.CDLL("/usr/lib/libproc.dylib").proc_pid_rusage(pid, 2, buf) == 0
        return struct.unpack_from("Q", buf.raw, 40)[0]
    for line in open("/proc/%d/status" % pid):
        if line.startswith("voluntary_ctxt_switches:"):
            return int(line.split()[1])
def wakeups(seconds=3):
    time.sleep(0.5)
    before = switches()
    time.sleep(seconds)
    return switches() - before
a = Client("s1")
a.attach()
a.type("printf 'idle-%s\\n' 1\r")
a.wait_output("idle-1")
time.sleep(2)
quiet = wakeups()
assert quiet <= 1, quiet
b = Client("s1")
b.attach(foreground=True)
b.wait_msg("foreground")
polled = wakeups()
assert polled >= 4, polled
PY
}

@test "events: connect writes the foreground as v1's APC only when asked" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import os, time
from ptyrun import Pty
os.environ["ZMX_FOREGROUND_EVENTS"] = "1"
p = Pty([os.environ["ZMX"], "_internal", "connect", "s1"])
p.wait_output("\x1b_zmx;foreground;1;")
p.type("sleep 30\r")
p.wait_output(";sleep 30\x1b\\")
p.type(b"\x03")
deadline = time.time() + 10
while p.output.count(b"\x1b_zmx;foreground;1;") < 2:
    assert time.time() < deadline, p.output[-300:]
    p._read()
p.type(b"\x1c")
assert p.wait_exit() == 0

del os.environ["ZMX_FOREGROUND_EVENTS"]
q = Pty([os.environ["ZMX"], "_internal", "connect", "s1"])
q.type("printf 'plain-%s\\n' 1\r")
q.wait_output("plain-1")
assert b"\x1b_zmx;foreground" not in q.output, q.output[-300:]
q.type(b"\x1c")
assert q.wait_exit() == 0
PY
}

@test "events: connect marks the snapshot with APCs only when asked" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import os
from ptyrun import Pty
start, end = b"\x1b_zmx;snapshot;start\x1b\\", b"\x1b_zmx;snapshot;end\x1b\\"
p = Pty([os.environ["ZMX"], "_internal", "connect", "s1"])
p.type("printf '\\033]2;old\\007'; printf 'out-%s\\n' 1\r")
p.wait_output("out-1")
p.type(b"\x1c")
assert p.wait_exit() == 0
assert start not in p.output, p.output[-300:]

os.environ["ZMX_FOREGROUND_EVENTS"] = "1"
q = Pty([os.environ["ZMX"], "_internal", "connect", "s1"])
q.wait_output(end.decode())
# The replayed title is between the two marks.
replay = q.output[q.output.index(start):q.output.index(end)]
assert b"\x1b]2;old\x07" in replay, replay[-300:]
q.type(b"\x1c")
assert q.wait_exit() == 0
PY
}

@test "events: a done or error record is unseen until a client sends seen" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
a = Client("s1")
a.attach()
a.wait_msg("state")

def last():
    m = a.messages("program_status")
    return m[-1]["a"]["records"] if m else []

a.type("printf '\\033]7501;state=error:id=t\\007'; printf 'st-%s\\n' 1\r")
a.wait_output("st-1")
a.wait(lambda: len(last()) == 1, what="the record")
assert last()[0]["state"] == "error" and last()[0]["unseen"] is True, last()

# A client that connects later gets the flag.
b = Client("s1")
b.wait_msg("state")
assert b.wait_msg("program_status")["records"][0]["unseen"] is True

# seen clears it, and the records go again.
a.pane("seen")
a.wait(lambda: last() and last()[0]["unseen"] is False, what="the seen record")
assert last()[0]["state"] == "error", last()
PY
}

@test "events: program status reports become records, and the session answers the query" {
  query_py="$RT/query.py"
  printf '%s\n' \
    'import os, sys, termios, tty' \
    'old = termios.tcgetattr(0)' \
    'tty.setraw(0)' \
    'os.write(1, b"\x1b]7501;?\x07")' \
    'got = b""' \
    'while not got.endswith(b"\x07"): got += os.read(0, 1)' \
    'termios.tcsetattr(0, termios.TCSANOW, old)' \
    'print("reply=" + got[1:-1].decode())' >"$query_py"
  export query_py
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import os
from v2client import Client
a = Client("s1")
a.attach()
a.wait_msg("state")
a.type("python3 " + os.environ["query_py"] + "\r")
a.wait_output("reply=]7501;?:states=idle,working,done,blocked,error")

a.type("printf '\\033]7501;state=working:app=make\\007\\033]7501;state=blocked:id=x:kind=question:msg=QWxsb3cgZWRpdD8=\\007'; printf 'st-%s\\n' 1\r")
a.wait_output("st-1")
a.wait(lambda: any(len(m["a"]["records"]) == 2 for m in a.messages("program_status")), what="two records")
records = a.messages("program_status")[-1]["a"]["records"]
assert records[0]["state"] == "working" and records[0]["app"] == "make", records
assert records[1] == {"id": "x", "state": "blocked", "kind": "question", "app": "make", "msg": "Allow edit?", "unseen": False}, records[1]

# A client that connects later gets the records.
b = Client("s1")
b.wait_msg("state")
assert len(b.wait_msg("program_status")["records"]) == 2

# The shell's exit removes them before the exit message.
a.type("exit\r")
a.wait_msg("exit")
kinds = [v["t"] for ch, kind, v in a.frames if ch == 1 and kind == 0]
last = len(kinds) - 1 - kinds[::-1].index("program_status")
assert a.messages("program_status")[-1]["a"]["records"] == []
assert last < kinds.index("exit"), kinds
PY
}

@test "tty_mode: a client that asks gets the pty's line modes when they change" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach(tty=True)
# The shell's own line editor is not line mode with echo off.
first = c.wait_msg("tty_mode")
assert not (first["canonical"] and not first["echo"]), first
c.type("stty -echo icanon; sleep 2; printf 'noecho-%s\\n' 1\r")
c.wait_output("noecho-1")
c.wait(lambda: {"canonical": True, "echo": False} in [v["a"] for v in c.messages("tty_mode")], 10, "password mode")
# A client that did not ask gets none.
d = Client("s1")
d.attach()
d.wait_msg("state")
d.type("printf 'quiet-%s\\n' 1\r")
d.wait_output("quiet-1")
assert d.messages("tty_mode") == []
PY
}

# v1's tracker rules, in the session: a shell with no marks (sh) gets a run
# for a program that it starts after a Return, and an agent (a program in
# raw mode) gets a run for a reply, which ends after 3 s of quiet output.
@test "events: a program that a shell with no marks starts is a run until the shell is back" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach()
c.wait_msg("state")
c.type("sleep 1\r")
c.wait(lambda: any(m["a"]["state"] == "running" for m in c.messages("status")), what="the run")
c.wait(lambda: c.messages("status")[-1]["a"]["state"] == "done", what="the end of the run")
assert c.messages("attention")[-1]["a"]["unseen"] is True
PY
}

@test "events: a program that a nested shell starts is a run, also when the outer shell has marks" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach()
c.wait_msg("state")
# The outer shell sends a prompt mark (as zsh with shell integration does),
# so its marks own its runs. The nested sh does not get PS1 and sends none.
c.type("PS1=\"$(printf '\\033]133;A\\007')m$ \"\r")
c.wait(lambda: any(m["a"]["kind"] == "prompt" for m in c.messages("mark")), what="the prompt mark")
c.type("sh\r")
c.wait_output("$ sh", timeout=5)
[c._read(0.05) for _ in range(30)]
start = len(c.messages("status"))
# Longer than quiet_ms: with bash 3.2 as sh, the prompt after the run
# then comes after the window of the agent rule.
c.type("sleep 4\r")
c.wait(lambda: any(m["a"]["state"] == "running" for m in c.messages("status")[start:]), what="the run")
c.wait(lambda: c.messages("status")[-1]["a"]["state"] == "done", timeout=15, what="the end of the run")
assert c.messages("attention")[-1]["a"]["unseen"] is True
# The nested shell's prompt after the run starts no second run.
[c._read(0.05) for _ in range(80)]
assert [m["a"]["state"] for m in c.messages("status")[start:]] == ["running", "done"]
PY
}

@test "events: a reply of a raw program is a run that ends when its output is quiet" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import os, time
from v2client import Client
c = Client("s1")
c.attach()
c.wait_msg("state")
path = os.path.join(os.environ["RT"], "agent.py")
# The agent: raw mode, and for each Return a sparse reply, one line each
# 0.5 s for 1.5 s, as the review's slow agent printed.
agent = ("import sys,time,tty;tty.setraw(0);print('ready',end='\\r\\n',flush=True)\n"
         "while sys.stdin.read(1)!='q':\n"
         " [time.sleep(0.5) or print('line',end='\\r\\n',flush=True) for _ in range(3)]\n")
open(path, "w").write(agent)
c.type("python3 %s\r" % path)
c.wait_output("ready")
time.sleep(4)
start = len(c.messages("status"))
c.type("\r")
c.wait(lambda: any(m["a"]["state"] == "running" for m in c.messages("status")[start:]), what="the run of the reply")
c.wait(lambda: c.messages("status")[-1]["a"]["state"] == "done", timeout=8, what="the end of the reply")
assert c.messages("attention")[-1]["a"]["unseen"] is True
c.type("q")
PY
}

@test "events: a redraw after a resize is not new output, and output after a resize is" {
  cat >"$RT/program.py" <<'PY'
import os, signal, sys, time
# A prompt with a part at the right, so each width changes the cells.
def draw():
    cols = os.get_terminal_size(1).columns
    os.write(1, b"\r\x1b[J\x1b[%dGright\rgarden > " % (cols - 8))
# Prints a line in answer to the second resize.
count = 0
def resized(*_):
    global count
    count += 1
    draw()
    if count == 2:
        os.write(1, b"\r\nbuild failed\r\n")
signal.signal(signal.SIGWINCH, resized)
draw()
while True:
    time.sleep(1)
PY
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import os, time
from v2client import Client
def settle(c, seconds):
    end = time.time() + seconds
    while time.time() < end:
        c._read(0.05)
c = Client("s1")
c.attach()
c.wait_msg("state")
c.type("printf '\\033]133;C\\007'; exec python3 %s/program.py\r" % os.environ["RT"])
c.wait_output("garden > ")
settle(c, 1)
c.pane("seen")
settle(c, 1)
before = len(c.messages("attention"))
drawn = c.output.count(b"garden > ")
c.pane("resize", cols=50, rows=24)
c.wait(lambda: c.output.count(b"garden > ") > drawn, what="the redraw")
settle(c, 1.2)
marks = [m["a"]["output"] for m in c.messages("attention")[before:]]
assert True not in marks, marks
c.pane("resize", cols=40, rows=24)
c.wait(lambda: any(m["a"]["output"] for m in c.messages("attention")[before:]), what="the mark of the output")
PY
}

@test "events: a resize to the same size does not hide output" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach()
c.wait_msg("state")
c.type("printf '\\033]133;C\\007'; sh -c 'echo ready; sleep 2; echo ready; sleep 30'\r")
c.wait_output("ready\r\n")
c.pane("seen")
before = len(c.messages("attention"))
c.pane("resize", cols=80, rows=24)
c.wait(lambda: c.output.count(b"ready\r\n") == 2, what="the second line")
c.wait(lambda: any(m["a"]["output"] for m in c.messages("attention")[before:]), timeout=3, what="the mark of the output")
PY
}
