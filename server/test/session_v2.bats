#!/usr/bin/env bats
# The v2 session process (src/session.zig): `zmx _internal create-session` (through the
# server), its socket in the runtime directory, and the frames on it.
# test/v2client.py is the client.

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

mode_of() {
  if stat -c %a "$1" >/dev/null 2>&1; then stat -c %a "$1"; else stat -f %Lp "$1"; fi
}

@test "session: starts, and its socket and directory belong to the user only" {
  run "$ZMX" _internal create-session s1 -- /bin/sh
  [ "$status" -eq 0 ]
  [ -z "$output" ]
  [ -S "$MACTERM_RUNTIME_DIR/s1" ]
  [ "$(mode_of "$MACTERM_RUNTIME_DIR")" = "700" ]
  [ "$(mode_of "$MACTERM_RUNTIME_DIR/s1")" = "600" ]

  run "$ZMX" _internal create-session s1 -- /bin/sh
  [ "$status" -eq 1 ]
  [[ "$output" == *'already exists'* ]]
}

@test "session: hello, then the state with the pids and the pty" {
  "$ZMX" _internal create-session --cols 90 --rows 30 s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
st = c.wait_msg("state")
h = c.control()[0]
assert h["role"] == "session" and h["level"] >= 1, h
assert st["pid"] > 0 and st["shell_pid"] > 0 and st["pid"] != st["shell_pid"], st
assert st["pty"].startswith(b"/dev/"), st
assert (st["cols"], st["rows"]) == (90, 30), st
PY
}

@test "session: a request right after the hello is answered after the state, the flags and the exit status" {
  # The server finds the end of a session's greeting with it.
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import CONTROL, Client
a = Client("s1")
a.attach()
a.type("printf '\\007'; exit 7\r")
a.wait_msg("exit")
c = Client("s1")
c.send_msg(CONTROL, {"id": 5, "m": "greeting.end"})
c.wait(lambda: len(c.control()) >= 2, what="the answer")
assert c.control()[1]["re"] == 5 and c.control()[1]["err"]["code"] == "unknown_method", c.control()
seen = [v["t"] if "t" in v else v.get("re") for _, _, v in c.frames if isinstance(v, dict)]
assert seen.index("state") < seen.index("attention") < seen.index("exit") < seen.index(5), seen
PY
}

@test "session: attach and type" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach(80, 24)
assert c.wait_msg("lead")["leader"] is True
c.type("printf 'mark-%s\\n' 42\r")
c.wait_output("mark-42")
PY
}

@test "session: no program in the session holds the listen socket" {
  # As in session.bats: lsof finds the socket in the session process and not
  # in the program.
  "$ZMX" _internal create-session s1 -- /bin/sh -c 'echo "pids-$$-$PPID-listed"; exec sleep 30'
  run python3 - <<'PY'
import re
from v2client import Client
c = Client("s1")
c.attach(80, 24)
pids = re.compile(rb"pids-(\d+)-(\d+)-listed")
c.wait(lambda: pids.search(c.output), 10, "the pids")
print(*(int(n) for n in pids.search(c.output).groups()))
PY
  [ "$status" -eq 0 ]
  local program="${output% *}" session="${output##* }"
  run lsof -p "$session"
  [[ "$output" == *"$MACTERM_RUNTIME_DIR/s1"* ]] || false
  run lsof -p "$program"
  [ -n "$output" ]
  [[ "$output" != *"$MACTERM_RUNTIME_DIR/s1"* ]]
}

