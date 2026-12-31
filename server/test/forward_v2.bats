#!/usr/bin/env bats
# Requests to a remote pane (src/forward.zig, design/011 §8): the session
# methods (`pane run`, `pane key`, `pane dump`, `pane inspect`,
# `session kill`, `session.wait`, `session.info` and `pane.seen`) go to the
# local server, which sends them to the host's server over one channel on
# the host's ssh master.
#
# The first tests put a stub `ssh` first on the local server's PATH
# (test/ssh_stub.sh): it answers `-G` and `-O check`, logs each call, and
# runs the channel's command with the host's home folder and runtime
# folder, on this machine. The last test runs over a real sshd, as
# host_install.bats does. The local server and the host's server are one
# build, with the build key $KEY.

load test_helper

KEY=aaaa1111

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
  (cd "$REPO_DIR" && zig build -Dversion="1.0.1+thdxg.$KEY" -Dkey="$KEY" -p "$BATS_FILE_TMPDIR/$KEY")
}

setup() {
  ZMX="$BATS_FILE_TMPDIR/$KEY/bin/zmx"
  # Short: a socket path has at most 103 bytes on macOS.
  T="$(mktemp -d "${TMPDIR:-/tmp}/fw.XXXXXX")"
  export MACTERM_RUNTIME_DIR="$T/run"
  export MACTERM_STATE_DIR="$T/state"
  export HOST_HOME="$T/home" HOST_RT="$T/hrun"
  mkdir -p "$T/bin" "$MACTERM_STATE_DIR" "$HOST_HOME/.local/share/macterm/bin"
  cp "$BATS_TEST_DIRNAME/ssh_stub.sh" "$T/bin/ssh"
  chmod +x "$T/bin/ssh"
  HOST_BIN="$HOST_HOME/.local/share/macterm/bin/macterm-$KEY"
  export ZMX T HOST_BIN
}

