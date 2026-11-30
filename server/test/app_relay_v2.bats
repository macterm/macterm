#!/usr/bin/env bats
# The app actions (src/app_relay.zig, design/011 Decision): the server sends
# each one to the connection that sent `app.serve`, and sends the app's
# answer back. test/v2client.py is the client and the app.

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
  export ZMX RT
}

@test "app actions: with no app, an action fails with no_app" {
  "$ZMX" server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
res = c.request("window.list")
assert res["err"]["code"] == "no_app", res
assert res["err"]["hint"], res
# A bad argument fails before the server looks for the app.
res = c.request("window.focus", window=5)
assert res["err"]["code"] == "invalid_args", res
PY
}

@test "app actions: the app gets the request with its arguments, and its answer goes back with the client's id" {
  "$ZMX" server
  python3 - <<'PY'
from v2client import ServerClient, CONTROL
app = ServerClient(level=3)
assert app.call("app.serve") == {}
cli = ServerClient(level=3)

cli.next_id = 100
cli.send_msg(CONTROL, {"id": 40, "m": "widget.remove", "a": {"widget": "2", "force": True}})
reqs = lambda: [v for v in app.control() if isinstance(v, dict) and v.get("m") == "widget.remove"]
app.wait(reqs, what="the relayed request")
req = reqs()[0]
assert req["a"] == {"widget": "2", "force": True}, req
app.send_msg(CONTROL, {"re": req["id"], "err": {"code": "busy", "message": "a process runs", "hint": "pass --force"}})
found = lambda: [v for v in cli.control() if isinstance(v, dict) and v.get("re") == 40]
cli.wait(found, what="the answer")
assert found()[0]["err"] == {"code": "busy", "message": "a process runs", "hint": "pass --force"}, found()

cli.send_msg(CONTROL, {"id": 41, "m": "tutor.render", "a": {"topic": "pinned"}})
app.wait(lambda: [v for v in app.control() if isinstance(v, dict) and v.get("m") == "tutor.render"], what="the second request")
req = [v for v in app.control() if isinstance(v, dict) and v.get("m") == "tutor.render"][0]
app.send_msg(CONTROL, {"re": req["id"], "ok": {"topic": "pinned", "text": "Hi."}})
found = lambda: [v for v in cli.control() if isinstance(v, dict) and v.get("re") == 41]
cli.wait(found, what="the result")
assert found()[0]["ok"] == {"topic": "pinned", "text": "Hi."}, found()

# A response that answers nothing, or that does not come from the app, goes
# nowhere.
app.send_msg(CONTROL, {"re": 999, "ok": {}})
cli.send_msg(CONTROL, {"re": req["id"], "ok": {}})
assert cli.call("ping") == {}
PY
}

@test "app actions: the end of the app's connection fails the actions that wait, and only then can another connection be the app" {
  "$ZMX" server
  python3 - <<'PY'
from v2client import ServerClient, CONTROL
app = ServerClient(level=3)
app.call("app.serve")
cli = ServerClient(level=3)
cli.send_msg(CONTROL, {"id": 7, "m": "palette.list", "a": {}})
app.wait(lambda: [v for v in app.control() if isinstance(v, dict) and v.get("m") == "palette.list"], what="the relayed request")
app.close()
found = lambda: [v for v in cli.control() if isinstance(v, dict) and v.get("re") == 7]
cli.wait(found, what="the failure")
assert found()[0]["err"]["code"] == "no_app", found()
cli.next_id = 8
assert cli.request("palette.list")["err"]["code"] == "no_app"

# A new app takes the place of the app that left. While it is connected,
# another connection cannot take its place.
a2 = ServerClient(level=3)
a2.call("app.serve")
a3 = ServerClient(level=3)
assert a3.request("app.serve")["err"]["code"] == "refused"
assert a2.call("app.serve") == {}
cli.send_msg(CONTROL, {"id": 20, "m": "window.new", "a": {}})
a2.wait(lambda: [v for v in a2.control() if isinstance(v, dict) and v.get("m") == "window.new"], what="the request at the app")
assert not [v for v in a3.control() if isinstance(v, dict) and v.get("m") == "window.new"]
a2.close()
a3.wait(lambda: a3.request("app.serve").get("ok") == {}, what="the place of the app that left")
PY
}