@test "session: --cwd is the shell's folder, also a relative one, and a bad folder leaves no socket" {
  mkdir "$RT/work"
  (cd "$RT" && "$ZMX" _internal create-session --cwd work s1 -- /bin/sh -c "pwd -P > '$RT/pwd'; exec sleep 30")
  local i=0
  until [[ -s "$RT/pwd" ]]; do
    (( i++ < 50 )) || { echo "timed out waiting for the command"; return 1; }
    sleep 0.1
  done
  [ "$(< "$RT/pwd")" = "$(cd "$RT/work" && pwd -P)" ]

  run "$ZMX" _internal create-session --cwd "$RT/gone" s2 -- /bin/sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot open directory"* ]]
  # root enters any folder.
  [[ "$(id -u)" != 0 ]] || return 0
  rmdir "$RT/work"
  mkdir "$RT/work"
  chmod 000 "$RT/work"
  run "$ZMX" _internal create-session --cwd "$RT/work" s3 -- /bin/sh
  chmod 700 "$RT/work"
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot enter directory"* ]]
  [ ! -e "$MACTERM_RUNTIME_DIR/s3" ]
}

@test "session: no program in the session gets the fd of the spec" {
  # The server gives the spec on fd 3 (session.spec_fd). `true`, not `:`: a
  # redirect that fails on a special builtin ends a POSIX shell.
  "$ZMX" _internal create-session s1 -- /bin/sh -c "if { true >&3; } 2>/dev/null; then echo open; else echo closed; fi > '$RT/fd3'; exec sleep 30"
  local i=0
  until [[ -s "$RT/fd3" ]]; do
    (( i++ < 50 )) || { echo "timed out waiting for the command"; return 1; }
    sleep 0.1
  done
  [ "$(< "$RT/fd3")" = "closed" ]
}

@test "session: the leader's resize reaches the pty" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach(80, 24)
c.type("stty size; printf 'ok-%s\\n' 1\r")
c.wait_output("ok-1")
assert b"24 80" in c.output, c.output
c.pane("resize", cols=100, rows=30)
c.type("stty size; printf 'ok-%s\\n' 2\r")
c.wait_output("ok-2")
assert b"30 100" in c.output, c.output
PY
}

@test "session: two clients, one leader, and a claim moves the size" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
a = Client("s1")
a.attach(80, 24)
assert a.wait_msg("lead")["leader"] is True
b = Client("s1")
b.attach(50, 10)
# A client that does not lead hears it at its attach.
assert b.wait_msg("lead")["leader"] is False
# B does not lead, so its size does not reach the pty.
b.pane("resize", cols=50, rows=10)
a.type("stty size; printf 'ok-%s\\n' 1\r")
a.wait_output("ok-1")
b.wait_output("ok-1")
assert b"24 80" in a.output, a.output
assert len(b.messages("lead")) == 1, b.messages("lead")

b.pane("claim")
assert b.wait_msg("lead", count=2)["leader"] is True
assert a.wait_msg("lead", count=2)["leader"] is False
b.pane("resize", cols=60, rows=20)
b.type("stty size; printf 'ok-%s\\n' 2\r")
b.wait_output("ok-2")
assert b"20 60" in b.output, b.output

# A keystroke from A takes the lead back.
a.type("printf 'ok-%s\\n' 3\r")
assert a.wait_msg("lead", count=3)["leader"] is True
a.wait_output("ok-3")
PY
}

@test "session: a client that attaches later gets a snapshot" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
a = Client("s1")
a.attach(80, 24)
a.type("printf 'snap-%s\\n' 5\r")
a.wait_output("snap-5")
a.close()

b = Client("s1")
b.attach(80, 24)
assert b.wait_msg("snapshot.start")["scrollback"] is True
b.wait_msg("snapshot.end")
assert b"snap-5" in b.output, b.output
PY
}

@test "session: an attach snapshot over the cap arrives whole, after the state" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
a = Client("s1")
a.attach(160, 24)
# About 1.5 MB of scrollback: more than the 1 MiB cap.
a.type("head -c 1500000 /dev/zero | tr '\\0' x | fold -w 150; printf 'fill-%s\\n' 1\r")
a.wait_output("fill-1", timeout=120)
a.close()

