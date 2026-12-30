#!/usr/bin/env bats
# The model on the server's socket (src/model_ipc.zig, design/010 §2, §3):
# `state.subscribe`, the model requests and their events, `cause`, the ring
# of request ids, and `model.json` across a new server. test/v2client.py is
# the client.

load test_helper

setup_file() {
  export PYTHONPATH="$BATS_TEST_DIRNAME"
}

# The helper's setup, and a state folder for `model.json`.
setup() {
  ZMX="${ZMX:-$REPO_DIR/zig-out/bin/zmx}"
  if [[ ! -x "$ZMX" ]]; then
    (cd "$REPO_DIR" && zig build)
  fi
  RT="$(mktemp -d "${TMPDIR:-/tmp}/rt.XXXXXX")"
  export MACTERM_RUNTIME_DIR="$RT/run"
  export MACTERM_STATE_DIR="$RT/state"
  export ZMX RT
}

@test "model: a server with no state folder has no model" {
  unset MACTERM_STATE_DIR
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
st = c.call("state.subscribe")
assert st.get("model") is None, st
assert st["sessions"] == []
res = c.request("project.create", id="p1", name="One", path="/tmp")
assert res["err"]["code"] == "unavailable", res
PY
  [ ! -e "$RT/state" ]
}

@test "model: requests make one batch each, with cause on the requester's connection" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient, CONTROL
c = ServerClient(level=3)
other = ServerClient(level=3)
st = c.call("state.subscribe")
assert st["model"]["projects"] == [] and st["readonly"] is False, st
seq = st["seq"]

def batch_of(client, rid):
    """The batch with `cause` rid on the requester's side, and the reply
    after it."""
    msgs = [v for v in client.control() if isinstance(v, dict)]
    at = next(i for i, v in enumerate(msgs) if v.get("cause") == rid)
    reply = next(i for i, v in enumerate(msgs) if v.get("re") == rid)
    assert at < reply, "the batch goes before the reply"
    return msgs[at]

rid = c.next_id
assert c.call("project.create", id="p1", name="One", path="/tmp/one") == {}
b = batch_of(c, rid)
assert b["seq"] == seq + 1
names = [e["e"] for e in b["ev"]]
assert names == ["project.set", "project.order"], names
assert b["ev"][0]["a"]["project"]["name"] == "One"
# The other client gets the same batch with no cause.
ob = other.wait(lambda: [v for v in other.control() if isinstance(v, dict) and v.get("seq") == seq + 1], what="the batch")
ob = [v for v in other.control() if isinstance(v, dict) and v.get("seq") == seq + 1][0]
assert ob.get("cause") is None and [e["e"] for e in ob["ev"]] == names

pane = lambda pid: {"t": "pane", "a": {"id": pid, "session": "macterm-x-" + pid}}
tree = {"t": "split", "a": {"id": "s1", "dir": "horizontal", "ratio": 0.5, "first": pane("a"), "second": pane("b")}}
rid = c.next_id
c.call("tab.create", project="p1", id="t1", root=tree)
b = batch_of(c, rid)
tab = next(e["a"] for e in b["ev"] if e["e"] == "tab.set")
assert tab["project"] == "p1" and tab["tab"]["focused"] == "a", tab
order = next(e["a"] for e in b["ev"] if e["e"] == "tab.order")
assert order == {"project": "p1", "ids": ["t1"], "active_tab": "t1"}, order

rid = c.next_id
c.call("pane.split", tab="t1", target="b", new={"id": "c", "session": "macterm-x-c"}, split_id="s2", dir="vertical")
tab = next(e["a"] for e in batch_of(c, rid)["ev"] if e["e"] == "tab.set")
assert tab["tab"]["focused"] == "c", tab
assert tab["tab"]["root"]["a"]["second"]["a"]["id"] == "s2"

rid = c.next_id
c.call("split.ratio", id="s1", ratio=0.3)
tab = next(e["a"] for e in batch_of(c, rid)["ev"] if e["e"] == "tab.set")
assert abs(tab["tab"]["root"]["a"]["ratio"] - 0.3) < 1e-9

rid = c.next_id
c.call("pane.zoom", tab="t1", pane="a")
tab = next(e["a"] for e in batch_of(c, rid)["ev"] if e["e"] == "tab.set")
assert tab["zoomed"] == "a" and tab["tab"]["focused"] == "a", tab
assert c.call("state.subscribe")["zoomed"] == [{"tab": "t1", "pane": "a"}]

# A project with tabs holds a project too. A project that holds one is not removed.
rid = c.next_id
assert c.call("project.create", id="p2", name="Two", path="/tmp/two", parent="p1") == {}
orders = [e["a"] for e in batch_of(c, rid)["ev"] if e["e"] == "project.order"]
assert orders == [{"parent": "p1", "ids": ["p2"]}], orders
assert c.request("project.remove", id="p1")["err"]["code"] == "invalid_args"
assert c.call("project.reorder", parent="p1", ids=["p2"]) == {}
assert c.call("project.remove", id="p2").get("panes", []) == []

