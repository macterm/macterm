#!/usr/bin/env bats
# The v2 server (src/server.zig and the files it names): `zmx _internal server`, its socket in the runtime
# directory, and its requests and events on channel 0. test/v2client.py is
# the client.

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

# The helper's teardown, and the fake that a test starts.
teardown() {
  if [[ -f "$RT/fake.pid" ]]; then kill "$(<"$RT/fake.pid")" 2>/dev/null || true; fi
  local sock pid
  if [[ -S "$MACTERM_RUNTIME_DIR/.server" ]]; then
    pid=$(python3 "$BATS_TEST_DIRNAME/v2client.py" server-pid 2>/dev/null) && kill -KILL "$pid" 2>/dev/null || true
  fi
  for sock in "$MACTERM_RUNTIME_DIR"/*; do
    [[ -S "$sock" ]] || continue
    pid=$(python3 "$BATS_TEST_DIRNAME/v2client.py" pid "$(basename "$sock")" 2>/dev/null) || continue
    kill -TERM "$pid" 2>/dev/null || true
  done
  rm -rf "$RT"
}

mode_of() {
  if stat -c %a "$1" >/dev/null 2>&1; then stat -c %a "$1"; else stat -f %Lp "$1"; fi
}

@test "server: starts once, and its socket belongs to the user only" {
  run "$ZMX" _internal server
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -S "$MACTERM_RUNTIME_DIR/.server" ]
  [ "$(mode_of "$MACTERM_RUNTIME_DIR")" = "700" ]
  [ "$(mode_of "$MACTERM_RUNTIME_DIR/.server")" = "600" ]
  first=$(python3 "$BATS_TEST_DIRNAME/v2client.py" server-pid)

  # A second start finds the first server and leaves it.
  run "$ZMX" _internal server
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ "$(python3 "$BATS_TEST_DIRNAME/v2client.py" server-pid)" = "$first" ]
}

@test "server: hello, then a refusal for a low level or a CLI of another build" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient()
c.wait(lambda: c.control(), what="hello")
h = c.control()[0]
assert h["role"] == "server" and h["level"] >= 1 and h["epoch"] != 0, h

low = ServerClient(level=0, min_level=0)
low.wait_closed()
assert low.control()[1] == {"reason": "level_too_low", "needs_level": 1}, low.control()

cli = ServerClient(role="cli", build="another")
cli.wait_closed()
assert cli.control()[1]["reason"] == "build_mismatch", cli.control()

# A method that the server does not have: an error, and the link stays.
res = c.request("pane.teleport")
assert res["err"]["code"] == "unknown_method", res
assert c.call("session.list") == {"sessions": []}

# Each start has a new epoch.
import os, signal
from v2client import wait_dead
pid = c.peer_pid()
os.kill(pid, signal.SIGKILL)
wait_dead(pid)
os.system(os.environ["ZMX"] + " _internal server")
again = ServerClient()
again.wait(lambda: again.control(), what="hello")
assert again.control()[0]["epoch"] != h["epoch"]
PY
}

@test "server: create, attach, list, info, kill" {
  "$ZMX" _internal server
  python3 - <<'PY'
import os
from v2client import Client, ServerClient, alive, wait_dead
c = ServerClient()
s = c.call("session.create", id="s1", command=[b"/bin/sh"], cols=90, rows=30, cwd=os.environ["RT"].encode())["session"]
assert s["id"] == "s1" and s["state"] == "running", s
assert s["pid"] > 0 and s["shell_pid"] > 0 and (s["cols"], s["rows"]) == (90, 30), s
assert s["pty"].startswith(b"/dev/"), s
assert os.path.exists(os.path.join(os.environ["MACTERM_RUNTIME_DIR"], "s1"))

# A client attaches to the session's own socket, not through the server.
a = Client("s1")
a.attach(90, 30)
a.type("pwd; printf 'mark-%s\\n' 42\r")
a.wait_output("mark-42")
assert os.path.realpath(os.environ["RT"]).encode() in a.output, a.output

# The same id again: the same session, not a second one.
again = c.call("session.create", id="s1", command=[b"/bin/sh"])["session"]
assert again["pid"] == s["pid"], again

# Two creates of one new id at the same time start one session.
from v2client import CONTROL
c.send_msg(CONTROL, {"id": 900, "m": "session.create", "a": {"id": "s2", "command": [b"/bin/sh"]}})
c.send_msg(CONTROL, {"id": 901, "m": "session.create", "a": {"id": "s2", "command": [b"/bin/sh"]}})
both = lambda: [v for v in c.control() if isinstance(v, dict) and v.get("re") in (900, 901)]
c.wait(lambda: len(both()) == 2, what="two responses")
assert both()[0]["ok"]["session"]["pid"] == both()[1]["ok"]["session"]["pid"], both()
c.call("session.kill", id="s2")

assert list(c.sessions()) == ["s1"], c.sessions()
assert c.call("session.info", id="s1")["session"]["pid"] == s["pid"]
assert c.request("session.info", id="nope")["err"]["code"] == "not_found"

assert c.call("session.kill", id="s1") == {}
c.wait_event("session.exit", lambda a: a["id"] == "s1")
assert c.sessions() == {}, c.sessions()
assert not os.path.exists(os.path.join(os.environ["MACTERM_RUNTIME_DIR"], "s1"))
wait_dead(s["pid"])
wait_dead(s["shell_pid"])
a.wait_closed()
assert c.request("session.kill", id="s1")["err"]["code"] == "not_found"
PY
}

@test "server: create refuses a bad id or folder, and says why a start failed" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient()
for args in ({"id": "a/b"}, {"id": ".hidden"}, {"id": "--cwd"}, {"id": "ok", "cwd": b"relative"},
             {"id": "ok", "cwd": b"/tmp\x00x"}, {"id": "ok", "command": [b"sh\x00"]}, {"id": "ok", "cols": 0}):
    res = c.request("session.create", **args)
    assert res["err"]["code"] == "invalid_args", (args, res)
res = c.request("session.create", id="x", cwd=b"/no/such/folder")
assert res["err"]["code"] == "start_failed", res
assert "/no/such/folder" in res["err"]["message"], res
assert c.sessions() == {}
PY
}

@test "server: an exit is an event, and the session keeps its status until a client reads it" {
  "$ZMX" _internal server
  python3 - <<'PY'
import time
from v2client import ServerClient, alive, wait_dead
c = ServerClient()
s = c.call("session.create", id="e1", command=[b"/bin/sh", b"-c", b"sleep 0.3; exit 7"])["session"]
ev = c.wait_event("session.exit")
assert ev == {"id": "e1", "code": 7}, ev
# The event is not a read: the session keeps the status.
time.sleep(0.3)
assert alive(s["pid"]), s

# A create without replace_exited does not read it either.
r = c.request("session.create", id="e1", command=[b"/bin/sh"])
assert r["err"]["code"] == "exited", r
assert alive(s["pid"]), s

# An info that shows the status is a read: the server ends the session.
info = c.call("session.info", id="e1")["session"]
assert info["state"] == "exited" and info["code"] == 7, info
wait_dead(info["pid"])
assert c.sessions() == {}
# One exit event for each session.
assert len(c.events("session.exit")) == 1, c.events()

# A list that shows the status is a read too.
s = c.call("session.create", id="e2", command=[b"/bin/sh", b"-c", b"exit 3"])["session"]
c.wait_event("session.exit", lambda a: a["id"] == "e2")
d = ServerClient()
assert d.sessions()["e2"]["code"] == 3
wait_dead(s["pid"])
assert c.sessions() == {}
PY
}

@test "server: a create with replace_exited ends an exited session and starts a new one" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient, Client, alive, wait_dead
c = ServerClient()
old = c.call("session.create", id="r1", command=[b"/bin/sh", b"-c", b"exit 5"])["session"]
c.wait_event("session.exit", lambda a: a["id"] == "r1")
new = c.call("session.create", id="r1", command=[b"/bin/sh"], replace_exited=True)["session"]
assert new["state"] == "running" and new["pid"] != old["pid"], (old, new)
wait_dead(old["pid"])
assert c.sessions()["r1"]["pid"] == new["pid"]
a = Client("r1")
a.attach()
a.type("printf 'new-%s\\n' shell\r")
a.wait_output("new-shell")
a.close()

# A running session is given out as it is.
same = c.call("session.create", id="r1", command=[b"/bin/sh"], replace_exited=True)["session"]
assert same["pid"] == new["pid"], same
c.call("session.kill", id="r1")
assert c.sessions() == {}
PY
}

@test "server: a kill -9 of the server ends no session, and a new server lists them with their exit status" {
  "$ZMX" _internal server
  python3 - <<'PY'
import os, signal, time
from v2client import Client, ServerClient, alive, wait_dead
c = ServerClient()
run = c.call("session.create", id="run", command=[b"/bin/sh"])["session"]
done = c.call("session.create", id="done", command=[b"/bin/sh", b"-c", b"exit 3"])["session"]
later = c.call("session.create", id="later", command=[b"/bin/sh"])["session"]
c.wait_event("session.exit", lambda a: a["id"] == "done")

server = c.peer_pid()
os.kill(server, signal.SIGKILL)
wait_dead(server)

# With no server, a shell exits, and its session keeps the status.
a = Client("later")
a.attach()
a.type("exit 5\r")
a.wait_msg("exit")
a.close()
time.sleep(0.2)
for s in (run, done, later):
    assert alive(s["pid"]), s

os.system(os.environ["ZMX"] + " _internal server")
n = ServerClient()
got = n.sessions()
assert sorted(got) == ["done", "later", "run"], got
assert got["run"]["state"] == "running" and got["run"]["pid"] == run["pid"], got
assert got["done"]["state"] == "exited" and got["done"]["code"] == 3, got
assert got["later"]["state"] == "exited" and got["later"]["code"] == 5, got

# The list read the exit status: the new server ends those sessions.
for s in (done, later):
    wait_dead(s["pid"])
assert sorted(n.sessions()) == ["run"], n.sessions()
n.call("session.kill", id="run")
assert n.sessions() == {}
wait_dead(run["pid"])
PY
}

@test "server: server.exit leaves every session running" {
  "$ZMX" _internal server
  python3 - <<'PY'
import os
from v2client import Client, ServerClient, alive, wait_dead
c = ServerClient()
s = c.call("session.create", id="keep", command=[b"/bin/sh"])["session"]
old = c.peer_pid()
assert c.call("server.exit") == {}
# The socket is gone when the reply comes, so a start right after it
# starts a new server.
assert not os.path.exists(os.path.join(os.environ["MACTERM_RUNTIME_DIR"], ".server"))
assert os.system(os.environ["ZMX"] + " _internal server") == 0
c.wait_closed()
assert alive(s["pid"])

a = Client("keep")
a.attach()
a.type("printf 'still-%s\\n' here\r")
a.wait_output("still-here")

n = ServerClient()
assert n.peer_pid() != old
assert n.sessions()["keep"]["pid"] == s["pid"]
n.call("session.kill", id="keep")
PY
}

@test "server: a session of another build at the lowest level is listed" {
  "$ZMX" _internal server
  # A session process as an older build answers: the lowest level that the
  # server accepts, another build, a cap and fields that this build does not
  # know.
  python3 - "$RT" <<'PY' &
import os, socket, sys
sys.path.insert(0, os.environ["PYTHONPATH"])
from v2client import pack, frame, unpack, MSG, CONTROL, PANE
rt = sys.argv[1]
open(os.path.join(rt, "fake.pid"), "w").write(str(os.getpid()))
path = os.path.join(os.environ["MACTERM_RUNTIME_DIR"], "old1")
l = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
l.bind(path + ".tmp")
os.rename(path + ".tmp", path)
l.listen(4)
open(os.path.join(rt, "fake.ready"), "w").close()
while True:
    conn, _ = l.accept()
    conn.sendall(frame(CONTROL, MSG, pack({"level": 1, "min_level": 1, "build": "1.0.0-old", "role": "session",
                                            "epoch": 9, "caps": ["later-cap"], "later": True})))
    conn.sendall(frame(PANE, MSG, pack({"t": "state", "a": {"pid": os.getpid(), "shell_pid": os.getpid(),
                                         "pty": b"/dev/ttys999", "cols": 80, "rows": 24, "later": 1}})))
    data = b""
    while len(data) < 9 or len(data) < 9 + int.from_bytes(data[:4], "little"):
        data += conn.recv(4096)
    hello, _ = unpack(data, 9)
    open(os.path.join(rt, "fake.hello.tmp"), "w").write(hello["role"])
    os.rename(os.path.join(rt, "fake.hello.tmp"), os.path.join(rt, "fake.hello"))
PY
  for _ in $(seq 50); do [[ -f "$RT/fake.ready" ]] && break; sleep 0.1; done
  # The server reads sessions at start: a new server finds the fake.
  pid=$(python3 "$BATS_TEST_DIRNAME/v2client.py" server-pid)
  kill -KILL "$pid"
  while kill -0 "$pid" 2>/dev/null; do sleep 0.05; done
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient()
s = c.sessions()["old1"]
assert s["state"] == "running" and s["build"] == "1.0.0-old" and s["level"] == 1, s
assert s["pty"] == b"/dev/ttys999", s
PY
  for _ in $(seq 50); do [[ -f "$RT/fake.hello" ]] && break; sleep 0.1; done
  [ "$(<"$RT/fake.hello")" = "server" ]
}

@test "server: exits when it has no session and no client" {
  "$ZMX" _internal server
  python3 - <<'PY'
import os, time
from v2client import ServerClient, alive, wait_dead
c = ServerClient()
pid = c.peer_pid()
c.call("session.create", id="s1", command=[b"/bin/sh"])["session"]
c.close()
# A session keeps it running.
time.sleep(6)
assert alive(pid)
c = ServerClient()
c.call("session.kill", id="s1")
# A client alone keeps it running.
time.sleep(6)
assert alive(pid)
c.close()
wait_dead(pid, timeout=10)
assert not os.path.exists(os.path.join(os.environ["MACTERM_RUNTIME_DIR"], ".server"))
PY
}

@test "server: a kill ends a shell that ignores SIGHUP" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient, wait_dead
c = ServerClient()
s = c.call("session.create", id="stubborn", command=[b"/bin/sh", b"-c", b"trap '' HUP; while :; do sleep 1; done"])["session"]
c.call("session.kill", id="stubborn")
wait_dead(s["pid"])
wait_dead(s["shell_pid"])
assert c.sessions() == {}
PY
}

@test "server: a session whose level is too low is listed as refused, until it ends" {
  # A session that speaks only level 0: the server refuses it.
  python3 - "$RT" <<'PY' &
import os, socket, sys
sys.path.insert(0, os.environ["PYTHONPATH"])
from v2client import pack, frame, MSG, CONTROL
rt = sys.argv[1]
open(os.path.join(rt, "fake.pid"), "w").write(str(os.getpid()))
os.makedirs(os.environ["MACTERM_RUNTIME_DIR"], mode=0o700, exist_ok=True)
path = os.path.join(os.environ["MACTERM_RUNTIME_DIR"], "old0")
l = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
l.bind(path)
l.listen(4)
open(os.path.join(rt, "fake.ready"), "w").close()
while True:
    conn, _ = l.accept()
    try:
        conn.sendall(frame(CONTROL, MSG, pack({"level": 0, "min_level": 0, "build": "0.9.0", "role": "session",
                                                "epoch": 9, "caps": []})))
        # A real session keeps its end open until the server closes it. If
        # the fake closes first, the server's hello write can fail. The
        # server then takes the session for gone and does not list it.
        while conn.recv(4096):
            pass
    except OSError:
        pass  # The server's check connects and closes at once.
    conn.close()
PY
  for _ in $(seq 50); do [[ -f "$RT/fake.ready" ]] && break; sleep 0.1; done
  "$ZMX" _internal server
  python3 - <<'PY'
import os, signal
from v2client import ServerClient, wait_dead
c = ServerClient()
s = c.sessions()["old0"]
assert s["state"] == "refused" and s["build"] == "0.9.0" and s["level"] == 0, s
assert "pid" not in s, s
assert c.request("session.kill", id="old0")["err"]["code"] == "refused"

pid = int(open(os.path.join(os.environ["RT"], "fake.pid")).read())
os.kill(pid, signal.SIGKILL)
wait_dead(pid)
assert c.sessions() == {}, c.sessions()
PY
}

@test "server: command.run returns the output and the status, and ends a command that runs too long" {
  "$ZMX" _internal server
  python3 - <<'PY'
import os, time
from v2client import ServerClient
c = ServerClient()
rt = os.environ["RT"].encode()

r = c.call("command.run", argv=[b"/bin/sh", b"-c", b"pwd; printf out; echo err >&2; exit 3"], cwd=rt)
assert r["output"] == os.path.realpath(os.environ["RT"]).encode() + b"\nout", r
assert r["code"] == 3 and not r.get("truncated"), r

# No cwd: the home folder.
r = c.call("command.run", argv=[b"/bin/sh", b"-c", b"pwd"])
assert r["output"].rstrip(b"\n") == os.path.realpath(os.environ["HOME"]).encode(), r

# More than the cap: the command still ends, and the output is cut.
r = c.call("command.run", argv=[b"/bin/sh", b"-c", b"head -c 600000 /dev/zero"])
assert len(r["output"]) == 512 * 1024 and r["truncated"] and r["code"] == 0, (len(r["output"]), r.get("truncated"))

# A child that keeps stdout open past the deadline: the group gets SIGKILL.
start = time.monotonic()
res = c.request("command.run", argv=[b"/bin/sh", b"-c", b"sleep 30 & sleep 30"], timeout_ms=300)
assert res["err"]["code"] == "timeout", res
assert time.monotonic() - start < 5

# A command that closes stdout and outlives the deadline still ends.
res = c.request("command.run", argv=[b"/bin/sh", b"-c", b"exec >&-; sleep 30"], timeout_ms=300)
assert res["err"]["code"] == "timeout", res

# SIGPIPE has its default, not the server's SIG_IGN.
r = c.call("command.run", argv=[b"/usr/bin/perl", b"-e", b"print $SIG{PIPE} // q(default)"])
assert r["output"] == b"default", r

for bad in (dict(argv=[b"sh"]), dict(argv=[]), dict(argv=[b"/bin/sh"], cwd=b"rel"), dict(argv=[b"/bin/sh"], timeout_ms=0)):
    res = c.request("command.run", **bad)
    assert res["err"]["code"] == "invalid_args", (bad, res)

# The link still works.
assert c.call("session.list") == {"sessions": []}
PY
}

@test "server: file.read gives a part of a regular file, its size and its time" {
  "$ZMX" _internal server
  python3 - <<'PY'
import os, stat
from v2client import ServerClient
c = ServerClient()
rt = os.environ["RT"]
path = os.path.join(rt, "read.md")
data = bytes(range(256)) * 5000
with open(path, "wb") as f:
    f.write(data)
os.utime(path, ns=(1_700_000_000_123_456_789, 1_700_000_000_123_456_789))
p = path.encode()

# A range in the middle.
r = c.call("file.read", path=p, offset=1000, length=300)
assert r["data"] == data[1000:1300], len(r["data"])
assert r["size"] == len(data), r["size"]
assert r["modified_ns"] == 1_700_000_000_123_456_789, r["modified_ns"]

# No offset and no length: the first MiB.
r = c.call("file.read", path=p)
assert r["data"] == data[:1024 * 1024], len(r["data"])

# The end of the file: fewer bytes, then none.
r = c.call("file.read", path=p, offset=len(data) - 10, length=100)
assert r["data"] == data[-10:], r["data"]
r = c.call("file.read", path=p, offset=len(data), length=100)
assert r["data"] == b"" and r["size"] == len(data), r
r = c.call("file.read", path=p, offset=len(data) + 5, length=100)
assert r["data"] == b"" and r["size"] == len(data), r

# Length 0: only the size and the time.
r = c.call("file.read", path=p, length=0)
assert r["data"] == b"" and r["size"] == len(data), r

# A symbolic link is followed.
os.symlink(path, os.path.join(rt, "link.md"))
r = c.call("file.read", path=os.path.join(rt, "link.md").encode(), length=4)
assert r["data"] == data[:4], r

def error(**args):
    res = c.request("file.read", **args)
    assert "err" in res, (args, res)
    return res["err"]["code"]

assert error(path=os.path.join(rt, "gone.md").encode()) == "not_found"
assert error(path=(path + "/below").encode()) == "not_found"
assert error(path=rt.encode()) == "invalid_args"
assert error(path=b"read.md") == "invalid_args"
assert error(path=b"/a\0b") == "invalid_args"
assert error(path=p, length=1024 * 1024 + 1) == "invalid_args"
loop = os.path.join(rt, "loop")
os.symlink(loop, loop)
assert error(path=loop.encode()) == "not_found"
assert error(path=b"/" + b"a" * 5000) == "not_found"

# A FIFO with no writer does not stop the server.
fifo = os.path.join(rt, "fifo")
os.mkfifo(fifo)
assert error(path=fifo.encode()) == "invalid_args"

# A path that changes from a file to a FIFO between reads does not stop the
# server: the server checks the kind of what it opened, not of the path.
import threading
flip = os.path.join(rt, "flip")
os.symlink(p.decode(), flip)
stop = threading.Event()
def swap():
    n = 0
    while not stop.is_set():
        tmp = os.path.join(rt, "flip.tmp")
        os.symlink(fifo if n % 2 else p.decode(), tmp)
        os.replace(tmp, flip)
        n += 1
t = threading.Thread(target=swap)
t.start()
try:
    for _ in range(300):
        res = c.request("file.read", path=flip.encode(), length=4)
        assert res.get("err", {}).get("code", "invalid_args") == "invalid_args", res
finally:
    stop.set()
    t.join()

# No permission. Root reads all files, so the check needs another user.
closed = os.path.join(rt, "closed.md")
with open(closed, "wb") as f:
    f.write(b"secret")
os.chmod(closed, 0)
if os.geteuid() == 0:
    print("# skip: root reads a file with no permission", flush=True)
else:
    assert error(path=closed.encode()) == "forbidden"

# The link still works.
assert c.call("session.list") == {"sessions": []}
PY
}

@test "server: file.read is new at level 4, and a client of level 3 still gets its methods" {
  "$ZMX" _internal server
  python3 - <<'PY'
import json, os, subprocess
from v2client import ServerClient
# A client reads the level in the server's hello before it sends file.read.
c = ServerClient(level=3)
c.wait(lambda: c.control(), what="hello")
assert c.control()[0]["level"] >= 4, c.control()[0]
listed = json.loads(subprocess.check_output([os.environ["ZMX"], "api", "list", "--json"]))
since = [x["since"] for x in listed["methods"] if x["name"] == "file.read"]
assert since == [4], since
assert c.call("session.list") == {"sessions": []}
PY
}

@test "server: system.stats gives the counters of the machine, and makes no session" {
  "$ZMX" _internal server
  python3 - <<'PY'
import time
from v2client import ServerClient
c = ServerClient()
first = c.call("system.stats")
time.sleep(0.2)
second = c.call("system.stats")
assert second["time_ms"] > first["time_ms"], (first, second)
cpu = second["cpu"]
assert cpu["cores"] > 0 and cpu["busy"] <= cpu["total"], cpu
assert cpu["total"] >= first["cpu"]["total"], (first, second)
memory = second["memory"]
assert 0 < memory["used"] <= memory["total"], memory
for interface in second["interfaces"]:
    assert set(interface) == {"index", "received", "sent", "packets_in", "packets_out"}, interface
assert c.call("session.list") == {"sessions": []}
PY
}

@test "server: system.ports gives the listeners of the named sessions only, and says which are on loopback" {
  "$ZMX" _internal server
  cat >"$RT/listen.py" <<'PY'
import socket, sys, time
family = socket.AF_INET6 if ":" in sys.argv[1] else socket.AF_INET
s = socket.socket(family, socket.SOCK_STREAM)
s.bind((sys.argv[1], 0))
s.listen()
with open(sys.argv[2], "w") as f:
    f.write(str(s.getsockname()[1]))
while True:
    time.sleep(1)
PY
  python3 - <<'PY'
import os, sys, time
from v2client import ServerClient
rt = os.environ["RT"]
c = ServerClient()

def listener(session, address, name):
    path = os.path.join(rt, name)
    command = [b"/bin/sh", b"-c", b'"$0" "$1" "$2" "$3"; true', sys.executable.encode(),
               os.path.join(rt, "listen.py").encode(), address.encode(), path.encode()]
    c.call("session.create", id=session, command=command)
    deadline = time.time() + 10
    while not (os.path.exists(path) and open(path).read()):
        assert time.time() < deadline, "no port from " + name
        time.sleep(0.05)
    return int(open(path).read())

everywhere = listener("all4", "0.0.0.0", "p1")
local = listener("local4", "127.0.0.1", "p2")
everywhere6 = listener("all6", "::", "p3")
local6 = listener("local6", "::1", "p4")
other = listener("other", "0.0.0.0", "p5")

def ports(*sessions):
    return {p["port"]: p for p in c.call("system.ports", sessions=list(sessions))["ports"]}

found = ports("all4", "local4", "all6", "local6")
assert sorted(found) == sorted([everywhere, local, everywhere6, local6]), (found, other)
assert not found[everywhere]["loopback"] and not found[everywhere6]["loopback"], found
assert found[local]["loopback"] and found[local6]["loopback"], found
# Linux gives the name of comm (python3), and macOS the name of the file (Python).
assert all("python" in p["process"].lower() for p in found.values()), found
assert list(ports("other")) == [other]
assert ports() == {} and ports("nope") == {}

# A port that stops goes away.
c.call("session.kill", id="all4")
assert list(ports("all4", "local4")) == [local]
PY
}

@test "server: attention flags survive a server restart, and pane.seen clears them with an event to a second client" {
  "$ZMX" _internal server
  python3 - <<'PY'
import os
from v2client import Client, ServerClient
c = ServerClient()
c.call("session.create", id="att", command=[b"/bin/sh"])
a = Client("att")
a.attach()
a.type("printf '\\033]133;C\\007\\033]133;D;0\\007\\007'\r")
c.wait_event("pane.attention", lambda x: x["id"] == "att" and x["unseen"] and x["bell"])
assert c.sessions()["att"]["unseen"] is True
c.call("server.exit")
assert os.system(os.environ["ZMX"] + " _internal server") == 0
c.wait_closed()

# A new server reads the flags again from the session.
n = ServerClient()
s = n.sessions()["att"]
assert s["unseen"] is True and s["bell"] is True and s["failed"] is False
second = ServerClient()
assert n.call("pane.seen", id="att") == {}
for client in (n, second):
    ev = client.wait_event("pane.attention", lambda x: x["id"] == "att" and not x["unseen"])
    assert ev["bell"] is False
assert n.sessions()["att"]["unseen"] is False
# The answer is also sent when nothing is set.
assert n.call("pane.seen", id="att") == {}
assert n.request("pane.seen", id="nope")["err"]["code"] == "not_found"
n.call("session.kill", id="att")
PY
}

@test "server: a list, an info and a create wait for all that a session says when the server connects" {
  # A session says hello, its state, its flags and its exit status, in this
  # order. This one waits before the flags, as a slow session does.
  python3 - "$RT" <<'PY' &
import os, socket, sys, threading, time
sys.path.insert(0, os.environ["PYTHONPATH"])
from v2client import pack, frame, unpack, MSG, CONTROL, PANE
rt = sys.argv[1]
open(os.path.join(rt, "fake.pid"), "w").write(str(os.getpid()))
os.makedirs(os.environ["MACTERM_RUNTIME_DIR"], mode=0o700, exist_ok=True)
def listen(name):
    l = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    l.bind(os.path.join(os.environ["MACTERM_RUNTIME_DIR"], name))
    l.listen(4)
    return l
slow, ended = listen("slow"), listen("ended")
open(os.path.join(rt, "fake.ready"), "w").close()
def serve(conn):
    try:
        conn.sendall(frame(CONTROL, MSG, pack({"level": 1, "min_level": 1, "build": "slow", "role": "session",
                                                "epoch": 9, "caps": []})))
        conn.sendall(frame(PANE, MSG, pack({"t": "state", "a": {"pid": os.getpid(), "shell_pid": os.getpid(),
                                             "pty": b"/dev/ttys999", "cols": 80, "rows": 24}})))
        time.sleep(0.7)
        conn.sendall(frame(PANE, MSG, pack({"t": "attention", "a": {"unseen": True, "failed": False, "bell": True, "output": False}})))
        conn.sendall(frame(PANE, MSG, pack({"t": "exit", "a": {"code": 7}})))
        data = b""
        while chunk := conn.recv(4096):
            data += chunk
            while len(data) >= 9 and len(data) >= 9 + int.from_bytes(data[:4], "little"):
                msg, end = unpack(data, 9)
                data = data[end:]
                if "m" in msg:
                    conn.sendall(frame(CONTROL, MSG, pack({"re": msg["id"], "err": {"code": "unknown_method", "message": "no"}})))
    except OSError:
        pass  # The server's check connects and closes at once.
    conn.close()
def accept(l):
    while True:
        threading.Thread(target=serve, args=(l.accept()[0],), daemon=True).start()
threading.Thread(target=accept, args=(ended,), daemon=True).start()
accept(slow)
PY
  for _ in $(seq 50); do [[ -f "$RT/fake.ready" ]] && break; sleep 0.1; done
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import CONTROL, ServerClient
c = ServerClient()
c.send_msg(CONTROL, {"id": 900, "m": "session.info", "a": {"id": "slow"}})
c.send_msg(CONTROL, {"id": 901, "m": "session.create", "a": {"id": "slow"}})
c.send_msg(CONTROL, {"id": 902, "m": "session.create", "a": {"id": "ended"}})
c.send_msg(CONTROL, {"id": 903, "m": "session.kill", "a": {"id": "ended"}})
listed = c.sessions()["slow"]
answer = lambda re: [v for v in c.control() if isinstance(v, dict) and v.get("re") == re]
c.wait(lambda: answer(900) and answer(901), what="the info and the create")
info = answer(900)[0]["ok"]["session"]
# No create gives out a session whose shell exited.
assert answer(901)[0]["err"]["code"] == "exited", answer(901)
# A kill also ends a create that came before it.
assert answer(902)[0]["err"]["code"] == "start_failed", answer(902)
for s in (listed, info):
    assert s["unseen"] is True and s["bell"] is True, s
    assert s["state"] == "exited" and s["code"] == 7, s
PY
}

@test "server: link.open opens a UDP port for the link, link.close frees it" {
  MACTERM_LINK_PORTS=62501-62599 "$ZMX" _internal server
  python3 - <<'PY'
import socket, time
from v2client import ServerClient

def bound(port):
    # Dual stack or IPv4 only: a bind on either address fails while it is up.
    for family, addr in ((socket.AF_INET, "127.0.0.1"), (socket.AF_INET6, "::")):
        try:
            s = socket.socket(family, socket.SOCK_DGRAM)
        except OSError:
            continue
        try:
            s.bind((addr, port))
        except OSError:
            return True
        finally:
            s.close()
    return False

def free(port):
    for _ in range(50):
        if not bound(port):
            return True
        time.sleep(0.1)
    return False

c = ServerClient(level=3)
key = bytes(range(32))
r = c.call("link.open", secret=key, key_id=11)
port = r["port"]
assert 62501 <= port <= 62599, r
assert bound(port)

# The same key id is refused, and a key of the wrong length too.
assert c.request("link.open", secret=key, key_id=11)["err"]["code"] == "invalid_args"
assert c.request("link.open", secret=b"short", key_id=12)["err"]["code"] == "invalid_args"

c.call("link.close", key_id=11)
assert free(port)
assert c.request("link.close", key_id=11)["err"]["code"] == "not_found"

PY
}

@test "server: link.open fails when the host turns the link off" {
  MACTERM_LINK=off "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
res = c.request("link.open", secret=bytes(32), key_id=1)
assert res["err"]["code"] == "unavailable", res
PY
}
