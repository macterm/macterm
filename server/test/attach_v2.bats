#!/usr/bin/env bats
# `zmx _internal connect` (src/attach.zig): the pane's client of a v2 session. It runs
# on a pty here (test/ptyrun.py); test/v2client.py is a second client.

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

@test "connect: attach and type, the size reaches the pty, and Ctrl-\\ detaches" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from ptyrun import connect
from v2client import Client
p = connect("s1", cols=100, rows=30)
p.type("stty size; printf 'mark-%s\\n' 42\r")
p.wait_output("mark-42")
assert b"30 100" in p.output, p.output
p.type(b"\x1c")
assert p.wait_exit() == 0
# The session lives on.
c = Client("s1")
c.wait_msg("state")
PY
}

@test "connect: a new size of the terminal reaches the pty" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from ptyrun import connect
p = connect("s1", cols=80, rows=24)
p.type("stty size; printf 'ok-%s\\n' 1\r")
p.wait_output("ok-1")
assert b"24 80" in p.output, p.output
# The pty sends SIGWINCH to the client, which is in its foreground.
p.resize(120, 40)
for i in range(2, 50):
    p.type("stty size; printf 'ok-%%s\\n' %d\r" % i)
    p.wait_output("ok-%d" % i)
    if b"40 120" in p.output:
        break
assert b"40 120" in p.output, p.output[-300:]
p.type(b"\x1c")
assert p.wait_exit() == 0
PY
}

@test "connect: Ctrl-\\ detaches while the session floods output" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from ptyrun import connect
p = connect("s1")
p.type("yes flood\r")
p.wait_output("flood\r\nflood")
p.type(b"\x1c")
assert p.wait_exit(timeout=5) == 0
PY
}

@test "connect: a session that ends with no exit status is an error" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  pid=$(python3 "$BATS_TEST_DIRNAME/v2client.py" pid s1)
  python3 - "$pid" <<'PY'
import os, signal, sys
from ptyrun import connect
p = connect("s1")
p.wait_output("\x1b[2J")
os.kill(int(sys.argv[1]), signal.SIGKILL)
st = p.wait_exit()
assert st == 1, (st, p.output[-300:])
assert b'session "s1" closed' in p.output, p.output[-300:]
PY
}

@test "connect: a reattach shows the snapshot" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from ptyrun import connect
p = connect("s1")
p.type("printf 'snap-%s\\n' 7\r")
p.wait_output("snap-7")
p.type(b"\x1c")
assert p.wait_exit() == 0

q = connect("s1")
q.wait_output("snap-7")
q.type(b"\x1c")
assert q.wait_exit() == 0
PY
}

# A palette color that a program set (OSC 4) reaches a client at a
# reattach. An entry that the program reset (OSC 104) does not come back.
@test "connect: a reattach gives the program's palette colors and no reset one" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from ptyrun import connect
p = connect("s1")
p.type("printf '\\033]4;3;rgb:12/34/56\\033\\\\\\033]4;9;rgb:ab/cd/ef\\033\\\\\\033]104;9\\033\\\\pal-%s\\n' 1\r")
p.wait_output("pal-1")
p.type(b"\x1c")
assert p.wait_exit() == 0

q = connect("s1")
q.wait_output("pal-1")
q.type(b"\x1c")
assert q.wait_exit() == 0
assert b"\x1b]104\x1b\\" in q.output, q.output[:300]
assert b"\x1b]4;3;rgb:12/34/56\x1b\\" in q.output, q.output[:300]
assert b"\x1b]4;9;" not in q.output, q.output[:300]
PY
}

# A dynamic color that the program reset while no client was there
# (OSC 111) comes as its reset at a reattach, not as the old color.
@test "connect: a reattach gives the reset of a dynamic color that the program reset" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from ptyrun import connect
p = connect("s1")
p.type("printf '\\033]11;rgb:20/a0/40\\033\\\\\\033]12;rgb:04/05/06\\033\\\\dyn-%s\\n' 1\r")
p.wait_output("dyn-1")
p.type(b"\x1c")
assert p.wait_exit() == 0

q = connect("s1")
q.wait_output("dyn-1")
q.type("printf '\\033]111\\033\\\\dyn-%s\\n' 2\r")
q.wait_output("dyn-2")
q.type(b"\x1c")
assert q.wait_exit() == 0
assert b"\x1b]11;rgb:20/a0/40\x1b\\" in q.output, q.output[:300]

r = connect("s1")
r.wait_output("dyn-2")
r.type(b"\x1c")
assert r.wait_exit() == 0
snapshot = r.output[:r.output.index(b"dyn-2")]
assert b"\x1b]111\x1b\\" in snapshot, snapshot[:300]
assert b"\x1b]11;" not in snapshot, snapshot[:300]
assert b"\x1b]12;rgb:04/05/06\x1b\\" in snapshot, snapshot[:300]
assert b"\x1b]110\x1b\\" in snapshot, snapshot[:300]
PY
}

