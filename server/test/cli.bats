#!/usr/bin/env bats
# The command line of zmx (src/main.zig) and the macterm CLI in it
# (src/cli/). The Zig tests check the CLI's text against src/cli/golden/.

load test_helper

@test "unknown command is a usage error" {
  run "$ZMX" foo
  [ "$status" -eq 64 ]
  [[ "$output" == *"Unexpected argument 'foo'"* ]]
}

@test "zmx v1 commands are unknown" {
  for cmd in attach a list ls get set clear history send kill __daemon run wait tail print detach; do
    run "$ZMX" "$cmd" dummy_session
    [ "$status" -eq 64 ]
    [[ "$output" == *"Unexpected argument '$cmd'"* ]]
  done
}

@test "the internal commands are only under _internal, and no help names them" {
  for cmd in askpass server connect proxy __session __create-session; do
    run "$ZMX" "$cmd" x
    [ "$status" -eq 64 ]
    [[ "$output" == *"Unexpected argument '$cmd'"* ]]
  done
  run "$ZMX" palette exec /bin/sh -c -- /bin/echo x
  [ "$status" -eq 64 ]
  for args in --help "_internal --help"; do
    run "$ZMX" $args
    [ "$status" -eq 0 ]
    for cmd in askpass palette-exec create-session proxy; do
      [[ "$output" != *"$cmd"* ]]
    done
  done
  run "$ZMX" --help
  [[ "$output" != *"_internal"* ]]
}

@test "connect with no session name exits non-zero" {
  run "$ZMX" _internal connect
  [ "$status" -ne 0 ]
  [[ "$output" == *"session name required"* ]]
}

@test "help and no command exit zero with the usage" {
  for args in help -h --help ""; do
    run "$ZMX" $args
    [ "$status" -eq 0 ]
    [[ "$output" == *"USAGE: macterm <subcommand>"* ]]
  done
}

@test "help of a command" {
  for args in "help status" "status --help" "status -h"; do
    run "$ZMX" $args
    [ "$status" -eq 0 ]
    [[ "$output" == *"USAGE: macterm status [--socket <socket>] [--json]"* ]]
  done
}

@test "status with no server exits 2 and does not start one" {
  run "$ZMX" status
  [ "$status" -eq 2 ]
  [[ "$output" == *"could not reach the Macterm server"* ]]
  [[ "$output" == *"$MACTERM_RUNTIME_DIR/.server: no socket file"* ]]
  [ ! -S "$MACTERM_RUNTIME_DIR/.server" ]
}

@test "status names the server's build and pid, and exits 2 with no app" {
  "$ZMX" _internal server
  pid=$(python3 "$BATS_TEST_DIRNAME/v2client.py" server-pid)
  build=$("$ZMX" version | head -1 | cut -f3)
  run "$ZMX" status
  [ "$status" -eq 2 ]
  [ "$output" = "Server $build (pid $pid)" ]
  run "$ZMX" status --json
  [ "$status" -eq 2 ]
  [ "$(printf '%s' "$output" | python3 -c 'import json,sys; s=json.load(sys.stdin)["status"]; print(s["server"]["pid"], "version" in s)')" = "$pid False" ]
  run "$ZMX" status --socket "$MACTERM_RUNTIME_DIR/.server"
  [ "$status" -eq 2 ]
}

@test "status names the app's version and pid, then the server" {
  "$ZMX" _internal server
  pid=$(python3 "$BATS_TEST_DIRNAME/v2client.py" server-pid)
  build=$("$ZMX" version | head -1 | cut -f3)
  # A stand-in app: it serves with a version until the test ends.
  PYTHONPATH="$BATS_TEST_DIRNAME" python3 -c '
import os, sys, time
from v2client import ServerClient
app = ServerClient(level=3)
app.call("app.serve", version="1.34.0")
open(sys.argv[1], "w").write(str(os.getpid()))
time.sleep(30)
' "$RT/app.pid" &
  app_job=$!
  for _ in $(seq 100); do [ -s "$RT/app.pid" ] && break; sleep 0.1; done
  app_pid=$(<"$RT/app.pid")
  run "$ZMX" status
  kill "$app_job"
  echo "status $status: $output"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Macterm 1.34.0 (pid $app_pid)" ]
  [ "${lines[1]}" = "Server $build (pid $pid)" ]
}