# Errors: an id in use, an unknown id, a request that the model refuses.
assert c.request("tab.create", project="p1", id="t2", root=pane("a"))["err"]["code"] == "duplicate_id"
assert c.request("pane.focus", id="nope")["err"]["code"] == "not_found"
assert c.request("project.reorder", ids=["p1", "p1"])["err"]["code"] == "invalid_args"
# A ">" in the name of a tree project: refused, with nothing changed.
res = c.request("project.create", id="p3", name="a>b", path="/tmp/three")
assert res["err"] == {"code": "invalid_args", "message": "A project name cannot contain \">\"."}, res
res = c.request("project.set", id="p1", name="a>b", path="/tmp/moved")
assert res["err"]["code"] == "invalid_args", res
assert [p for p in c.call("state.subscribe")["model"]["projects"] if p["id"] == "p1"][0]["path"] == "/tmp/one"
assert c.request("pane.split", tab="t1", target="b", new={"id": "d", "session": "x"}, split_id="s3", dir="sideways")["err"]["code"] == "invalid_args"
# A refused request sends no batch.
before = len([v for v in c.control() if isinstance(v, dict) and "seq" in v])
assert c.request("tab.close", id="nope")["err"]["code"] == "not_found"
assert len([v for v in c.control() if isinstance(v, dict) and "seq" in v]) == before

# The selection, then a close: the panes leave the model.
rid = c.next_id
c.call("select.set", project="p1", tab="t1")
assert [e["a"] for e in batch_of(c, rid)["ev"] if e["e"] == "selection"] == [{"active_project": "p1"}]
rid = c.next_id
res = c.call("tab.close", id="t1")
assert sorted(p["id"] for p in res["panes"]) == ["a", "b", "c"], res
b = batch_of(c, rid)
gone = sorted(e["a"]["id"] for e in b["ev"] if e["e"] == "pane.removed")
assert gone == ["a", "b", "c"], b
assert [e["a"] for e in b["ev"] if e["e"] == "tab.remove"] == [{"project": "p1", "id": "t1"}]
PY
}

@test "model: a request sent again gets its first reply, also after a resume" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient, CONTROL
c = ServerClient(level=3)
st = c.call("state.subscribe")
c.call("project.create", id="p1", name="One", path="/tmp/one")
pane = {"t": "pane", "a": {"id": "a", "session": "macterm-x-a"}}
c.send_msg(CONTROL, {"id": 50, "m": "tab.create", "a": {"project": "p1", "id": "t1", "root": pane}})
c.wait(lambda: [v for v in c.control() if isinstance(v, dict) and v.get("re") == 50], what="the reply")
batches = lambda cl: [v for v in cl.control() if isinstance(v, dict) and "seq" in v]
n = len(batches(c))
c.send_msg(CONTROL, {"id": 50, "m": "tab.create", "a": {"project": "p1", "id": "t1", "root": pane}})
c.wait(lambda: len([v for v in c.control() if isinstance(v, dict) and v.get("re") == 50]) == 2, what="the second reply")
replies = [v for v in c.control() if isinstance(v, dict) and v.get("re") == 50]
assert replies[0] == replies[1] and "ok" in replies[1], replies
assert len(batches(c)) == n, "no second batch"

# A new connection: the same request id is a new request.
d = ServerClient(level=3)
d.send_msg(CONTROL, {"id": 50, "m": "tab.create", "a": {"project": "p1", "id": "t1", "root": pane}})
d.wait(lambda: [v for v in d.control() if isinstance(v, dict) and v.get("re") == 50], what="the reply")
assert [v for v in d.control() if isinstance(v, dict) and v.get("re") == 50][0]["err"]["code"] == "duplicate_id"

# A connection that resumes as the first client gets the first reply.
e = ServerClient(level=3)
e.call("control.resume", epoch=st["epoch"], seq=st["seq"], client=st["client"])
e.send_msg(CONTROL, {"id": 50, "m": "tab.create", "a": {"project": "p1", "id": "t1", "root": pane}})
e.wait(lambda: [v for v in e.control() if isinstance(v, dict) and v.get("re") == 50], what="the reply")
assert "ok" in [v for v in e.control() if isinstance(v, dict) and v.get("re") == 50][0]
PY
}

@test "model: model.json survives a new server, and is on disk 100 ms after a change" {
  "$ZMX" _internal server
  python3 - <<'PY'
import json, os, time
from v2client import ServerClient
path = os.path.join(os.environ["MACTERM_STATE_DIR"], "model.json")
c = ServerClient(level=3)
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "macterm-x-a"}})
deadline = time.time() + 5
while not os.path.exists(path):
    assert time.time() < deadline, "no model.json"
    time.sleep(0.02)
time.sleep(0.3)
saved = json.load(open(path))
assert saved["version"] == 2 and "workspaces" not in saved, saved
assert saved["projects"][0]["tabs"][0]["id"] == "t1"

# A change, then server.exit at once: the old server writes before it
# answers, and the new one reads it.
c.call("tab.set", id="t1", title="kept")
assert c.call("server.exit") == {}
assert os.system(os.environ["ZMX"] + " _internal server") == 0
n = ServerClient(level=3)
model = n.call("state.subscribe")["model"]
assert model["projects"][0]["id"] == "p1"
assert model["projects"][0]["tabs"][0]["custom_title"] == "kept", model
PY
}