@test "connect: the shell's exit status is the exit code" {
  "$ZMX" _internal create-session s1 -- /bin/sh -c 'exit 7'
  python3 - <<'PY'
from ptyrun import connect
assert connect("s1").wait_exit() == 7
PY
}

# fake_session <name> <level> <min_level> [refuse_needs]: a socket in the
# runtime directory that sends a session's hello, and a refusal when
# refuse_needs is set. It answers one connection and exits when the client
# closes it. It must not close first: the client writes its hello as a header
# and a body, and a close between the two fails the client's write (EPIPE).
fake_session() {
  mkdir -p -m 700 "$MACTERM_RUNTIME_DIR"
  python3 - "$@" 3>&- <<'PY' &
import os, socket, sys
from v2client import pack, frame, MSG, runtime_dir
name, level, min_level = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
needs = int(sys.argv[4]) if len(sys.argv) > 4 else None
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.bind(os.path.join(runtime_dir(), name))
s.listen(1)
open(os.path.join(runtime_dir(), name + ".ready"), "w").close()
c, _ = s.accept()
c.sendall(frame(0, MSG, pack({"level": level, "min_level": min_level, "build": "old",
                              "role": "session", "epoch": 1, "caps": []})))
if needs is not None:
    c.sendall(frame(0, MSG, pack({"reason": "level_too_low", "needs_level": needs})))
while c.recv(4096):
    pass
PY
  until [[ -e "$MACTERM_RUNTIME_DIR/$1.ready" ]]; do sleep 0.05; done
}

@test "connect: a session that needs a newer level refuses with a message" {
  fake_session s1 9 9 9
  run "$ZMX" _internal connect s1 </dev/null
  [ "$status" -eq 1 ]
  local level
  level=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["level"])' "$BATS_TEST_DIRNAME/../schema/protocol.json")
  [[ "$output" == *"session \"s1\" needs protocol level 9 or later, and this build speaks level $level"* ]]
}

@test "connect: a session of a level under ours is refused with a message" {
  fake_session s1 0 0
  run "$ZMX" _internal connect s1 </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *'session "s1" speaks protocol level 0, and this build needs level 1 or later'* ]]
}

@test "connect: no session, and a bad name, are errors" {
  mkdir -p -m 700 "$MACTERM_RUNTIME_DIR"
  run "$ZMX" _internal connect nothing </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *'no session "nothing"'* ]]
  run "$ZMX" _internal connect ../x </dev/null
  [ "$status" -eq 1 ]
  [[ "$output" == *'invalid session name'* ]]
}

# The client restores the terminal and resets it on each way out. A signal
# that ends it ends it with that signal, so a shell sees why. The session
# lives on.
@test "connect: restores the terminal, and keeps a signal as the way it ends" {
  python3 - "$ZMX" <<'PY'
import fcntl, os, pty, select, signal, struct, subprocess, sys, termios, time
from v2client import Client

zmx = sys.argv[1]
restore = b"\x1bc\x1b]104\x1b\\\x1b]110\x1b\\\x1b]111\x1b\\\x1b]112\x1b\\"
for i, sig in enumerate((signal.SIGTERM, signal.SIGHUP, signal.SIGINT, signal.SIGWINCH, None)):
    name = "sig%d" % i
    subprocess.run([zmx, "_internal", "create-session", name, "--", "/bin/sh", "-c", "printf '%s\\n' READY; exec cat"],
                   check=True, timeout=10)
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
    original = termios.tcgetattr(slave)
    # The slave stays open here, to read its settings after the client exits.
    proc = subprocess.Popen([zmx, "_internal", "connect", name], stdin=slave, stdout=slave, stderr=slave)
    output = bytearray()
    try:
        deadline = time.monotonic() + 10
        while b"READY" not in output:
            assert time.monotonic() < deadline, (sig, "no READY", bytes(output))
            if select.select([master], [], [], 0.05)[0]:
                output.extend(os.read(master, 65536))
        raw = termios.tcgetattr(slave)
        assert not raw[3] & (termios.ECHO | termios.ICANON | termios.ISIG), sig
        assert not raw[1] & termios.OPOST, sig
        if sig is not None:
            os.kill(proc.pid, sig)
        if sig in (None, signal.SIGWINCH):
            os.write(master, b"\x1c")
            expected = 0
        else:
            # Python gives a signal's end as the negative signal number.
            expected = -sig
        assert proc.wait(timeout=5) == expected, (sig, proc.returncode)
        assert termios.tcgetattr(slave) == original, sig
        while select.select([master], [], [], 0)[0]:
            output.extend(os.read(master, 65536))
        assert restore in output, (sig, bytes(output[-200:]))
        c = Client(name)
        c.wait_msg("state")
        c.close()
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)
        os.close(master)
        os.close(slave)
PY
}