@test "ssh: a leading help flag prints help, and the help flags that the relay passes reach ssh" {
  # `macterm ssh` answers a help flag before the destination itself. The
  # shell integration's relay calls `ghostty +ssh <flags> -- "$@"` (the shim
  # gives that to `macterm ssh`), so a help flag after `--` goes to ssh.
  # A script that prints its arguments stands in for ssh: GNU /bin/echo
  # answers --help itself.
  printf '#!/bin/sh\necho "$*"\n' > "$BATS_TEST_TMPDIR/ssh"
  chmod +x "$BATS_TEST_TMPDIR/ssh"
  help=$("$ZMX" help ssh)
  for args in "--help" "-h" "--verbose --help"; do
    run "$ZMX" ssh $args
    [ "$status" -eq 0 ]
    [ "$output" = "$help" ]
  done
  echo_ssh=(ssh --forward-env=false --terminfo=false --ssh "$BATS_TEST_TMPDIR/ssh")
  run "$ZMX" "${echo_ssh[@]}" -- --help
  [ "$status" -eq 0 ]
  [ "$output" = "--help" ]
  run "$ZMX" "${echo_ssh[@]}" -- -p 2222 prod
  [ "$output" = "-p 2222 prod" ]
  run "$ZMX" "${echo_ssh[@]}" user@example.com -h
  [ "$status" -eq 0 ]
  [ "$output" = "user@example.com -h" ]
}

@test "version names the build" {
  run "$ZMX" version
  [ "$status" -eq 0 ]
  # A plain `zig build` has no build key in the version; `build-server.sh`
  # adds `+thdxg.<key>`.
  [[ "${lines[0]}" == macterm$'\t\t'1.0.1* ]]
  [[ "$output" != *zmx* ]]
}

# Polls `macterm pane dump` until a line of its text is $2.
wait_dump() {
  local i out
  for i in $(seq 100); do
    out=$("$ZMX" pane dump --session "$1" 2>/dev/null) || true
    printf '%s\n' "$out" | grep -qxF -- "$2" && return 0
    sleep 0.1
  done
  echo "dump of $1: $out" >&2
  return 1
}

@test "pane run, key, dump and inspect reach a session with no GUI" {
  "$ZMX" _internal create-session cli1 -- /bin/sh
  run "$ZMX" pane run --session cli1 -- echo ran-it
  [ "$status" -eq 0 ]
  [ "$output" = "" ]
  wait_dump cli1 ran-it

  # Text left at the prompt runs at the Return of pane key.
  "$ZMX" pane run --no-submit --session cli1 -- echo keyed
  "$ZMX" pane key return --session cli1
  wait_dump cli1 keyed

  run "$ZMX" pane inspect --session cli1
  [ "$status" -eq 0 ]
  [[ "$output" == *"grid                80×24"* ]]
  [[ "$output" == *"cell px             -"* ]]
  [[ "$output" == *"needs confirm quit  false"* ]]

  # A program in front: inspect names it, and ctrl+c ends it.
  "$ZMX" pane run --session cli1 -- sleep 30
  for i in $(seq 100); do
    out=$("$ZMX" pane inspect --session cli1)
    [[ "$out" == *"(sleep 30)"* ]] && break
    sleep 0.1
  done
  [[ "$out" == *"needs confirm quit  true"* ]]
  "$ZMX" pane key ctrl+c --session cli1
  for i in $(seq 100); do
    out=$("$ZMX" pane inspect --session cli1)
    [[ "$out" == *"needs confirm quit  false"* ]] && break
    sleep 0.1
  done
  [[ "$out" == *"needs confirm quit  false"* ]]

  run "$ZMX" pane dump --scrollback --json --session cli1
  [ "$status" -eq 0 ]
  [[ "$output" == *'"session" : "cli1"'* ]]
}

# The job of a pane as one line for each process: its arguments, and whether
# its standard input and output are the terminal. A layout save reads it.
job_of() {
  "$ZMX" api call session.inspect --args "{\"id\":\"$1\"}" | python3 -c '
import json, sys
state = json.load(sys.stdin)["terminal"]
for p in state.get("job") or []:
    print("|".join(p["argv"]), p["on_terminal"])
print("command", state.get("command"))
print("forked", state.get("foreground_forked"))'
}