b = Client("s1")
b.attach(160, 24)
b.wait_msg("snapshot.end", timeout=60)
kinds = [v["t"] for v in b.messages()]
assert kinds[0] == "state", kinds
start = b.messages("snapshot.start")
assert start[0]["a"]["scrollback"] is True, start
assert len(start) == 1, start
assert len(b.output) > 1000000, len(b.output)
PY
}

@test "session: when the leader leaves, the client that remains leads" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
a = Client("s1")
a.attach(80, 24)
assert a.wait_msg("lead")["leader"] is True
b = Client("s1")
b.attach(60, 20)
assert b.wait_msg("lead")["leader"] is False
# A client that does not show the pane cannot take the lead.
s = Client("s1")
s.wait_msg("state")
s.pane("claim")
s.pane("resize", cols=30, rows=5)
a.close()
assert b.wait_msg("lead", count=2)["leader"] is True
b.pane("resize", cols=60, rows=20)
b.type("stty size; printf 'ok-%s\\n' 1\r")
b.wait_output("ok-1")
assert b"20 60" in b.output, b.output
assert not s.messages("lead"), s.messages("lead")
PY
}

@test "session: the exit comes after the last output, and an early take is ignored" {
  "$ZMX" _internal create-session s1 -- /bin/sh -c 'sleep 1; printf last-%s 1; exit 3'
  python3 - <<'PY'
from v2client import Client, PANE, MSG
c = Client("s1")
c.attach(80, 24)
c.wait_msg("state")
c.pane("take")
assert c.wait_msg("exit", timeout=10) == {"code": 3}, c.messages()
assert not c.closed
seen = b""
for ch, kind, v in c.frames:
    if ch == PANE and kind == MSG and v.get("t") == "exit":
        break
    if kind != MSG:
        seen += v
assert b"last-1" in seen, seen
c.pane("take")
c.wait_closed()
PY
}

@test "session: a client that stops reading gets a snapshot, and the shell never blocks" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
stuck = Client("s1")
stuck.attach(80, 24)
stuck.wait_msg("lead")
# From here, `stuck` reads nothing.

live = Client("s1")
live.attach(80, 24)
live.wait_msg("state")
# 3 MB of output: more than the cap and the socket buffers together. In
# lines: one line of 3 MB is slow to parse in a debug build.
live.type("head -c 3000000 /dev/zero | tr '\\0' x | fold -w 100; printf 'done-%s\\n' 7\r")
live.wait_output("done-7", timeout=300)
live.type("printf 'alive-%s\\n' 9\r")
live.wait_output("alive-9", timeout=10)

# Now `stuck` reads again: what was queued for it, then a snapshot of the
# screen in place of the output it lost.
stuck.wait(lambda: any(m["a"]["scrollback"] is False for m in stuck.messages("snapshot.start")),
           timeout=120, what="the snapshot after the drop")
stuck.wait(lambda: b"alive-9" in stuck.output, timeout=10, what="the screen")
assert len(stuck.output) < 3000000, len(stuck.output)
PY
}

@test "session: the exit status stays across reconnects until a client takes it" {
  "$ZMX" _internal create-session s1 -- /bin/sh -c 'sleep 1; exit 7'
  sleep 2
  python3 - <<'PY'
import os
from v2client import Client, runtime_dir
for _ in range(2):
    c = Client("s1")
    c.wait_msg("state")
    assert c.wait_msg("exit") == {"code": 7}, c.messages()
    c.close()
c = Client("s1")
c.wait_msg("exit")
c.pane("take")
c.wait_closed()
assert not os.path.exists(os.path.join(runtime_dir(), "s1"))
PY
}

@test "session: a shell that a signal ends reports the signal" {
  "$ZMX" _internal create-session s1 -- /bin/sh -c 'kill -9 $$'
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
assert c.wait_msg("exit") == {"signal": 9}, c.messages()
c.pane("take")
c.wait_closed()
PY
}

