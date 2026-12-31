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