@test "model: SIGTERM writes the model" {
  "$ZMX" _internal server
  python3 - <<'PY'
import json, os, signal
from v2client import ServerClient, wait_dead
c = ServerClient(level=3)
c.call("project.create", id="p1", name="One", path="/tmp/one")
pid = c.peer_pid()
os.kill(pid, signal.SIGTERM)
wait_dead(pid)
path = os.path.join(os.environ["MACTERM_STATE_DIR"], "model.json")
assert json.load(open(path))["projects"][0]["id"] == "p1"
PY
}

@test "model: a file of a newer build is read-only and stays as it was" {
  mkdir -p "$RT/state"
  printf '{"version": 99, "projects": []}\n' > "$RT/state/model.json"
  cp "$RT/state/model.json" "$RT/before.json"
  "$ZMX" _internal server
  python3 - <<'PY'
import os, signal
from v2client import ServerClient, wait_dead
c = ServerClient(level=3)
assert c.call("state.subscribe")["readonly"] is True
assert c.request("project.create", id="p1", name="One", path="/tmp")["err"]["code"] == "model_readonly"
pid = c.peer_pid()
os.kill(pid, signal.SIGTERM)
wait_dead(pid)
PY
  cmp "$RT/state/model.json" "$RT/before.json"
}

@test "model: model.import replaces the model once" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
c.call("state.subscribe")
bad = {"projects": [{"id": "p1", "name": "One", "path": "/a", "active_tab": "zz"}]}
res = c.request("model.import", model=bad, source="test")
assert res["err"]["code"] == "invalid_args" and "projects[0].active_tab" in res["err"]["message"], res
good = {
    "projects": [{"id": "p1", "name": "One", "path": "/a", "tabs": [
        {"id": "t1", "root": {"t": "pane", "a": {"id": "a", "session": "macterm-x-a"}}, "focused": "a"}], "active_tab": "t1"}],
    "selection": {"active_project": "p1"},
}
c.call("model.import", model=good, source="test")
st = c.call("state.subscribe")
assert st["model"]["imported_v1"] is True and st["model"]["projects"][0]["tabs"][0]["id"] == "t1", st
assert c.request("model.import", model=good, source="test")["err"]["code"] == "refused"
PY
}

@test "model: a pane that leaves the model ends its local session" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient, wait_dead
c = ServerClient(level=3)
s = c.call("session.create", id="macterm-x-a", command=[b"/bin/sh"])["session"]
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "macterm-x-a"}})
c.call("pane.close", id="a")
c.wait_event("session.exit", lambda a: a["id"] == "macterm-x-a")
wait_dead(s["pid"])
PY
}

@test "model: a session that another pane names, and a remote pane's session, stay" {
  "$ZMX" _internal server
  python3 - <<'PY'
import time
from v2client import ServerClient, alive
c = ServerClient(level=3)
s = c.call("session.create", id="shared", command=[b"/bin/sh"])["session"]
r = c.call("session.create", id="remote-name", command=[b"/bin/sh"])["session"]
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "shared"}})
c.call("tab.create", project="p1", id="t2", root={"t": "pane", "a": {"id": "b", "session": "shared"}})
c.call("tab.create", project="p1", id="t3", root={"t": "pane", "a": {"id": "c", "session": "remote-name", "host": "me@host"}})
assert [p["id"] for p in c.call("pane.close", id="b")["panes"]] == ["b"]
res = c.call("tab.close", id="t3")
assert res["panes"] == [{"id": "c", "session": "remote-name", "host": "me@host"}], res
time.sleep(0.5)
assert alive(s["pid"]) and alive(r["pid"])
assert set(c.sessions()) == {"shared", "remote-name"}
PY
}

@test "model: a pane that shows a Markdown file has no session, and its close ends none" {
  "$ZMX" _internal server
  python3 - <<'PY'
import time
from v2client import ServerClient, alive
c = ServerClient(level=3)
s = c.call("session.create", id="macterm-x-a", command=[b"/bin/sh"])["session"]
md = {"id": "m", "session": "", "host": "me@host", "markdown": "/tmp/one/README.md"}
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "macterm-x-a"}})
for bad in ({"id": "n", "session": ""}, {"id": "n", "session": "x", "markdown": "/a.md"}, {"id": "n", "session": "", "markdown": "a.md"}):
    res = c.request("pane.split", tab="t1", target="a", new=bad, split_id="s1", dir="horizontal")
    assert res["err"]["code"] == "invalid_args", (bad, res)
c.call("pane.split", tab="t1", target="a", new=md, split_id="s1", dir="horizontal")

def shown():
    return c.call("state.subscribe")["model"]["projects"][0]["tabs"][0]["root"]["a"]["second"]["a"]

assert shown()["markdown"] == "/tmp/one/README.md" and shown()["session"] == "", shown()
c.call("pane.set", id="m", markdown="/tmp/one/docs/plan.md")
assert shown()["markdown"] == "/tmp/one/docs/plan.md", shown()
res = c.request("pane.set", id="a", markdown="/tmp/one/README.md")
assert res["err"]["code"] == "invalid_args", res
# An empty session name is no session: nothing goes to the host of the pane.
for method in ("session.info", "session.inspect", "session.kill", "pane.seen"):
    res = c.request(method, id="")
    assert res["err"]["code"] == "not_found", (method, res)