@test "session: a hello under the session's level is refused" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1", level=0, min_level=0)
c.wait_closed()
refuse = c.control()[1]
assert refuse == {"reason": "level_too_low", "needs_level": 1}, c.control()
assert not c.messages(), c.messages()
PY
}

@test "session: a first frame that is not a hello closes the connection" {
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import Client
c = Client("s1", greet=False)
c.type("echo no\r")
c.wait_closed()
assert not c.messages(), c.messages()
PY
}

@test "session: a runtime directory that is not 0700, or is a link, is refused" {
  mkdir -p "$MACTERM_RUNTIME_DIR"
  chmod 755 "$MACTERM_RUNTIME_DIR"
  run "$ZMX" _internal create-session s1 -- /bin/sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"has a mode other than 0700"* ]]
  [ ! -e "$MACTERM_RUNTIME_DIR/s1" ]

  chmod 700 "$MACTERM_RUNTIME_DIR"
  ln -s "$MACTERM_RUNTIME_DIR" "$RT/link"
  MACTERM_RUNTIME_DIR="$RT/link" run "$ZMX" _internal create-session s1 -- /bin/sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"is a symbolic link"* ]]
}

@test "session: a runtime directory with the setgid bit works, and one open to the group is refused" {
  # Linux gives the bit of a parent to each new directory (a home folder of
  # Alpine has it). macOS does not, so the test also sets it on the directory.
  # A user can set the bit only for a group of their own.
  chgrp "$(id -g)" "$RT"
  chmod g+s "$RT"
  run "$ZMX" _internal create-session s1 -- /bin/sh
  echo "$output"
  [ "$status" -eq 0 ]
  chmod g+s "$MACTERM_RUNTIME_DIR"
  [ -g "$MACTERM_RUNTIME_DIR" ]
  run "$ZMX" _internal create-session s2 -- /bin/sh
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$(mode_of "$MACTERM_RUNTIME_DIR/s2")" = "600" ]

  chmod g+rx "$MACTERM_RUNTIME_DIR"
  run "$ZMX" _internal create-session s3 -- /bin/sh
  [ "$status" -eq 1 ]
  [[ "$output" == *"has a mode other than 0700"* ]]
  [ ! -e "$MACTERM_RUNTIME_DIR/s3" ]
  chmod g-rx "$MACTERM_RUNTIME_DIR"
}

@test "session: a peer of another user is refused" {
  # The test opens the directory and the socket to everyone, so that only
  # the session's own peer check stands between that user and the pane.
  if ! sudo -n true 2>/dev/null; then skip "needs sudo to run a client as another user"; fi
  # Under /tmp: the runner's own temp folder is in a home that `nobody`
  # cannot pass through.
  rm -rf "$RT"
  RT="$(mktemp -d /tmp/rt.XXXXXX)"
  export MACTERM_RUNTIME_DIR="$RT/run"
  "$ZMX" _internal create-session s1 -- /bin/sh
  chmod 711 "$RT" "$MACTERM_RUNTIME_DIR"
  chmod 666 "$MACTERM_RUNTIME_DIR/s1"
  # From /, so that no shell warns that it cannot read its directory.
  run sh -c 'cd / && exec sudo -n -u nobody python3 - "$1"' sh "$MACTERM_RUNTIME_DIR/s1" <<'PY'
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1])
s.settimeout(5)
print("got %d bytes" % len(s.recv(65536)))
PY
  chmod 700 "$MACTERM_RUNTIME_DIR"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "got 0 bytes" ]
  # The owner still gets in.
  python3 - <<'PY'
from v2client import Client
Client("s1").wait_msg("state")
PY
}

# Sends DA1 and appends to $2 if a reply came in $1 seconds.
# The probe needs bash: dash (Linux /bin/sh) has no `read -s -t -d`.
da1_probe() {
  echo "printf '\033[c'; if IFS= read -r -s -t $1 -d c r; then echo ANSWERED >> $2; else echo TIMEOUT >> $2; fi"
}