@test "session.inspect gives the processes of the job and the shell's command line" {
  "$ZMX" _internal create-session job1 -- /bin/sh
  "$ZMX" pane run --session job1 -- 'sleep 30 | cat'
  for i in $(seq 100); do
    out=$(job_of job1)
    [[ "$out" == *"cat False"* && "$out" == *"sleep|30 False"* ]] && break
    sleep 0.1
  done
  [[ "$out" == *"sleep|30 False"* ]]
  [[ "$out" == *"cat False"* ]]
  # This shell sends no mark.
  [[ "$out" == *"command None"* ]]
  "$ZMX" pane key ctrl+c --session job1

  # The mark gives the line that the shell says it ran.
  "$ZMX" pane run --session job1 -- "printf '\033]133;C;cmdline_url=sleep%%2031\a'; sleep 31"
  for i in $(seq 100); do
    out=$(job_of job1)
    [[ "$out" == *"sleep|31 True"* ]] && break
    sleep 0.1
  done
  [[ "$out" == *"sleep|31 True"* ]]
  [[ "$out" == *"command sleep 31"* ]]
  # A program that did exec is no copy.
  [[ "$out" == *"forked False"* ]]
  "$ZMX" pane key ctrl+c --session job1

  # A subshell has the arguments of the shell, and did no exec.
  "$ZMX" pane run --session job1 -- '(while :; do sleep 1; done)'
  for i in $(seq 100); do
    out=$(job_of job1)
    [[ "$out" == *"forked True"* ]] && break
    sleep 0.1
  done
  [[ "$out" == *"forked True"* ]]
}

@test "session list, info and kill" {
  "$ZMX" _internal create-session cli2 -- /bin/sh
  run "$ZMX" session list
  [ "$status" -eq 0 ]
  [[ "$output" == "cli2  clients:0  pid:"*"  -" ]]
  run "$ZMX" session info cli2 --json
  [ "$status" -eq 0 ]
  [[ "$output" == *'"name" : "cli2"'* ]]
  run "$ZMX" session kill cli2
  [ "$status" -eq 0 ]
  run "$ZMX" session info cli2
  [ "$status" -eq 1 ]
  [[ "$output" == *'no session named "cli2"'* ]]
}

@test "pane verbs name the session that the server does not have" {
  "$ZMX" _internal server
  run "$ZMX" pane dump --session nope
  [ "$status" -eq 1 ]
  [[ "$output" == *'no session named "nope"'* ]]
  run "$ZMX" pane run --session nope -- ls
  [ "$status" -eq 1 ]
}

@test "api list and describe work with no server" {
  run "$ZMX" api list
  [ "$status" -eq 0 ]
  [[ "$output" == *"session.send"*"since 3"*"Types text into a session"* ]]
  # A message that only a session process sends is not a method.
  [[ "$output" != *"history_read"* ]]
  run "$ZMX" api describe session.send
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(",".join(d["args"]["required"]))')" = "id,text" ]
  [ ! -S "$MACTERM_RUNTIME_DIR/.server" ]
  run "$ZMX" api describe nope
  [ "$status" -eq 1 ]
  [[ "$output" == *'no method named "nope"'* ]]
}

@test "api call sends a request to the server and prints the result" {
  run "$ZMX" api call ping
  [ "$status" -eq 2 ]
  "$ZMX" _internal create-session api1 -- /bin/sh
  run "$ZMX" api call session.info --args '{"id": "api1"}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | python3 -c 'import json,sys; s=json.load(sys.stdin)["session"]; print(s["id"], s["state"])')" = "api1 running" ]

  printf '{"id": "api1", "text": "echo via-api"}' | "$ZMX" api call session.send --args -
  wait_dump api1 via-api

  # Bad args fail before the request; the server's error names its code.
  run "$ZMX" api call session.send --args '{"id": "api1"}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"args.text: expected a value: the key is required"* ]]
  run "$ZMX" api call session.kill --args '{"id": "nope"}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"(not_found)"* ]]

  run "$ZMX" api call session.kill --args '{"id": "api1"}'
  [ "$status" -eq 0 ]
  run "$ZMX" session info api1
  [ "$status" -eq 1 ]
}