res = c.call("pane.close", id="m")
assert res["panes"] == [{"id": "m", "session": "", "host": "me@host"}], res
time.sleep(0.3)
assert alive(s["pid"]) and set(c.sessions()) == {"macterm-x-a"}
PY
}

@test "model: tabs and panes move between tabs and projects with no pane lost" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
pane = lambda pid: {"t": "pane", "a": {"id": pid, "session": "macterm-x-" + pid}}
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("project.create", id="pin", name="Pinned", sidebar="top", removable=False, alias="pinned")
c.call("tab.create", project="p1", id="t1", root=pane("a"))
c.call("tab.create", project="p1", id="t2", root=pane("b"))
c.call("tab.move", id="t2", to_project="pin")
c.call("pane.move", id="a", dest="b", zone="left", split_id="s1")
c.call("pane.separate", id="a", tab_id="t3")
c.call("tab.merge", src="t3", dst="t2", target_pane="b", zone="bottom", split_id="s2")
m = c.call("state.subscribe")["model"]
pin = next(p for p in m["projects"] if p["id"] == "pin")
assert [t["id"] for t in pin["tabs"]] == ["t2"] and pin["active_tab"] == "t2", pin
root = pin["tabs"][0]["root"]
assert root["t"] == "split" and root["a"]["dir"] == "vertical", root
assert next(p for p in m["projects"] if p["id"] == "p1").get("tabs", []) == []
assert "pane.removed" not in [e["e"] for e in c.events()]
PY
}

@test "model: swap, replace, folders, a new tree and an even tab" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
pane = lambda pid: {"t": "pane", "a": {"id": pid, "session": "macterm-x-" + pid}}
split = lambda sid, d, r, a, b: {"t": "split", "a": {"id": sid, "dir": d, "ratio": r, "first": a, "second": b}}
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("tab.create", project="p1", id="t1", root=split("s1", "horizontal", 0.3, pane("a"), pane("b")))

def tab():
    m = c.call("state.subscribe")["model"]
    return next(p for p in m["projects"] if p["id"] == "p1")["tabs"][0]

c.call("pane.swap", id="a", other="b")
root = tab()["root"]
assert [root["a"]["first"]["a"]["id"], root["a"]["second"]["a"]["id"]] == ["b", "a"], root

res = c.call("pane.replace", id="a", new={"id": "n", "session": "macterm-x-n"})
assert [p["id"] for p in res["panes"]] == ["a"], res
assert tab()["root"]["a"]["second"]["a"]["id"] == "n"

c.call("pane.set", id="n", cwd="/tmp/one/src")
assert tab()["root"]["a"]["second"]["a"]["cwd"] == "/tmp/one/src"

c.call("tab.rebalance", id="t1")
assert tab()["root"]["a"]["ratio"] == 0.5

res = c.call("tab.layout", id="t1", root=split("s9", "vertical", 0.5, pane("n"), pane("z")), focused="z")
assert [p["id"] for p in res["panes"]] == ["b"], res
t = tab()
assert t["focused"] == "z" and t["root"]["a"]["id"] == "s9", t
bad = c.request("pane.swap", id="n", other="nope")
assert bad["err"]["code"] == "invalid_args", bad

# A grid is one change: the target is the top-left cell, every cell is even.
c.call("tab.create", project="p1", id="t2", root=pane("g"))
new = [{"id": "g%d" % i, "session": "macterm-x-g%d" % i} for i in range(1, 6)]
c.call("pane.grid", tab="t2", target="g", rows=2, columns=3, new=new, split_ids=["q%d" % i for i in range(1, 6)])
m = c.call("state.subscribe")["model"]
t2 = next(t for t in next(p for p in m["projects"] if p["id"] == "p1")["tabs"] if t["id"] == "t2")
def leaves(n):
    return [n["a"]["id"]] if n["t"] == "pane" else leaves(n["a"]["first"]) + leaves(n["a"]["second"])
assert leaves(t2["root"]) == ["g", "g2", "g3", "g1", "g4", "g5"], leaves(t2["root"])
assert t2["focused"] == "g"
short = c.request("pane.grid", tab="t2", target="g", rows=2, columns=2, new=new[:1], split_ids=["x"])
assert short["err"]["code"] == "invalid_args", short
PY
}