# Waits until the file $1 has $2 lines, and prints them.
wait_lines() {
  local i=0
  until [[ -f "$1" && $(wc -l < "$1") -ge $2 ]]; do
    (( i++ < 100 )) || { echo "timed out waiting for $2 lines in $1"; return 1; }
    sleep 0.1
  done
}

@test "session: answers DA1 while no client is attached, also after a client left" {
  "$ZMX" _internal create-session da -- bash --norc --noprofile -c "$(da1_probe 5 "$RT/da"); read -r _; $(da1_probe 5 "$RT/da"); exec sleep 30"
  wait_lines "$RT/da" 1
  python3 - <<'PY'
from v2client import Client
c = Client("da")
c.attach()
c.wait_msg("state")
c.close()
c = Client("da")
c.wait(lambda: c.control(), what="the hello")
c.type("go\n")
PY
  wait_lines "$RT/da" 2
  [ "$(tr '\n' ' ' < "$RT/da")" = "ANSWERED ANSWERED " ]
}

@test "session: leaves DA1 to the client while one is attached" {
  "$ZMX" _internal create-session da2 -- bash --norc --noprofile -c "read -r _; $(da1_probe 1 "$RT/da2"); exec sleep 30"
  python3 - <<'PY' &
from v2client import Client
import time
c = Client("da2")
c.attach()
c.wait_msg("state")
c.type("go\n")
time.sleep(5)
PY
  wait_lines "$RT/da2" 1
  [ "$(cat "$RT/da2")" = TIMEOUT ]
  kill %1 2>/dev/null || true
}

# The session sends the pty's bytes as they are: a prompt mark keeps the
# shell's parameters, with no `redraw=0` (issue 0826).
@test "session: a prompt mark goes to the client as the shell wrote it" {
  "$ZMX" _internal create-session pm -- /bin/sh -c 'read -r _; printf "\033]133;A"; sleep 0.5; printf ";aid=1\007MARK_DONE\n"; exec sleep 30'
  python3 - <<'PY2'
from v2client import Client
c = Client("pm")
c.attach()
c.wait_msg("state")
c.type("go\n")
c.wait_output("MARK_DONE")
assert b"\x1b]133;A;aid=1\x07MARK_DONE" in c.output, c.output[-200:]
assert b"redraw" not in c.output, c.output[-200:]
PY2
}

# A program that draws for itself (a full-screen app) waits for SIGWINCH to
# draw again after a reattach. TIOCSWINSZ with the same size sends none, so
# the session sends it.
@test "session: a reattach at the same size sends SIGWINCH to the foreground" {
  # Each SIGWINCH prints its number, so a snapshot of an earlier one does
  # not count.
  "$ZMX" _internal create-session s1 -- /bin/sh -c 'n=0; trap "n=\$((n+1)); printf \"GOT_%s_%s\n\" WINCH \$n" WINCH; printf "%s\n" READY; while :; do sleep 0.1; done'
  python3 - <<'PY'
from v2client import Client
first = Client("s1")
first.attach(80, 24)
first.wait_output("GOT_WINCH_1")
first.close()
second = Client("s1")
second.attach(80, 24)
second.wait_output("GOT_WINCH_2")
PY
}

# A process that exits drains its terminal first. The session must not wait
# for a shell whose output it no longer reads.
@test "session: SIGTERM ends a session whose shell floods output" {
  "$ZMX" _internal create-session s1 -- /bin/sh -c 'while :; do printf "%0200d\n" 0; done'
  pid=$(python3 "$BATS_TEST_DIRNAME/v2client.py" pid s1)
  sleep 0.5
  kill -TERM "$pid"
  for _ in $(seq 1 40); do
    kill -0 "$pid" 2>/dev/null || return 0
    sleep 0.1
  done
  kill -KILL "$pid" 2>/dev/null || true
  echo "the session still runs 4 s after SIGTERM"
  return 1
}
