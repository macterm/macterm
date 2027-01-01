#!/usr/bin/env bats
# The order of a new pane's start command and `macterm pane run` (issue
# 1542): the start command reaches the shell first, also when the CLI sends
# its input before the app made the session, and also when the session finds
# both in its sockets at once. test/run_order.py is the app and holds the
# steps. `RUN_ORDER_RUNS` sets the runs of each case.

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

setup() {
  ZMX="${ZMX:-$REPO_DIR/zig-out/bin/zmx}"
  if [[ ! -x "$ZMX" ]]; then
    (cd "$REPO_DIR" && zig build)
  fi
  RT="$(mktemp -d "${TMPDIR:-/tmp}/rt.XXXXXX")"
  export MACTERM_RUNTIME_DIR="$RT/run"
  export MACTERM_STATE_DIR="$RT/state"
  export ORDER_DIR="$RT/order"
  mkdir -p "$ORDER_DIR"
  export ZMX RT
}

@test "run order: pane run before the app made the session waits, and goes after the start command" {
  "$ZMX" _internal server
  python3 "$BATS_TEST_DIRNAME/run_order.py" late_session "${RUN_ORDER_RUNS:-3}"
}

@test "run order: the session takes the start command first when both wait in its sockets" {
  "$ZMX" _internal server
  python3 "$BATS_TEST_DIRNAME/run_order.py" both_ready "${RUN_ORDER_RUNS:-3}"
}

@test "run order: input for a pane whose session never starts gets an error that does not name zmx" {
  "$ZMX" _internal server
  python3 - <<'PY'
import time
from run_order import App, pane_run, finished
app = App()
app.pane("order-never")
start = time.monotonic()
proc = pane_run("order-never", "echo B")
app.pump(lambda: proc.poll() is not None, what="pane run")
code, _, err = finished(proc)
assert code == 1, (code, err)
assert time.monotonic() - start >= 4.5, time.monotonic() - start
assert "The session of the pane did not start." in err, err
assert "Show the tab of the pane in Macterm, then try again." in err, err
assert "zmx" not in err, err
PY
}

@test "run order: input for a session that no pane names fails at once, with no zmx in the text" {
  "$ZMX" _internal server
  run "$ZMX" pane run --session order-none -- "echo B"
  [ "$status" -eq 1 ]
  [[ "$output" == *'no session named "order-none"'* ]]
  [[ "$output" != *zmx* ]]
}

@test "run order: with no app, input for a pane with no session fails at once, as before" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
c.call("project.create", id="p1", name="One", path="/tmp")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "order-noapp"}})
PY
  local start=$SECONDS
  run "$ZMX" pane run --session order-noapp -- "echo B"
  [ "$status" -eq 1 ]
  [ $((SECONDS - start)) -lt 3 ]
  [[ "$output" == *'no session named "order-noapp"'* ]]
}

@test "run order: when the app leaves before it made the session, the input fails at once and is never typed later" {
  "$ZMX" _internal server
  python3 - <<'PY'
import time
from v2client import ServerClient
from run_order import App, pane_run, finished
app = App()
app.pane("order-gone")
proc = pane_run("order-gone", "echo LATE_B")
app.pump_for(0.3)
start = time.monotonic()
app.app.close()
code, _, err = finished(proc)
assert code == 2, (code, err)
assert time.monotonic() - start < 2, time.monotonic() - start
assert "Macterm quit before the session of the pane started." in err, err
assert "Start Macterm, then try again." in err, err
# A session of that name that starts later gets no input.
c = ServerClient(level=3)
c.call("session.create", id="order-gone", command=[b"/bin/sh"])
time.sleep(0.5)
assert b"LATE_B" not in c.call("session.history", id="order-gone")["text"]
PY
}

@test "run order: when the session's start fails, the waiting input fails at once with its own text" {
  "$ZMX" _internal server
  python3 - <<'PY'
import time
from run_order import App, pane_run, finished
app = App()
app.pane("order-bad")
proc = pane_run("order-bad", "echo B")
app.pump_for(0.3)
start = time.monotonic()
res = app.app.request("session.create", id="order-bad", command=[b"/bin/sh"], cwd=b"/nonexistent/folder")
assert res["err"]["code"] == "start_failed", res
app.pump(lambda: proc.poll() is not None, what="pane run")
code, _, err = finished(proc)
assert code == 1, (code, err)
assert time.monotonic() - start < 2, time.monotonic() - start
assert "The session of the pane did not start: cannot enter directory /nonexistent/folder" in err, err
assert "Correct the cause, then open a new pane." in err, err
PY
}