@test "model: the capability fields of a project refuse what they do not allow" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
pane = lambda pid: {"t": "pane", "a": {"id": pid, "session": "macterm-x-" + pid}}
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("project.create", id="pin", name="Pinned", sidebar="top", removable=False, alias="pinned")
c.call("project.create", id="w1", name="Widget", sidebar="none", single_tab=True)
st = c.call("state.subscribe")["model"]
pin = next(p for p in st["projects"] if p["id"] == "pin")
assert pin["sidebar"] == "top" and pin["removable"] is False and pin["alias"] == "pinned", pin
# An alias is unique. A hidden project is at the top level and holds no project.
assert c.request("project.create", id="pin2", name="P", sidebar="top", alias="pinned")["err"]["code"] == "duplicate_id"
assert c.request("project.create", id="x", name="X", path="/x", parent="pin")["err"]["code"] == "invalid_args"
assert c.request("project.create", id="y", name="Y", sidebar="bottom", parent="p1")["err"]["code"] == "invalid_args"
assert c.request("project.set", id="pin", parent="p1")["err"]["code"] == "invalid_args"
# A single_tab project holds one tab.
c.call("tab.create", project="w1", id="t1", root=pane("a"))
assert c.request("tab.create", project="w1", id="t2", root=pane("b"))["err"]["code"] == "refused"
c.call("tab.create", project="p1", id="t3", root=pane("c"))
assert c.request("tab.move", id="t3", to_project="w1")["err"]["code"] == "refused"
# No window selects a project that no window draws.
assert c.request("select.set", project="w1")["err"]["code"] == "refused"
assert c.request("select.set", tab="t1")["err"]["code"] == "refused"
assert c.call("select.set", project="pin") == {}
# A project that is not removable stays; a widget goes with its tab.
assert c.request("project.remove", id="pin")["err"]["code"] == "refused"
res = c.call("project.remove", id="w1")
assert [p["id"] for p in res["panes"]] == ["a"], res
c.wait_event("project.remove", lambda a: a["id"] == "w1")
# The order of the top level has the tree projects only.
assert c.call("project.reorder", ids=["p1"]) == {}
assert c.request("project.reorder", ids=["p1", "pin"])["err"]["code"] == "invalid_args"
PY
}

@test "model: a model.json of version 1 with workspaces loads, and the server writes version 2" {
  mkdir -p "$RT/state"
  cat > "$RT/state/model.json" <<'JSON'
{"version": 1,
 "projects": [{"id": "p1", "name": "One", "path": "/a", "kind": "project"},
              {"id": "g1", "name": "G", "path": "", "kind": "group"}],
 "workspaces": [{"id": "p1", "kind": "project", "active_tab": "t1",
                 "tabs": [{"id": "t1", "root": {"pane": {"id": "a", "session": "macterm-x-a"}}}]},
                {"id": "pin", "kind": "pinned"},
                {"id": "q", "kind": "quick", "tabs": [{"id": "t2", "root": {"pane": {"id": "b", "session": "macterm-x-b"}}}]}],
 "selection": {"active_project": "p1"}}
JSON
  "$ZMX" _internal server
  python3 - <<'PY'
import json, os, time
from v2client import ServerClient
c = ServerClient(level=3)
st = c.call("state.subscribe")
assert st["readonly"] is False, st
projects = {p["id"]: p for p in st["model"]["projects"]}
assert set(projects) == {"p1", "g1", "pin", "q"}, projects
assert projects["p1"]["tabs"][0]["id"] == "t1" and projects["p1"]["active_tab"] == "t1"
assert projects["pin"]["alias"] == "pinned" and projects["pin"]["sidebar"] == "top"
assert projects["q"]["alias"] == "quick" and projects["q"]["single_tab"] is True and projects["q"]["tabs"][0]["id"] == "t2"
c.call("tab.set", id="t1", title="new")
path = os.path.join(os.environ["MACTERM_STATE_DIR"], "model.json")
deadline = time.time() + 5
while json.load(open(path))["version"] != 2:
    assert time.time() < deadline, "no version 2"
    time.sleep(0.05)
saved = json.load(open(path))
assert "workspaces" not in saved and all("kind" not in p for p in saved["projects"]), saved
PY
}

@test "model: model.options sets the rebalance of a request that does not say" {
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
pane = lambda pid: {"id": pid, "session": "macterm-x-" + pid}
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": pane("a")})
c.call("pane.split", tab="t1", target="a", new=pane("b"), split_id="s1", dir="horizontal")
c.call("pane.split", tab="t1", target="b", new=pane("c"), split_id="s2", dir="horizontal")
root = c.call("state.subscribe")["model"]["projects"][0]["tabs"][0]["root"]
assert root["a"]["ratio"] == 0.5, root
c.call("model.options", auto_tiling=True)
c.call("pane.split", tab="t1", target="c", new=pane("d"), split_id="s3", dir="horizontal")
root = c.call("state.subscribe")["model"]["projects"][0]["tabs"][0]["root"]
assert abs(root["a"]["ratio"] - 0.25) < 1e-9, root
PY
}

@test "model: a file that does not parse is read-only and stays as it was" {
  mkdir -p "$RT/state"
  printf 'not json\n' > "$RT/state/model.json"
  "$ZMX" _internal server
  python3 - <<'PY'
import os, signal
from v2client import ServerClient, wait_dead
c = ServerClient(level=3)
assert c.call("state.subscribe")["readonly"] is True
assert c.request("model.import", model={}, source="test")["err"]["code"] == "model_readonly"
assert c.call("model.options", auto_tiling=True) == {}
pid = c.peer_pid()
os.kill(pid, signal.SIGTERM)
wait_dead(pid)
PY
  [ "$(cat "$RT/state/model.json")" = "not json" ]
}

