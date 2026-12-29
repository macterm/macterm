#!/usr/bin/env bats
# The session's foreground under login(1) (`Session.isShellGroup`). Only
# macOS starts a shell under login(1), so CI runs this file on macOS only.

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

# The shell under login(1) is idle at its prompt, and a program in front is
# not.
check_idle() {
  python3 - <<'PY'
from v2client import Client
c = Client("s1")
c.attach(foreground=True)
def last():
    return c.messages("foreground")[-1]["a"]
c.wait(lambda: c.messages("foreground") and b"sh" in last()["comm"], what="the shell in front")
assert last()["idle"] is True, last()
def busy():
    n = len(c.messages("inspect"))
    c.pane("inspect_read")
    c.wait_msg("inspect", count=n + 1)
    return c.messages("inspect")[-1]["a"]["terminal"]["busy"]
assert busy() is False
c.type("sleep 30\r")
c.wait(lambda: b"sleep" in last()["comm"], what="the sleep foreground")
assert last()["idle"] is False, last()
assert busy() is True
c.type(b"\x03")
c.wait(lambda: last()["idle"] is True, what="the idle foreground")
assert busy() is False
PY
}

# macOS starts a local shell under login(1) (ghostty's launch), which puts
# the shell in a process group of its own: that group is the shell's.
@test "events: a shell under login(1) is idle at its prompt" {
  "$ZMX" _internal create-session s1 -- /usr/bin/login -flpq "$(id -un)" /bin/sh
  check_idle
}

# A palette command with a wrapper starts `macterm _internal palette-exec … -- login …`.
# The wrapper first runs a command in a process group of its own, then runs
# login(1) with exec. The session reads the program that runs, not the
# command that it started.
@test "events: a wrapper that runs login(1) with exec gives a shell that is idle at its prompt" {
  "$ZMX" _internal create-session s1 -- /bin/sh -c 'set -m; sleep 0.3; set +m; exec /usr/bin/login -flpq "$(id -un)" /bin/sh'
  check_idle
}

# The program that a shell under login(1) starts with `exec` names the
# foreground, not login (`Session.programOf`). zsh and bash move back into
# login's group before an `exec`, so the program runs there as login's only
# child. fish and nushell keep a group of their own. This is the line that
# Macterm types to open an editor (`TextFileEditor.typedCommand`).
check_exec() {
  local shell=$1 name="s-${1##*/}"
  "$ZMX" _internal create-session "$name" -- /usr/bin/login -flpq "$(id -un)" "$shell"
  python3 - "$shell" "$name" <<'PY'
import os, sys, time
from v2client import Client
shell = os.path.basename(sys.argv[1]).encode()
c = Client(sys.argv[2])
c.attach(foreground=True)
def last():
    return c.messages("foreground")[-1]["a"]
# The client leads, so the session's terminal answers no query. fish waits
# for the answers to its device attributes and cursor position queries:
# answer each one as a terminal does.
replies = {b"\x1b[c": b"\x1b[?62;22c", b"\x1b[0c": b"\x1b[?62;22c", b"\x1b[6n": b"\x1b[1;1R"}
answered = dict.fromkeys(replies, 0)
def wait(pred, timeout, what):
    end = time.time() + timeout
    while not pred():
        if time.time() > end:
            raise AssertionError("timed out waiting for %s; output tail=%r" % (what, c.output[-300:]))
        c._read(0.1)
        for q, r in replies.items():
            while answered[q] < c.output.count(q):
                c.type(r)
                answered[q] += 1
wait(lambda: c.messages("foreground") and last()["comm"].endswith(b"/" + shell), 20, "the shell in front")
start = time.time()
wait(lambda: time.time() > start + 1, 2, "one second of the shell's queries")
c.type(" exec sh -c 'exec sleep 30'\r")
wait(lambda: last()["comm"].endswith(b"/sleep"), 10, "sleep in front, not login")
assert last()["shell"] is False, last()
PY
}

@test "events: zsh under login(1) gives the foreground to the program that it starts with exec" {
  check_exec /bin/zsh
}

@test "events: bash under login(1) gives the foreground to the program that it starts with exec" {
  check_exec /bin/bash
}

# CI installs fish and nushell on macOS (`server.yml`). Elsewhere this test
# runs the ones that are installed, and skips none.
@test "events: fish and nushell under login(1) give the foreground to the program that they start with exec" {
  local shell
  for shell in fish nu; do
    command -v "$shell" >/dev/null || continue
    check_exec "$(command -v "$shell")"
  done
}