# Prints the value at the Python expression $1 of the JSON on stdin (`r`).
json_py() {
  python3 -c "import json, sys; r = json.load(sys.stdin); print($1)"
}

@test "api call session.history with tail_lines gives the last lines and counts the cut" {
  "$ZMX" _internal create-session tail1 -- /bin/sh
  "$ZMX" api call session.send --args '{"id": "tail1", "text": "for i in 1 2 3 4 5 6; do echo tail-$i; done"}'
  wait_dump tail1 tail-6
  run "$ZMX" api call session.history --args '{"id": "tail1", "scrollback": true, "tail_lines": 2}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'len(r["text"].rstrip("\n").split("\n")) <= 2 and r["truncated"] and r["lines_cut"] > 0')" = "True" ]
  # All lines: nothing cut.
  run "$ZMX" api call session.history --args '{"id": "tail1", "scrollback": true, "tail_lines": 100000}'
  [ "$(printf '%s' "$output" | json_py '"tail-1" in r["text"] and not r["truncated"] and r["lines_cut"] == 0')" = "True" ]
  run "$ZMX" api call session.history --args '{"id": "tail1", "tail_lines": 0}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"(invalid_args)"* ]]
}

@test "api call session.wait ends at the marker, at the timeout, when the shell is quiet, and at the exit" {
  "$ZMX" _internal create-session wait1 -- /bin/sh
  # The typed command line holds the marker, but does not start with it.
  "$ZMX" api call session.send --args '{"id": "wait1", "text": "sleep 1; echo w-$((40+2))-done"}'
  start=$(date +%s)
  run "$ZMX" api call session.wait --args '{"id": "wait1", "text": "w-42", "timeout_ms": 10000}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'r["end"], r["line"]')" = "matched w-42-done" ]
  [ $(($(date +%s) - start)) -ge 1 ]
  # A marker that is already in the text ends the wait at once.
  run "$ZMX" api call session.wait --args '{"id": "wait1", "text": "w-42", "timeout_ms": 10000}'
  [ "$(printf '%s' "$output" | json_py 'r["end"]')" = "matched" ]

  run "$ZMX" api call session.wait --args '{"id": "wait1", "text": "never-here", "timeout_ms": 300}'
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'r["end"], r.get("line")')" = "timeout None" ]

  # With no marker: no run and 500 ms with no output. A command that prints
  # nothing is a run.
  "$ZMX" api call session.send --args '{"id": "wait1", "text": "sleep 2"}'
  start=$(date +%s)
  run "$ZMX" api call session.wait --args '{"id": "wait1", "timeout_ms": 10000}'
  [ "$(printf '%s' "$output" | json_py 'r["end"]')" = "done" ]
  [ $(($(date +%s) - start)) -ge 2 ]

  "$ZMX" api call session.send --args '{"id": "wait1", "text": "exit"}'
  run "$ZMX" api call session.wait --args '{"id": "wait1", "text": "never-here", "timeout_ms": 5000}'
  [ "$(printf '%s' "$output" | json_py 'r["end"]')" = "exited" ]
}

@test "api call session.wait refuses a bad marker or timeout before it waits" {
  "$ZMX" _internal create-session wait2 -- /bin/sh
  run "$ZMX" api call session.wait --args '{"id": "wait2", "timeout_ms": 600001}'
  [ "$status" -eq 1 ]
  run "$ZMX" api call session.wait --args '{"id": "wait2", "text": ""}'
  [ "$status" -eq 1 ]
  run "$ZMX" api call session.wait --args '{"id": "nope"}'
  [ "$status" -eq 1 ]
  [[ "$output" == *"(not_found)"* ]]
  run "$ZMX" api describe session.wait
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | json_py 'sorted(r["args"]["properties"]), r["args"]["properties"]["timeout_ms"]["maximum"]')" = "['id', 'text', 'timeout_ms'] 600000" ]
}