@test "model: the CLI finds a pane by project, tab and pane, and names the pane of a session" {
  unset MACTERM_SESSION
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
c.call("session.create", id="macterm-cli-a", command=[b"/bin/sh"])
c.call("session.create", id="macterm-cli-b", command=[b"/bin/sh"])
c.call("session.create", id="macterm-cli-orphan", command=[b"/bin/sh"])
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "macterm-cli-a"}})
c.call("tab.create", project="p1", id="t2", root={"t": "pane", "a": {"id": "b", "session": "macterm-cli-b", "cwd": "/tmp/b"}})
c.call("select.set", project="p1", tab="t2")
PY
  run "$ZMX" pane inspect --project One --tab 1 --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | python3 -c 'import json,sys; i=json.load(sys.stdin)["inspect"]; print(i["id"], i["session"])')" = "a macterm-cli-a" ]
  # No selector: the focused pane of the active tab of the active project.
  run "$ZMX" pane key return
  [ "$status" -eq 0 ]
  [ "$output" = "tab:2  pane:1  *  macterm-cli-b  -  /tmp/b  -" ]
  run "$ZMX" pane run --project One --tab 3 -- ls
  [ "$status" -eq 1 ]
  [[ "$output" == *'no tab matches "3"'* ]]
  run "$ZMX" session list
  [ "$status" -eq 0 ]
  [[ "$output" == *"macterm-cli-a "*"attached-pane"* ]]
  [[ "$output" == *"macterm-cli-orphan "*"orphan"* ]]
}

@test "model: the CLI reads the model and ends no session whose shell exited" {
  unset MACTERM_SESSION
  "$ZMX" _internal server
  python3 - <<'PY'
import time
from v2client import ServerClient
c = ServerClient(level=3)
c.call("state.subscribe", status_read=False)
c.call("session.create", id="macterm-cli-done", command=[b"/bin/sh", b"-c", b"echo last-words; exit 3"])
c.wait_event("session.exit", lambda a: a["id"] == "macterm-cli-done")
PY
  for _ in 1 2; do
    run "$ZMX" pane dump --session macterm-cli-done
    [ "$status" -eq 0 ]
    [[ "$output" == *last-words* ]]
  done
  run "$ZMX" session list
  [ "$status" -eq 0 ]
  run "$ZMX" pane dump --session macterm-cli-done
  [ "$status" -eq 0 ]
}

@test "model: the CLI lists, renames, moves, zooms, resizes, closes and removes" {
  unset MACTERM_SESSION
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
for s in ("a", "b", "c"):
    c.call("session.create", id="macterm-mv-" + s, command=[b"/bin/sh"])
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("project.create", id="p2", name="Two", path="/tmp/two", parent="p1")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "macterm-mv-a"}})
c.call("tab.create", project="p1", id="t2", root={"t": "pane", "a": {"id": "b", "session": "macterm-mv-b"}})
c.call("pane.split", tab="t2", target="b", new={"id": "c", "session": "macterm-mv-c"}, split_id="s1", dir="horizontal")
c.call("select.set", project="p1", tab="t2")
PY
  run "$ZMX" project list
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "project:1  *  One  -    2 tabs  /tmp/one" ]
  [ "${lines[1]}" = "project:2     Two  One  0 tabs  /tmp/two" ]
  run "$ZMX" project rename 2 Three
  [ "$status" -eq 0 ]
  [[ "$output" == *Three* ]]
  run "$ZMX" tab rename 1 first
  [ "$output" = "tab:1     first  One  1 pane" ]
  run "$ZMX" tab move first 2
  [ "$output" = "tab:2     first  One  1 pane" ]
  run "$ZMX" pane zoom --session macterm-mv-c
  [ "$status" -eq 0 ]
  run "$ZMX" pane resize-split --session macterm-mv-c --axis horizontal --ratio 0.3
  [ "$status" -eq 0 ]
  run "$ZMX" api call state.subscribe --args '{"status_read": false}'
  [ "$status" -eq 0 ]
  printf '%s' "$output" | python3 -c '
import json, sys
st = json.load(sys.stdin)
tab = [t for p in st["model"]["projects"] for t in p["tabs"] if t["id"] == "t2"][0]
assert abs(tab["root"]["a"]["ratio"] - 0.3) < 1e-9, tab
assert {"tab": "t2", "pane": "c"} in st["zoomed"], st["zoomed"]
' 
  run "$ZMX" pane list --tab 1 --json
  [ "$(printf '%s' "$output" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["panes"]))')" = "2" ]
  # An idle shell is not busy: no --force is needed.
  run "$ZMX" pane close --session macterm-mv-c
  [ "$status" -eq 0 ]
  run "$ZMX" tab close first
  [ "$status" -eq 0 ]
  run "$ZMX" project remove One
  [ "$status" -eq 0 ]
  run "$ZMX" project list
  [ "$output" = "" ]
}

