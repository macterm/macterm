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
  "$ZMX" _internal server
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
  "$ZMX" _internal server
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

@test "ssh askpass: the app gets the pid of the client's process from the socket, not the pid that the client sent" {
  "$ZMX" _internal server
  python3 - <<'PY'
import os
from v2client import ServerClient, CONTROL
app = ServerClient(level=3)
assert app.call("app.serve") == {}
cli = ServerClient(level=3)
cli.send_msg(CONTROL, {"id": 50, "m": "ssh.askpass", "a": {"prompt": "Password: ", "pid": 1}})
reqs = lambda: [v for v in app.control() if isinstance(v, dict) and v.get("m") == "ssh.askpass"]
app.wait(reqs, what="the relayed askpass")
req = reqs()[0]
# The client runs in this process.
assert req["a"]["pid"] == os.getpid(), req
assert req["a"]["prompt"] == "Password: ", req
app.send_msg(CONTROL, {"re": req["id"], "ok": {"answer": "s3cret"}})
found = lambda: [v for v in cli.control() if isinstance(v, dict) and v.get("re") == 50]
cli.wait(found, what="the answer")
assert found()[0]["ok"] == {"answer": "s3cret"}, found()
PY
}

@test "app actions: the end of the app's connection fails the actions that wait, and only then can another connection be the app" {
  "$ZMX" _internal server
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

@test "app info: the version that the app gave and its process, and no_app with no app" {
  "$ZMX" _internal server
  python3 - <<'PY'
import os
from v2client import ServerClient
cli = ServerClient(level=3)
res = cli.request("app.info")
assert res["err"]["code"] == "no_app", res
app = ServerClient(level=3)
assert app.call("app.serve", version="1.34.0") == {}
# The app and the client are this process.
assert cli.call("app.info") == {"version": "1.34.0", "pid": os.getpid()}, cli.call("app.info")
app.close()
cli.wait(lambda: cli.request("app.info").get("err", {}).get("code") == "no_app", what="no_app after the app left")
# An app that gives no version.
a2 = ServerClient(level=3)
a2.call("app.serve")
assert cli.call("app.info") == {"pid": os.getpid()}, cli.call("app.info")
PY
}

# The server asks the app for the pane's view (`pane.surface`) before it
# types into a session or inspects one (issue 0445). test/pane_surface.py
# holds the steps that the two tests share.
@test "pane surface: a read-only pane refuses input, a writable one takes it, and the view goes into session.inspect" {
  "$ZMX" _internal server
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import ServerClient, CONTROL
from pane_surface import Steps
t = Steps()

t.cli.send_msg(CONTROL, {"id": 50, "m": "session.send", "a": {"id": "s1", "text": b"echo REFUSED_MARK"}})
t.answer(read_only=True)
res = t.reply(50)
assert res["err"]["code"] == "read_only", res
assert res["err"]["hint"], res
t.cli.send_msg(CONTROL, {"id": 51, "m": "session.key", "a": {"id": "s1", "chord": "ctrl+c"}})
t.answer(read_only=True)
assert t.reply(51)["err"]["code"] == "read_only"

t.cli.send_msg(CONTROL, {"id": 52, "m": "session.send", "a": {"id": "s1", "text": b"echo TYPED_$((1+1))"}})
t.answer()
assert t.reply(52).get("ok") == {}
t.wait_text(b"TYPED_2")
assert b"REFUSED_MARK" not in t.history()

t.cli.send_msg(CONTROL, {"id": 53, "m": "session.inspect", "a": {"id": "s1"}})
t.answer(input=False, cell_width_px=16, cell_height_px=34, width_px=1920, height_px=1360, content_scale=2.0)
res = t.reply(53)["ok"]
assert res["surface"]["cell_width_px"] == 16 and res["surface"]["content_scale"] == 2.0, res
assert res["terminal"]["cols"] > 0, res
PY
}

@test "pane surface: pane key follows the app's macos-option-as-alt, and a pane that the app does not know takes input" {
  "$ZMX" _internal server
  "$ZMX" _internal create-session s1 -- /bin/sh -c 'exec cat -v'
  python3 - <<'PY'
from v2client import ServerClient, CONTROL
from pane_surface import Steps
t = Steps()

def key(rid, chord, **surface):
    t.cli.send_msg(CONTROL, {"id": rid, "m": "session.key", "a": {"id": "s1", "chord": chord}})
    t.answer(**surface)
    assert t.reply(rid).get("ok") == {}

# Option is Alt: opt+x sends ESC x, which cat -v shows as ^[x.
key(60, "opt+x", option_as_alt="true")
key(61, "return")
t.wait_text(b"^[x")
escapes = t.history().count(b"^[")
# Option is not Alt: no ESC. ghostty's encoder reads the setting only on
# macOS, where the app is.
import sys
if sys.platform == "darwin":
    key(62, "opt+x", option_as_alt="false")
    key(63, "shift+1")
    key(64, "return")
    t.wait_text(b"!")
    assert t.history().count(b"^[") == escapes, t.history()

# The app knows no pane of the session: the input goes as with no app.
t.cli.send_msg(CONTROL, {"id": 65, "m": "session.send", "a": {"id": "s1", "text": b"NO_PANE"}})
t.app.wait(t.asked, what="the server's pane.surface")
req = t.asked()[0]
t.done.add(req["id"])
t.app.send_msg(CONTROL, {"re": req["id"], "err": {"code": "not_found", "message": "No pane."}})
assert t.reply(65).get("ok") == {}
t.wait_text(b"NO_PANE")
PY
}

@test "pane surface: an app that does not answer refuses the input (fail closed), and an app that leaves lets it go" {
  "$ZMX" _internal server
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
import time
from v2client import ServerClient, CONTROL
from pane_surface import Steps
t = Steps()
start = time.monotonic()
t.cli.send_msg(CONTROL, {"id": 70, "m": "session.send", "a": {"id": "s1", "text": b"echo LATE_$((2+2))"}})
t.cli.send_msg(CONTROL, {"id": 71, "m": "session.send", "a": {"id": "s1", "text": b"echo LATER_$((2+2))"}})
assert t.reply(70)["err"]["code"] == "timeout", t.reply(70)
assert t.reply(71)["err"]["code"] == "timeout", t.reply(71)
assert time.monotonic() - start >= 1.5
assert b"LATE" not in t.history()

# The app leaves while input waits: with no app, the input goes, in order.
t.cli.send_msg(CONTROL, {"id": 72, "m": "session.send", "a": {"id": "s1", "text": b"echo FIRST_$((1+1))"}})
t.cli.send_msg(CONTROL, {"id": 73, "m": "session.send", "a": {"id": "s1", "text": b"echo SECOND_$((1+1))"}})
t.app.wait(lambda: len(t.asked()) == 4, what="two new asks")
t.app.close()
assert t.reply(72).get("ok") == {} and t.reply(73).get("ok") == {}
t.wait_text(b"SECOND_2")
text = t.history()
assert text.index(b"FIRST_2") < text.index(b"SECOND_2"), text
PY
}

@test "pane surface: the app's own request does not wait for the app" {
  "$ZMX" _internal server
  "$ZMX" _internal create-session s1 -- /bin/sh
  python3 - <<'PY'
from v2client import ServerClient, CONTROL
from pane_surface import Steps
t = Steps()
# The app's inspect goes to the session at once: the app waits for the
# reply, so it cannot answer pane.surface.
res = t.app.call("session.inspect", id="s1")
assert "surface" not in res or res["surface"] is None, res
assert not t.asked()
PY
}
