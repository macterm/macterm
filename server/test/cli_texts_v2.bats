#!/usr/bin/env bats
# What the CLI says to people (issue 1554): no help names zmx, and many
# clients at the same time all reach the server.

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

@test "cli texts: no help of the CLI names zmx" {
  CONTRACT="$REPO_DIR/src/cli/golden/contract.json" python3 - <<'PY'
import json, os, re, subprocess
zmx = os.environ["ZMX"]
contract = json.load(open(os.environ["CONTRACT"]))
paths = [tuple(c["path"]) for c in contract["commands"]]
seen, found = set(), []
while paths:
    path = paths.pop()
    # `help` lists every command again; `ssh` runs the real ssh.
    if path in seen or len(path) > 3 or "help" in path or path[:1] == ("ssh",):
        continue
    seen.add(path)
    out = subprocess.run([zmx, *path, "--help"], capture_output=True, text=True, timeout=10, stdin=subprocess.DEVNULL)
    text = out.stdout + out.stderr
    if re.search("zmx", text, re.I):
        found.append(" ".join(path) or "(root)")
    # The subcommands that the help lists, also the ones that v1 did not have.
    section = text.split("SUBCOMMANDS:", 1)[1] if "SUBCOMMANDS:" in text else ""
    for line in section.splitlines():
        m = re.match(r"  (\S+)", line)
        if m and not line.startswith("   "):
            paths.append(path + (m.group(1),))
assert len(seen) > 60, len(seen)
assert not found, "zmx in the help of: %s" % ", ".join(found)
PY
}

# Many `pane run` at the same time against an app that takes 50 ms for
# each answer (issue 1560). 64 answers in a row take 3.2 s, longer than the
# 2 s in which the app must answer the server: while the app answers others,
# a request that waits in its queue does not fail. More clients than the
# server takes (64) wait in its backlog. Writes the count of busy clients to
# "$RT/busy" and the count that worked to "$RT/worked".
many_pane_run() {
  export MACTERM_STATE_DIR="$RT/state"
  "$ZMX" _internal server
  COUNT="$1" python3 - <<'PY'
import os, subprocess
from run_order import App
from v2client import Client
app = App()
app.pane("many")
app.app.call("session.create", id="many", command=[b"/bin/sh", b"-c", b"exec cat >/dev/null"])
view = Client("many")
view.attach()
view.wait_msg("state")
app.views["many"] = view
app.delay = 0.05
count = int(os.environ["COUNT"])
procs = [subprocess.Popen([os.environ["ZMX"], "pane", "run", "--session", "many", "--", "echo %d" % i],
                          stdout=subprocess.DEVNULL, stderr=subprocess.PIPE) for i in range(count)]
# A client waits at most 30 s for its turn and then 47 s for its reply.
app.pump(lambda: all(p.poll() is not None for p in procs), timeout=120, what="%d pane run" % count)
busy = "the server runs, but it did not take this command in 30 s"
errors = [p.stderr.read().decode() for p in procs if p.returncode != 0]
other = [e for e in errors if busy not in e]
assert not other, "%d failed with another text: %s" % (len(other), other[0])
with open(os.path.join(os.environ["RT"], "busy"), "w") as f:
    f.write(str(len(errors)))
with open(os.path.join(os.environ["RT"], "worked"), "w") as f:
    f.write(str(count - len(errors)))
PY
}

@test "cli texts: 100 pane run at the same time all work while the app answers slowly" {
  # 100 answers take 5 s here, and less than 30 s on a slow Mac.
  many_pane_run 100
  [ "$(command cat "$RT/busy")" -eq 0 ]
}

@test "cli texts: of 300 pane run at the same time, each one works or says that the server is busy" {
  # The rule, not the speed of the Mac: no client says that the server is
  # not reachable, that the app did not answer or that the server stopped
  # answering. On a slow Mac the last clients wait longer than 30 s for
  # their turn and say that the server is busy. The first 64 always get a
  # place.
  many_pane_run 300
  [ "$(command cat "$RT/worked")" -ge 64 ]
}

@test "cli texts: a server that closes the connection before its hello is not a wait of 30 s" {
  # A server that stops closes the clients in its backlog. The CLI connects
  # again while a server holds the lock, and does not count the closed
  # connection as time in the queue.
  mkdir -p "$MACTERM_RUNTIME_DIR"
  python3 - "$MACTERM_RUNTIME_DIR" <<'PY' &
import fcntl, os, socket, sys, time
d = sys.argv[1]
lock = open(os.path.join(d, ".server.lock"), "w")
fcntl.flock(lock, fcntl.LOCK_EX)
s = socket.socket(socket.AF_UNIX)
s.bind(os.path.join(d, ".server"))
s.listen(8)
open(os.path.join(d, "ready"), "w").close()
# Read the hello of the first 5 connections and close them, then stop: no
# lock holder.
for _ in range(5):
    c, _ = s.accept()
    c.recv(65536)
    c.close()
s.close()
lock.close()
PY
  local fake=$!
  for _ in $(seq 50); do [ -e "$MACTERM_RUNTIME_DIR/ready" ] && break; sleep 0.1; done
  local start=$SECONDS
  run "$ZMX" status
  local took=$((SECONDS - start))
  kill "$fake" 2>/dev/null || true
  wait "$fake" 2>/dev/null || true
  [ "$status" -eq 2 ]
  [ "$took" -le 5 ]
  [[ "$output" != *"the server runs"* ]]
  [[ "$output" == *"Is Macterm running?"* ]]
}

@test "cli texts: a command that waits 30 s for a busy server says that it is busy" {
  "$ZMX" _internal server
  "$ZMX" _internal create-session busy -- /bin/sh
  # 64 waits hold each place of the server for 45 s.
  local pids=()
  for _ in $(seq 64); do
    "$ZMX" api call session.wait --args '{"id": "busy", "text": "never-1554", "timeout_ms": 45000}' >/dev/null 2>&1 &
    pids+=($!)
  done
  sleep 2
  local start=$SECONDS
  run "$ZMX" status
  local took=$((SECONDS - start))
  kill "${pids[@]}" 2>/dev/null || true
  wait "${pids[@]}" 2>/dev/null || true
  [ "$status" -eq 2 ]
  [ "$took" -ge 25 ] && [ "$took" -le 40 ]
  [[ "$output" == *"the server runs, but it did not take this command in 30 s"* ]]
  [[ "$output" == *"It can be busy with many other commands. Wait, then try again."* ]]
  [[ "$output" != *"Is Macterm running?"* ]]
}

@test "cli texts: a socket that no server holds fails at once" {
  mkdir -p "$MACTERM_RUNTIME_DIR"
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.close()' "$MACTERM_RUNTIME_DIR/.server"
  # A server that stopped leaves its lock file, with no holder.
  touch "$MACTERM_RUNTIME_DIR/.server.lock"
  local start=$SECONDS
  run "$ZMX" status
  [ "$status" -eq 2 ]
  [ $((SECONDS - start)) -lt 2 ]
  [[ "$output" == *"connection refused"* ]]
}