@test "model: a bare pane close inside a pane closes nothing (issue 1395)" {
  unset MACTERM_SESSION
  "$ZMX" _internal server
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
for s in ("a", "b"):
    c.call("session.create", id="macterm-in-" + s, command=[b"/bin/sh"])
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "macterm-in-a"}})
c.call("pane.split", tab="t1", target="a", new={"id": "b", "session": "macterm-in-b"}, split_id="s1", dir="horizontal")
c.call("select.set", project="p1", tab="t1")
PY
  # Typed in the shell of pane b, with the environment of a Macterm pane.
  local env="MACTERM_SESSION=macterm-in-b MACTERM_RUNTIME_DIR=$MACTERM_RUNTIME_DIR"
  run "$ZMX" pane run --session macterm-in-b -- "$env $ZMX pane close --force; echo bare=\$?"
  [ "$status" -eq 0 ]
  run "$ZMX" pane run --session macterm-in-b -- "$env $ZMX pane close --project One --force; echo project=\$?"
  [ "$status" -eq 0 ]
  run "$ZMX" api call session.wait --args '{"id": "macterm-in-b", "text": "project=", "timeout_ms": 10000}'
  [ "$status" -eq 0 ]
  [[ "$output" == *matched* ]]
  run "$ZMX" pane dump --session macterm-in-b
  [[ "$output" == *"bare=1"* ]]
  [[ "$output" == *"project=1"* ]]
  [[ "$output" == *"pane close requires --pane or --session"* ]]
  [[ "$output" == *'hint: run `macterm pane list` for targets'* ]]
  run "$ZMX" pane list --json
  [ "$(printf '%s' "$output" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["panes"]))')" = "2" ]
  # An explicit --session closes the pane that the shell runs in.
  run "$ZMX" pane run --session macterm-in-b -- "$env $ZMX pane close --session \"\$MACTERM_SESSION\" --force"
  [ "$status" -eq 0 ]
  for _ in $(seq 50); do
    run "$ZMX" pane list --json
    [ "$(printf '%s' "$output" | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["panes"]))')" = "1" ] && break
    sleep 0.1
  done
  [[ "$output" == *macterm-in-a* ]]
  [[ "$output" != *macterm-in-b* ]]
}

@test "model: the verbs that make panes ask the app, and print the rows of the model" {
  unset MACTERM_SESSION
  "$ZMX" _internal server
  # With no app, a verb that makes a pane exits 2, as for no server.
  run "$ZMX" tab new
  [ "$status" -eq 2 ]
  python3 - <<'PY'
from v2client import ServerClient
c = ServerClient(level=3)
c.call("session.create", id="macterm-mk-a", command=[b"/bin/sh"])
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("tab.create", project="p1", id="t1", root={"t": "pane", "a": {"id": "a", "session": "macterm-mk-a"}})
c.call("select.set", project="p1", tab="t1")
PY
  # A stand-in app: it makes what the app makes, and answers the new ids.
  python3 - "$RT/ready" 2>"$RT/app.log" <<'PY' &
import sys
from v2client import ServerClient, CONTROL
app = ServerClient(level=3)
app.call("app.serve")
open(sys.argv[1], "w").close()
done = set()
made = 0
pending = lambda: [v for v in app.control() if isinstance(v, dict) and "m" in v and v["id"] not in done]
while made < 4:
    app.wait(pending, what="a relayed request", timeout=30)
    for req in pending():
        done.add(req["id"])
        a = req.get("a") or {}
        if req["m"] == "project.view":
            # No titles: the rows show what the model has.
            app.send_msg(CONTROL, {"re": req["id"], "err": {"code": "unknown_method", "message": "no"}})
            continue
        made += 1
        if req["m"] == "tab.new":
            assert a.get("project") == "One" and a.get("run") == "ls" and a.get("focus") is False, a
            app.call("session.create", id="macterm-mk-b", command=[b"/bin/sh"])
            app.call("tab.create", project="p1", id="t2", root={"t": "pane", "a": {"id": "b", "session": "macterm-mk-b", "cwd": "/tmp/b"}}, focus=False)
            app.send_msg(CONTROL, {"re": req["id"], "ok": {"id": "t2"}})
        elif req["m"] == "pane.new":
            assert a.get("session") == "macterm-mk-a" and a.get("direction") == "right", a
            app.call("session.create", id="macterm-mk-c", command=[b"/bin/sh"])
            app.call("pane.split", tab="t1", target="a", new={"id": "c", "session": "macterm-mk-c"}, split_id="s1", dir="horizontal")
            app.send_msg(CONTROL, {"re": req["id"], "ok": {"id": "c"}})
        elif req["m"] == "grid":
            assert a.get("pane") == "1" and a.get("rows") == 2 and a.get("columns") == 1 and a.get("run") == "top", a
            app.send_msg(CONTROL, {"re": req["id"], "ok": {"ids": ["c"]}})
        elif req["m"] == "project.new":
            assert (a["path"], a["name"], a["parent"], a["select"], a.get("skip_folder_check", False)) == ("/tmp/two", "Two", "One", True, False), a
            app.call("project.create", id="p2", name="Two", path="/tmp/two", parent="p1")
            app.send_msg(CONTROL, {"re": req["id"], "ok": {"id": "p2"}})
        else:
            app.send_msg(CONTROL, {"re": req["id"], "err": {"code": "unknown_method", "message": "no"}})
PY
  for _ in $(seq 100); do [ -e "$RT/ready" ] && break; sleep 0.05; done
  run "$ZMX" tab new --project One --run ls --no-focus
  [ "$status" -eq 0 ]
  [ "$output" = "tab:2     -  One  1 pane" ]
  run "$ZMX" pane split --session macterm-mk-a --direction right
  [ "$status" -eq 0 ]
  [[ "$output" == "tab:1  pane:2  "*"macterm-mk-c"* ]]
  run "$ZMX" grid 2x1 --pane 1 --run top
  [ "$status" -eq 0 ]
  [[ "$output" == *"macterm-mk-c"* ]]
  run "$ZMX" project create /tmp/two --name Two --parent One --select
  [ "$status" -eq 0 ]
  [ "$output" = "project:2     Two  One  0 tabs  /tmp/two" ]
  # The CLI refuses a grid over 16 cells before it asks the app.
  run "$ZMX" grid 5x4
  [ "$status" -eq 1 ]
  [ "$output" = "macterm: grid caps at 16 cells" ]
  wait
}

