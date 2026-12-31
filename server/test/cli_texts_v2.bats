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

@test "cli texts: 300 pane run at the same time all reach the server while the app answers slowly" {
  export MACTERM_STATE_DIR="$RT/state"
  "$ZMX" _internal server
  python3 - <<'PY'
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
# 300 answers take 6 s: the last clients wait longer than the 5 s of a
# handshake, in the backlog of the server. 64 answers in a row stay under
# the 2 s in which the app must answer the server.
app.delay = 0.02
# Each client waits while the server asks the app, so more clients than
# the server takes at once are connected.
procs = [subprocess.Popen([os.environ["ZMX"], "pane", "run", "--session", "many", "--", "echo %d" % i],
                          stdout=subprocess.DEVNULL, stderr=subprocess.PIPE) for i in range(300)]
app.pump(lambda: all(p.poll() is not None for p in procs), timeout=60, what="300 pane run")
errors = [p.stderr.read().decode() for p in procs if p.returncode != 0]
assert not errors, "%d failed: %s" % (len(errors), errors[0])
PY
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