teardown() {
  local dir sock pid
  for dir in "$MACTERM_RUNTIME_DIR" "$HOST_RT"; do
    if [[ -S "$dir/.server" ]]; then
      pid=$(MACTERM_RUNTIME_DIR="$dir" python3 "$BATS_TEST_DIRNAME/v2client.py" server-pid 2>/dev/null) && kill -KILL "$pid" 2>/dev/null || true
    fi
    for sock in "$dir"/*; do
      [[ -S "$sock" ]] || continue
      pid=$(MACTERM_RUNTIME_DIR="$dir" python3 "$BATS_TEST_DIRNAME/v2client.py" pid "$(basename "$sock")" 2>/dev/null) || continue
      kill -TERM "$pid" 2>/dev/null || true
    done
  done
  [[ -S "$T/cm" ]] && ssh -F "$T/ssh_config" -S "$T/cm" -O exit box 2>/dev/null || true
  [[ -f "$T/sshd.pid" ]] && kill "$(cat "$T/sshd.pid")" 2>/dev/null || true
  rm -rf "$T"
}

# The local server, with the stub first on PATH, and a model with a remote
# pane of the session s1 on the host `$1` (default `box`).
start_local() {
  PATH="$T/bin:$PATH" "$ZMX" _internal server
  REMOTE_HOST="${1:-box}" python3 - <<'PY'
import os
from v2client import ServerClient
c = ServerClient(level=3)
host = os.environ["REMOTE_HOST"]
c.call("project.create", id="p1", name="Remote", path=host + ":/tmp")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "s1", "host": host}})
PY
}

# The host's server of this build, and its session s1, which shows its
# input (`cat -v`).
start_host() {
  cp "$ZMX" "$HOST_BIN"
  env -u MACTERM_STATE_DIR HOME="$HOST_HOME" MACTERM_RUNTIME_DIR="$HOST_RT" "$HOST_BIN" _internal create-session s1 -- /bin/sh -c 'exec cat -v'
}

# Waits until the host's session s1 shows `$1`.
host_shows() {
  WANT="$1" python3 - <<'PY'
import os
os.environ["MACTERM_RUNTIME_DIR"] = os.environ["HOST_RT"]
from v2client import ServerClient
h = ServerClient(level=3)
want = os.environ["WANT"].encode()
h.wait(lambda: want in h.call("session.history", id="s1")["text"], what=repr(want))
PY
}

# Waits up to 10 s until `pane inspect` of s1 prints `needsConfirmQuit` as
# `$1` (True or False).
busy_is() {
  local deadline=$((SECONDS + 10)) busy=
  until [ "$busy" = "$1" ] || ((SECONDS > deadline)); do
    sleep 0.2
    busy=$("$ZMX" pane inspect --json --session s1 2>/dev/null | json_py 'r["inspect"]["needsConfirmQuit"]' 2>/dev/null) || true
  done
  [ "$busy" = "$1" ]
}

# Macterm's own master for the stub's config (`ssh_master.ownName`).
own_master() {
  python3 -c '
import hashlib, sys
e = "user=me\nhostname=box\nport=22\nproxyjump=\nproxycommand="
print(sys.argv[1] + "/cm/" + hashlib.sha256(e.encode()).digest()[:8].hex())' "$MACTERM_STATE_DIR"
}

@test "forward: with no master, pane run fails at once with the host error, and no channel opens" {
  start_local
  local started=$SECONDS
  run "$ZMX" pane run --session s1 -- echo hi
  [ "$status" -eq 1 ]
  [[ "$output" == *"The host box is not connected. Open Macterm to connect it."* ]]
  ((SECONDS - started < 4))
  # ssh -G, then a check of Macterm's own master. No channel.
  [ "$(grep -c -- ' -O check ' "$T/ssh.log")" -eq 1 ]
  ! grep -q -- 'ProxyCommand' "$T/ssh.log"
  run "$ZMX" pane key --session s1 ctrl+c
  [ "$status" -eq 1 ]
  [[ "$output" == *"is not connected"* ]]
  run "$ZMX" pane dump --session s1
  [ "$status" -eq 1 ]
  [[ "$output" == *"The host box is not connected."* ]]
  local verb
  for verb in "pane inspect --session s1" "session kill s1" \
    "api call session.wait --args {\"id\":\"s1\",\"timeout_ms\":100}" \
    "api call session.info --args {\"id\":\"s1\"}" \
    "api call pane.seen --args {\"id\":\"s1\"}"; do
    # shellcheck disable=SC2086
    run "$ZMX" $verb
    [ "$status" -eq 1 ]
    [[ "$output" == *"The host box is not connected."* ]]
  done
  # The close check cannot read the pane, so it is busy (fail closed).
  run "$ZMX" pane close --session s1
  [ "$status" -eq 1 ]
  [[ "$output" == *"has a running program"* ]]
}

@test "forward: with HOME at the account's home, ssh -G gets no -F" {
  # ssh reads its own config, and the argv does not change. The runners of
  # server.yml run bats with HOME at the account's home.
  start_local
  run "$ZMX" pane run --session s1 -- echo hi
  [ "$(head -n 1 "$T/ssh.log")" = "-G -- box" ]
}

@test "forward: a server with a HOME of its own gives ssh -G that HOME's config" {
  mkdir -p "$T/lhome/.ssh"
  touch "$T/lhome/.ssh/config"
  HOME="$T/lhome" start_local
  run "$ZMX" pane run --session s1 -- echo hi
  [ "$(head -n 1 "$T/ssh.log")" = "-F $T/lhome/.ssh/config -G -- box" ]
}

@test "forward: pane run and pane key reach the host's session over the user's own master" {
  export STUB_CONTROLPATH="$T/user-cm"
  touch "$STUB_CONTROLPATH"
  start_host
  start_local
  run "$ZMX" pane run --session s1 -- echo FORWARDED
  [ "$status" -eq 0 ]
  host_shows "echo FORWARDED"
  run "$ZMX" pane run --no-submit --session s1 -- x
  [ "$status" -eq 0 ]
  run "$ZMX" pane key --session s1 escape
  [ "$status" -eq 0 ]
  run "$ZMX" pane key --session s1 enter
  [ "$status" -eq 0 ]
  host_shows 'x^['
  # The check reads no config. The channel is a channel on the master that
  # never logs in, and runs the proxy of this build.
  grep -qF -- "-F /dev/null -O check -S $STUB_CONTROLPATH -- box" "$T/ssh.log"
  grep -qF -- "-F /dev/null -S $STUB_CONTROLPATH -o ControlMaster=no -o BatchMode=yes -o ProxyCommand=/usr/bin/false -o RemoteCommand=none -T -- box sh -c 'echo macterm-host proxy; exec \"\$HOME/.local/share/macterm/bin/macterm-$KEY\" _internal proxy'" "$T/ssh.log"
  ! grep -q -- 'attach.sh\|install' "$T/ssh.log"
}

# Prints the value at the Python expression $1 of the JSON on stdin (`r`).
json_py() {
  python3 -c "import json, sys; r = json.load(sys.stdin); print($1)"
}

@test "forward: input for a remote pane whose session is not on the host yet says so, with no zmx in the text" {
  export STUB_CONTROLPATH="$T/user-cm"
  touch "$STUB_CONTROLPATH"
  cp "$ZMX" "$HOST_BIN"
  env -u MACTERM_STATE_DIR HOME="$HOST_HOME" MACTERM_RUNTIME_DIR="$HOST_RT" "$HOST_BIN" _internal server
  start_local
  run "$ZMX" pane run --session s1 -- "echo hi"
  [ "$status" -eq 1 ]
  [[ "$output" == *"The host has no session for the pane. If the pane did not connect yet, try again when it shows its shell."* ]]
  [[ "$output" != *zmx* ]]
  run "$ZMX" pane key --session s1 ctrl+c
  [ "$status" -eq 1 ]
  [[ "$output" == *"The host has no session for the pane."* ]]
}

@test "forward: pane dump reads the host's session, and tail_lines gives its last lines" {
  export STUB_CONTROLPATH="$T/user-cm"
  touch "$STUB_CONTROLPATH"
  start_host
  start_local
  local line
  for line in DUMP-1 DUMP-2 DUMP-3 DUMP-4; do
    run "$ZMX" pane run --session s1 -- "$line"
    [ "$status" -eq 0 ]
  done
  host_shows "DUMP-4"
  local before
  before=$(grep -c -- 'ProxyCommand=/usr/bin/false' "$T/ssh.log")
  run "$ZMX" pane dump --session s1
  [ "$status" -eq 0 ]
  [[ "$output" == *"DUMP-1"* && "$output" == *"DUMP-4"* ]]
  [[ "$output" != *"no session named"* ]]
  run "$ZMX" pane dump --scrollback --json --session s1
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'r["dump"]["session"] == "s1" and "DUMP-4" in r["dump"]["text"]')" = "True" ]
  run "$ZMX" api call session.history --args '{"id": "s1", "tail_lines": 2}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'len(r["text"].rstrip("\n").split("\n")) <= 2 and r["truncated"] and r["lines_cut"] > 0')" = "True" ]
  # Each of the three reads went over a channel on the master, as the input does.
  [ "$(grep -c -- 'ProxyCommand=/usr/bin/false' "$T/ssh.log")" -eq $((before + 3)) ]
}

@test "forward: pane inspect and session.wait reach the host's session" {
  export STUB_CONTROLPATH="$T/user-cm"
  touch "$STUB_CONTROLPATH"
  start_host
  start_local
  run "$ZMX" pane inspect --json --session s1
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'r["inspect"]["session"], r["inspect"]["cols"] > 0, r["inspect"]["processExited"]')" = "s1 True False" ]
  # The wait runs on the host, and ends at the marker that comes after it.
  (sleep 1; "$ZMX" pane run --session s1 -- "WAIT-42-done") &
  run "$ZMX" api call session.wait --args '{"id": "s1", "text": "WAIT-42", "timeout_ms": 10000}'
  wait
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'r["end"], r["line"]')" = "matched WAIT-42-done" ]
  # A wait longer than the forward's own 7 s gets its time too.
  local started=$SECONDS
  run "$ZMX" api call session.wait --args '{"id": "s1", "text": "never-here", "timeout_ms": 8000}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'r["end"]')" = "timeout" ]
  ((SECONDS - started >= 8))
}

@test "forward: the inspect of a remote pane has the app's view of the pane" {
  export STUB_CONTROLPATH="$T/user-cm"
  touch "$STUB_CONTROLPATH"
  start_host
  start_local
  python3 - <<'PY'
from v2client import CONTROL
from pane_surface import Steps
t = Steps()
t.cli.send_msg(CONTROL, {"id": 60, "m": "session.inspect", "a": {"id": "s1"}})
t.answer(input=False, read_only=True, width_px=640)
r = t.reply(60)
assert r["ok"]["surface"]["read_only"] is True and r["ok"]["surface"]["width_px"] == 640, r
assert r["ok"]["terminal"]["cols"] > 0, r
PY
}

@test "forward: session.info, pane.seen and session kill reach the host's session" {
  export STUB_CONTROLPATH="$T/user-cm"
  touch "$STUB_CONTROLPATH"
  start_host
  start_local
  run "$ZMX" api call session.info --args '{"id": "s1"}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'r["session"]["id"], r["session"]["state"]')" = "s1 running" ]
  run "$ZMX" api call pane.seen --args '{"id": "s1"}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'r == {}')" = "True" ]
  run "$ZMX" session kill s1
  [ "$status" -eq 0 ]
  # The host's server has no session s1 now.
  run env MACTERM_RUNTIME_DIR="$HOST_RT" "$HOST_BIN" api call session.info --args '{"id": "s1"}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"No session has this id."* ]]
}

@test "forward: with no app, pane close reads the host's session and gives the verdict of pane inspect" {
  export STUB_CONTROLPATH="$T/user-cm"
  touch "$STUB_CONTROLPATH"
  cp "$ZMX" "$HOST_BIN"
  env -u MACTERM_STATE_DIR HOME="$HOST_HOME" MACTERM_RUNTIME_DIR="$HOST_RT" "$HOST_BIN" _internal create-session s1 -- /bin/sh -i
  start_local
  # A program holds the pty: the two verbs say busy, and nothing closes.
  "$ZMX" pane run --session s1 -- "sleep 60"
  busy_is True
  run "$ZMX" pane close --session s1
  [ "$status" -eq 1 ]
  [[ "$output" == *"has a running program"* ]]
  # The shell is in front again: the two verbs say idle, and the pane
  # closes.
  "$ZMX" pane key --session s1 ctrl+c
  busy_is False
  [[ "$("$ZMX" pane list --project Remote --json)" == *'"s1"'* ]]
  run "$ZMX" pane close --session s1
  [ "$status" -eq 0 ]
  run "$ZMX" pane list --project Remote --json
  [[ "$output" != *'"s1"'* ]]
}

@test "forward: Macterm's own master in the state folder carries the input when the config names none" {
  local own
  own=$(own_master)
  mkdir -p "$(dirname "$own")"
  touch "$own"
  start_host
  start_local
  run "$ZMX" pane run --session s1 -- echo OWN_MASTER
  [ "$status" -eq 0 ]
  host_shows "echo OWN_MASTER"
  grep -qF -- "-F /dev/null -S $own -o ControlMaster=no" "$T/ssh.log"
}

@test "forward: a host with no server of this build fails with the update error and installs nothing" {
  export STUB_CONTROLPATH="$T/user-cm"
  touch "$STUB_CONTROLPATH"
  start_local
  run "$ZMX" pane run --session s1 -- echo hi
  [ "$status" -eq 1 ]
  [[ "$output" == *"The host box has no server of this build. Open Macterm to update it."* ]]
  [ ! -e "$HOST_BIN" ]
}

@test "forward: a read-only pane refuses the input before any ssh runs" {
  export STUB_CONTROLPATH="$T/user-cm"
  touch "$STUB_CONTROLPATH"
  start_host
  start_local
  python3 - <<'PY'
from v2client import CONTROL
from pane_surface import Steps
t = Steps()
t.cli.send_msg(CONTROL, {"id": 50, "m": "session.send", "a": {"id": "s1", "text": b"echo REFUSED"}})
t.answer(read_only=True)
assert t.reply(50)["err"]["code"] == "read_only"
t.cli.send_msg(CONTROL, {"id": 51, "m": "session.key", "a": {"id": "s1", "chord": "opt+x"}})
t.answer(read_only=False, option_as_alt="true")
assert t.reply(51).get("ok") == {}, t.reply(51)
t.cli.send_msg(CONTROL, {"id": 52, "m": "session.key", "a": {"id": "s1", "chord": "enter"}})
t.answer()
assert t.reply(52).get("ok") == {}
PY
  # The refused text never left; the app's Option as Alt went with the key.
  host_shows '^[x'
  [ "$(grep -c -- '^-G ' "$T/ssh.log")" -eq 2 ]
}

@test "forward: a master that ends after the check gives the host error, and no login" {
  export STUB_CONTROLPATH="$T/user-cm" STUB_MODE=master-gone
  touch "$STUB_CONTROLPATH"
  start_local
  run "$ZMX" pane run --session s1 -- echo hi
  [ "$status" -eq 1 ]
  [[ "$output" == *"The host box is not connected."* ]]
  grep -q -- 'ProxyCommand=/usr/bin/false' "$T/ssh.log"
}

@test "forward: a host that does not answer fails after the time limit, and the channel's ssh ends" {
  export STUB_CONTROLPATH="$T/user-cm" STUB_MODE=hang
  touch "$STUB_CONTROLPATH"
  start_local
  local started=$SECONDS
  run "$ZMX" pane run --session s1 -- echo hi
  [ "$status" -eq 1 ]
  [[ "$output" == *"did not answer"* ]]
  ((SECONDS - started < 10))
  # The server killed the channel's ssh and reaped it.
  local pid i=0
  pid=$(cat "$T/hang.pid")
  while kill -0 "$pid" 2>/dev/null; do
    ((i++ < 20)) || return 1
    sleep 0.1
  done
}

@test "forward: a config that ssh cannot read gives ssh's own line" {
  export STUB_MODE=bad-config
  start_local
  run "$ZMX" pane run --session s1 -- echo hi
  [ "$status" -eq 1 ]
  [[ "$output" == *"Bad configuration option: hostnme"* ]]
}

@test "forward: a host that could be an ssh option is refused, and no ssh runs" {
  start_local "-oProxyCommand=sh"
  run "$ZMX" pane run --session s1 -- echo hi
  [ "$status" -eq 1 ]
  [[ "$output" == *"not a valid ssh destination"* ]]
  [ ! -e "$T/ssh.log" ]
}

@test "forward: over a real sshd, the input goes over the master with no new login, and with no master there is no login" {
  # No skip: a missing sshd fails the file (CI installs it on Linux).
  [[ -x /usr/sbin/sshd ]]
  ssh-keygen -q -t ed25519 -N "" -f "$T/host_key"
  ssh-keygen -q -t ed25519 -N "" -f "$T/user_key"
  cp "$T/user_key.pub" "$T/authorized_keys"
  local port
  port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
  cat >"$T/sshd_config" <<EOF
Port $port
ListenAddress 127.0.0.1
HostKey $T/host_key
AuthorizedKeysFile $T/authorized_keys
StrictModes no
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
PidFile $T/sshd.pid
SetEnv HOME=$HOST_HOME MACTERM_RUNTIME_DIR=$HOST_RT SHELL=/bin/sh
EOF
  cat >"$T/ssh_config" <<EOF
Host box
  HostName 127.0.0.1
  Port $port
  IdentityFile $T/user_key
  IdentitiesOnly yes
  StrictHostKeyChecking no
  UserKnownHostsFile /dev/null
  LogLevel ERROR
  ControlPath $T/cm
EOF
  /usr/sbin/sshd -f "$T/sshd_config" -E "$T/sshd.log"
  local i=0
  until grep -q "Server listening" "$T/sshd.log" 2>/dev/null; do
    ((i++ < 100)) || {
      cat "$T/sshd.log"
      return 1
    }
    sleep 0.05
  done
  # The server's ssh is the real one, with the test's config.
  printf '#!/bin/sh\nexec /usr/bin/ssh -F "%s" "$@"\n' "$T/ssh_config" >"$T/bin/ssh"
  start_host
  start_local

  # No master: the verb fails, and sshd sees no login.
  run "$ZMX" pane run --session s1 -- echo hi
  [ "$status" -eq 1 ]
  [[ "$output" == *"The host box is not connected."* ]]
  ! grep -q "Accepted publickey" "$T/sshd.log"

  ssh -F "$T/ssh_config" -M -N -f -o ControlPersist=yes box
  run "$ZMX" pane run --session s1 -- echo OVER_SSHD
  [ "$status" -eq 0 ]
  host_shows "echo OVER_SSHD"
  run "$ZMX" pane key --session s1 enter
  [ "$status" -eq 0 ]
  # One login: the master's.
  [ "$(grep -c "Accepted publickey" "$T/sshd.log")" -eq 1 ]
}