@test "model: project move changes the parent and the slot, as the sidebar does" {
  unset MACTERM_SESSION
  "$ZMX" _internal server
  python3 - <<'PY2'
from v2client import ServerClient
c = ServerClient(level=3)
c.call("project.create", id="p1", name="One", path="/tmp/one")
c.call("project.create", id="p2", name="Two", path="/tmp/two")
c.call("project.create", id="p3", name="Three", path="/tmp/three")
c.call("project.create", id="p4", name="Four", path="/tmp/four", parent="p1")
c.call("project.create", id="pq", name="Quick", path="/tmp", sidebar="none", alias="quick")
PY2
  # --to alone: the end of the destination.
  run "$ZMX" project move Three --to One
  [ "$status" -eq 0 ]
  [ "$output" = "project:3     Three  One  0 tabs  /tmp/three" ]
  run "$ZMX" project move Three --to One --slot 1
  [ "$status" -eq 0 ]
  run "$ZMX" project list
  [ "${lines[1]}" = "project:2     Three  One  0 tabs  /tmp/three" ]
  [ "${lines[2]}" = "project:3     Four   One  0 tabs  /tmp/four" ]
  run "$ZMX" project move Four --to root --slot 1
  [ "$status" -eq 0 ]
  run "$ZMX" project list
  [ "${lines[0]}" = "project:1     Four   -    0 tabs  /tmp/four" ]
  [ "${lines[3]}" = "project:4     Two    -    0 tabs  /tmp/two" ]
  # A move to the place where the project is changes nothing and works.
  run "$ZMX" project move Three --to One
  [ "$status" -eq 0 ]
  [ "$output" = "project:3     Three  One  0 tabs  /tmp/three" ]
  run "$ZMX" project move project:4 --slot 2 --json
  [ "$status" -eq 0 ]
  [ "$(printf '%s' "$output" | python3 -c 'import json,sys; r=json.load(sys.stdin)["projects"]; print(r[0]["id"], r[0]["index"])')" = "p2 2" ]
  run "$ZMX" project list
  before="$output"
  # Refusals change nothing.
  run "$ZMX" project move One --to Three
  [ "$status" -eq 1 ]
  [[ "$output" == *'cannot move "One" into "One > Three": "One > Three" is inside "One"'* ]]
  run "$ZMX" project move One --to One
  [ "$status" -eq 1 ]
  [[ "$output" == *'cannot move "One" into itself'* ]]
  run "$ZMX" project move Two --slot 9
  [ "$status" -eq 1 ]
  [[ "$output" == *"slot must be between 1 and 3"* ]]
  run "$ZMX" project move Two --slot 0
  [ "$status" -eq 1 ]
  run "$ZMX" project move Two
  [ "$status" -eq 1 ]
  run "$ZMX" project move Two --to ""
  [ "$status" -eq 1 ]
  run "$ZMX" project move Two --slot x
  [ "$status" -eq 64 ]
  run "$ZMX" project move quick --to One
  [ "$status" -eq 1 ]
  [[ "$output" == *"the Quick section cannot be moved"* ]]
  run "$ZMX" project move Two --to quick
  [ "$status" -eq 1 ]
  [[ "$output" == *"Quick is not a project of the tree"* ]]
  run "$ZMX" project list
  [ "$output" = "$before" ]
  # A name that two projects have stays ambiguous, for each selector.
  run "$ZMX" api call project.create --args '{"id": "p5", "name": "Two", "path": "/tmp/two2", "parent": "p1"}'
  [ "$status" -eq 0 ]
  run "$ZMX" project move Two --to root
  [ "$status" -eq 1 ]
  [[ "$output" == *'2 projects are named "Two"'* ]]
  run "$ZMX" project move Four --to Two
  [ "$status" -eq 1 ]
  [[ "$output" == *'2 projects are named "Two"'* ]]
  # One request moves the project to the end of its new parent.
  run "$ZMX" api call project.set --args '{"id": "p4", "parent": "p1"}'
  [ "$status" -eq 0 ]
  run "$ZMX" api call state.subscribe --args '{"status_read": false}'
  printf '%s' "$output" | python3 -c '
import json, sys
st = json.load(sys.stdin)
order = {p["id"]: p.get("sort_order") for p in st["model"]["projects"]}
inside = sorted((v, k) for k, v in order.items() if k in ("p3", "p5", "p4"))
assert [k for _, k in inside] == ["p3", "p5", "p4"], order
'
}