# The runner of a palette `run:` action (src/cli/palette_exec.zig). It runs
# MACTERM_PALETTE_COMMAND through the shell, then becomes the launch.
@test "_internal palette-exec runs the command, then becomes the launch without the command in its environment" {
  run env MACTERM_PALETTE_COMMAND='echo first' "$ZMX" _internal palette-exec /bin/sh -c -- \
    /bin/sh -c 'echo "second ${MACTERM_PALETTE_COMMAND-unset}"; exit 7'
  [ "$status" -eq 7 ]
  [ "$output" = "first
second unset" ]
}

@test "_internal palette-exec runs a #! command as a script, and a failed command still starts the launch" {
  run env MACTERM_PALETTE_COMMAND='echo "failed"; exit 3' "$ZMX" _internal palette-exec /bin/sh -c -- /bin/echo launch
  [ "$status" -eq 0 ]
  [ "$output" = "failed
launch" ]
  # The trampoline is the app's, and its #! path uses the mktemp of macOS.
  if [[ "$(uname)" == Darwin ]]; then
    run env MACTERM_PALETTE_COMMAND='#!/bin/sh
echo "from a script"; exit 3' "$ZMX" _internal palette-exec /bin/sh -c -- /bin/echo launch
    [ "$status" -eq 0 ]
    [ "$output" = "from a script
launch" ]
  fi
}

@test "_internal palette-exec with no command becomes the launch, and the launch gets the default SIGPIPE" {
  command -v perl >/dev/null || skip "no perl"
  run env -u MACTERM_PALETTE_COMMAND "$ZMX" _internal palette-exec /bin/sh -c -- \
    perl -e 'print defined $SIG{PIPE} && $SIG{PIPE} eq "IGNORE" ? "ignored" : "default"'
  [ "$status" -eq 0 ]
  [ "$output" = "default" ]
}

@test "_internal palette-exec says what it cannot run" {
  run "$ZMX" _internal palette-exec
  [ "$status" -eq 2 ]
  [ "$output" = "macterm: _internal palette-exec: expected <shell> <flags…> -- <command…>" ]
  # Through sh, because bats warns on a bare exit of 127.
  run sh -c '"$0" _internal palette-exec /bin/sh -c -- /nonexistent/launch 2>&1; echo "exit $?"' "$ZMX"
  [[ "$output" == "macterm: _internal palette-exec: could not run /nonexistent/launch: "*"
exit 127" ]]
  run env MACTERM_PALETTE_COMMAND='echo x' "$ZMX" _internal palette-exec /nonexistent/shell -c -- /bin/echo launch
  [ "$status" -eq 0 ]
  [[ "$output" == "macterm: _internal palette-exec: could not start /nonexistent/shell: "*"
launch" ]]
}

@test "_internal palette-exec turns ⌃Z off for the command, then gives the launch the terminal and its settings back" {
  command -v python3 >/dev/null || skip "no python3"
  command -v bash >/dev/null || skip "no bash"
  run python3 - "$ZMX" <<'PY'
import os, pty, signal, sys
zmx = sys.argv[1]
# A runner that hangs fails the test, not the job.
signal.alarm(20)
susp = "stty -a | tr ';' '\\n' | grep -o 'susp = [^ ]*'"
# The launch says if its process group has the terminal. Without the
# tcsetpgrp of the runner, bash -i keeps it and the launch is in the background.
launch = susp + '; if [ "$(ps -o tpgid= -p $$ | tr -d " ")" = "$(ps -o pgid= -p $$ | tr -d " ")" ]; then echo FOREGROUND; else echo BACKGROUND; fi'
os.environ["MACTERM_PALETTE_COMMAND"] = "echo COMMAND; " + susp
os.environ["HOME"] = os.environ.get("BATS_TEST_TMPDIR", "/tmp")
pid, fd = pty.fork()
if pid == 0:
    os.execv(zmx, [zmx, "_internal", "palette-exec", "/bin/bash", "--norc", "-i", "-c", "--", "/bin/sh", "-c", launch])
out = b""
while True:
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
_, code = os.waitpid(pid, 0)
print(out.decode(errors="replace").replace("\r", ""))
print("runner wait status", code)
PY
  # bats shows this only when the test fails.
  echo "status $status: $output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"COMMAND"*"susp = <undef>"*"susp = ^Z"*"FOREGROUND"* ]]
}

@test "_internal palette-exec takes no help flag" {
  run "$ZMX" _internal palette-exec -h
  [ "$status" -eq 2 ]
  [ "$output" = "macterm: _internal palette-exec: expected <shell> <flags…> -- <command…>" ]
}
