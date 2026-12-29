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

# The editor pane takes the title that the editor sets, and never the
# shell's title of the line that Macterm typed (`Pane.ownScript`). The app
# tells them apart by the order: `TextFileEditor.startSignal` ends a progress
# report, and no title of the shell may come after it. The editor here sets
# its title at once, so the session holds it with the others.
check_editor_title() {
  local shell=$1 name="t-${1##*/}"
  printf '#!/bin/sh\nprintf "\\033]2;the editor\\007"\nexec sleep 30\n' >"$RT/editor"
  chmod +x "$RT/editor"
  export VISUAL="$RT/editor" MACTERM_EDITOR_FILE=/notes.md
  # A config of the user can set another editor.
  local no_config=()
  case "${shell##*/}" in
    zsh) no_config=(-f) ;;
    bash) no_config=(--norc --noprofile) ;;
    fish) no_config=(--no-config) ;;
    nu) no_config=(--no-config-file) ;;
  esac
  "$ZMX" _internal create-session "$name" -- /usr/bin/login -flpq "$(id -un)" "$shell" "${no_config[@]}"
  python3 - "$shell" "$name" "$REPO_DIR/../Macterm/Model/TextFileEditor.swift" <<'PY'
import os, re, sys, time
from v2client import Client
shell = os.path.basename(sys.argv[1])
# The line as the app types it.
source = open(sys.argv[3], encoding="utf-8").read()
raw = lambda text: re.findall(r'#"(.*?)"#', text)
signal = "".join(raw(re.search(r"static let startSignal = .*?\n\n", source, re.S)[0]))
parts = raw(re.search(r"static let typedCommand = .*?\n\n", source, re.S)[0].replace("startSignal", '#"%s"#' % signal))
line = "".join(parts)
assert line.startswith(" exec sh -c '") and line.endswith("'") and signal in line, line
c = Client(sys.argv[2])
c.attach(foreground=True)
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
def pause(seconds):
    end = time.time() + seconds
    wait(lambda: time.time() > end, seconds + 1, "a pause")
wait(lambda: c.messages("foreground") and c.messages("foreground")[-1]["a"]["comm"].endswith(b"/" + shell.encode()), 20, "the shell in front")
pause(1)
# fish and nushell title each line by themselves. zsh and bash do it with
# the shell integration of ghostty: these lines do the same.
hook = {
    "zsh": "preexec() { print -Pn '\\e]2;'\"$1\"'\\a' }",
    "bash": "trap 'printf \"\\033]2;%s\\007\" \"$BASH_COMMAND\"' DEBUG",
}.get(shell)
if hook:
    c.type(hook + "\r")
    pause(0.5)
typed = len(c.frames)
c.type(line + "\r")
now = lambda: [v for ch, kind, v in c.frames[typed:] if isinstance(v, dict) and v.get("t") in ("title", "progress")]
titles = lambda messages: [m["a"]["title"] for m in messages if m["t"] == "title"]
wait(lambda: b"the editor" in titles(now()), 10, "the title of the editor")
pause(0.3)
order = now()
end = next(i for i, m in enumerate(order) if m["t"] == "progress")
assert order[end]["a"]["state"] == "remove", order
assert any(b"exec" in t for t in titles(order[:end])), "%s set no title of its own: %r" % (shell, order)
# The signal ends with a title that has the name of the editor. The session can
# drop it for the newer one.
assert [t for t in titles(order[end:]) if t != b"macterm-editor:editor"] == [b"the editor"], order
PY
}

@test "events: the title of the editor comes after the start signal, and the title of zsh or bash before it" {
  check_editor_title /bin/zsh
  check_editor_title /bin/bash
}

@test "events: the title of the editor comes after the start signal, and the title of fish or nushell before it" {
  local shell
  for shell in fish nu; do
    command -v "$shell" >/dev/null || continue
    check_editor_title "$(command -v "$shell")"
  done
}
