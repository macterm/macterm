"""Tab and split-tree semantics over the control plane: creation, splits,
grids, focus, and the busy-close contract."""

import os
import time
import uuid

from _harness import wait_for


def test_new_tab_is_active_and_listed(app, fresh_tab):
    tabs = app.cli_json("tab", "list")["tabs"]
    mine = [tab for tab in tabs if tab["id"] == fresh_tab["id"]]
    assert len(mine) == 1
    assert mine[0]["active"]
    assert mine[0]["paneCount"] == 1


def test_split_creates_a_second_live_pane(app, fresh_tab, live_pane):
    app.cli("pane", "split", "--direction", "right", "--session", live_pane["session"])
    panes = app.panes(tab=fresh_tab["id"])
    assert len(panes) == 2
    new = next(pane for pane in panes if pane["id"] != live_pane["id"])
    # The split pane must come up as a real shell, not just a tree node.
    wait_for(
        lambda: app.pane_text(pane=new["id"]),
        timeout=60,
        message="the split pane's shell prompt",
    )


def test_a_split_pane_shell_gets_no_resize_from_the_split(app, fresh_tab, live_pane):
    """A new split pane starts its shell after the split animation, so the
    slide sends it no resize (issue 0426). The trap is set only when the
    shell reads the command, so a slow shell start can miss the slide."""
    nonce = uuid.uuid4().hex[:8]
    command = (
        f'/bin/sh -c "w() {{ printf resized-%s {nonce}; echo; }}; trap w WINCH; '
        f'sleep 2; printf settled-%s {nonce}; echo"'
    )
    app.cli("pane", "split", "--direction", "right", "--run", command, "--session", live_pane["session"])
    panes = app.panes(tab=fresh_tab["id"])
    new = next(pane for pane in panes if pane["id"] != live_pane["id"])

    def finished():
        text = app.pane_text(pane=new["id"])
        return text if text and f"settled-{nonce}" in text else None

    text = wait_for(finished, timeout=60, message="the split pane's command to finish")
    assert f"resized-{nonce}" not in text


def test_grid_makes_two_by_two(app, fresh_tab, live_pane):
    app.cli("grid", "2x2", "--session", live_pane["session"])
    panes = app.panes(tab=fresh_tab["id"])
    assert len(panes) == 4
    # Four distinct sessions — the grid spawned three new shells, not aliases.
    assert len({pane["session"] for pane in panes}) == 4


def test_focus_moves_between_panes(app, fresh_tab, live_pane):
    app.cli("pane", "split", "--direction", "down", "--session", live_pane["session"])
    panes = app.panes(tab=fresh_tab["id"])
    assert len(panes) == 2
    # Round-trip focus across both panes and back; exactly one focused pane
    # at every step.
    for target in (panes[1], panes[0], panes[1]):
        app.cli("pane", "focus", "--session", target["session"])
        focused = [pane["session"] for pane in app.panes(tab=fresh_tab["id"]) if pane["focused"]]
        assert focused == [target["session"]]


def test_focus_direction_moves_from_the_origin_and_no_ops_at_the_edge(app, fresh_tab, live_pane):
    """`pane focus --direction` is the half of a vim-tmux-navigator-style keymap
    that lives outside the editor: the plugin calls it only after failing to
    move within its own splits, so the edge case is API surface. No neighbour
    that way must exit 0 and report the origin unchanged — a plugin tells
    "didn't move" from "failed" by comparing the reported session, not by
    parsing an error."""
    app.cli("pane", "split", "--direction", "down", "--session", live_pane["session"])
    panes = app.panes(tab=fresh_tab["id"])
    assert len(panes) == 2
    top, bottom = panes[0], panes[1]

    # Up from the bottom pane lands on the top one, and says so.
    moved = app.cli_json("pane", "focus", "--direction", "up", "--session", bottom["session"])
    assert moved["panes"][0]["session"] == top["session"]
    focused = [pane["session"] for pane in app.panes(tab=fresh_tab["id"]) if pane["focused"]]
    assert focused == [top["session"]]

    # Already topmost: still ok, focus unchanged, origin reported back.
    edge = app.cli_json("pane", "focus", "--direction", "up", "--session", top["session"])
    assert edge["panes"][0]["session"] == top["session"]
    focused = [pane["session"] for pane in app.panes(tab=fresh_tab["id"]) if pane["focused"]]
    assert focused == [top["session"]]

    # Down from the top pane goes back — the direction isn't one-way.
    back = app.cli_json("pane", "focus", "--direction", "down", "--session", top["session"])
    assert back["panes"][0]["session"] == bottom["session"]


def test_tab_move_places_tab_at_its_final_slot(app, fresh_tab):
    """`tab move` speaks final positions: the slot argument is where the tab
    ends up in `tab list` order, in both directions — no drag-and-drop offset
    arithmetic leaks to the caller."""
    second = app.cli_json("tab", "new")["tabs"][0]
    tabs = app.cli_json("tab", "list")["tabs"]
    fresh_slot = next(t["index"] for t in tabs if t["id"] == fresh_tab["id"])

    # Move the newest tab up into the fresh tab's slot; the pair swaps.
    moved = app.cli_json("tab", "move", second["id"], str(fresh_slot))["tabs"][0]
    assert moved["index"] == fresh_slot
    after = app.cli_json("tab", "list")["tabs"]
    assert [t["id"] for t in after[fresh_slot - 1 : fresh_slot + 1]] == [second["id"], fresh_tab["id"]]

    # And back down toward the end — the direction that needs the coordinate
    # conversion server-side.
    restored = app.cli_json("tab", "move", second["id"], str(fresh_slot + 1))["tabs"][0]
    assert restored["index"] == fresh_slot + 1
    after = app.cli_json("tab", "list")["tabs"]
    assert [t["id"] for t in after[fresh_slot - 1 : fresh_slot + 1]] == [fresh_tab["id"], second["id"]]

    # Out-of-range slots are a typed error, never a silent clamp.
    refused = app.cli("tab", "move", second["id"], str(len(after) + 1), check=False)
    assert refused.returncode == 1
    assert refused.stdout == ""  # safe-fail contract: stdout only on success


def test_tab_close_follows_the_running_program_signal(app, ghostty_config):
    """Under `confirm-close-surface = true`, `tab close` without --force
    succeeds iff `pane inspect` reports no running program
    (needsConfirmQuit). Both read the app's verdict
    (`close.judge`), so the two cannot disagree.
    Which branch runs is environment-dependent BY DESIGN: where shell
    integration reaches the zmx session shell (dev machines) an idle pane
    reads false and closes freely; where it can't (CI's bash 3.2 login shell
    gets no integration through the zmx daemon) the signal is pessimistically
    always-true and even an idle tab demands --force."""
    ghostty_config("confirm-close-surface = true\n")
    tab = app.cli_json("tab", "new")["tabs"][0]
    pane = wait_for(lambda: app.panes(tab=tab["id"]), message="the new tab's pane")[0]
    wait_for(lambda: app.pane_text(pane=pane["id"]), timeout=60, message="an idle prompt")

    if app.pane_inspect(pane=pane["id"])["needsConfirmQuit"]:
        refused = app.cli("tab", "close", tab["id"], check=False)
        assert refused.returncode == 1
        assert "running program" in refused.stderr
        app.cli("tab", "close", tab["id"], "--force")
    else:
        app.cli("tab", "close", tab["id"])
    assert tab["id"] not in {t["id"] for t in app.cli_json("tab", "list")["tabs"]}


def _start_sleep(app, pane):
    nonce = uuid.uuid4().hex[:12]
    app.pane_run(
        f'/bin/sh -c "printf started-%s {nonce}; echo; sleep 300"',
        pane=pane["id"],
    )
    wait_for(
        lambda: f"started-{nonce}" in (app.pane_text(pane=pane["id"], scrollback=True) or ""),
        timeout=60,
        message="the sleep to start",
    )


def test_busy_tab_close_needs_no_force_by_default(app, fresh_tab, live_pane):
    """Macterm's default is `confirm-close-surface = false`."""
    _start_sleep(app, live_pane)
    app.cli("tab", "close", fresh_tab["id"])
    assert fresh_tab["id"] not in {t["id"] for t in app.cli_json("tab", "list")["tabs"]}


def test_busy_tab_close_refused_then_forced(app, ghostty_config, fresh_tab, live_pane):
    """The typed `busy` error is API surface: under
    `confirm-close-surface = true`, headless callers get it instead of the
    UI's confirmation dialog, and `--force` is the override. Sync via
    an output marker (see test_terminal_io for why not needsConfirmQuit);
    the refusal itself holds in every environment — with shell integration
    ghostty knows a program is running, and without it the signal is
    pessimistically true anyway."""
    ghostty_config("confirm-close-surface = true\n")
    _start_sleep(app, live_pane)

    refused = app.cli("tab", "close", fresh_tab["id"], check=False)
    assert refused.returncode == 1
    assert "running program" in refused.stderr
    assert refused.stdout == ""  # safe-fail contract: stdout only on success

    app.cli("tab", "close", fresh_tab["id"], "--force")
    assert fresh_tab["id"] not in {t["id"] for t in app.cli_json("tab", "list")["tabs"]}


def test_pane_list_reports_running_then_done(app, fresh_tab, live_pane):
    """`pane list` reports a command as running, then done (#705). Agents
    wait on these states. The pane's tab was shown, then another tab took
    its place: looking at the active tab acknowledges `done` at once and
    sets the pane back to idle."""
    app.cli_json("tab", "new")

    def state():
        return next(p["state"] for p in app.panes(tab=fresh_tab["id"]) if p["id"] == live_pane["id"])

    # The marker comes after a pause: the output heartbeat fires at once on
    # the echo of the command and drops output for 500 ms after it. The next
    # heartbeat re-reads the foreground while `sh -c` holds it.
    nonce = uuid.uuid4().hex[:12]
    app.pane_run(f'/bin/sh -c "sleep 1; printf started-%s {nonce}; echo; sleep 6"', pane=live_pane["id"])
    wait_for(lambda: state() == "running", timeout=30, message="pane list to report running")
    wait_for(lambda: state() == "done", timeout=60, message="pane list to report done")


def _run_script(app, pane, text):
    """Run the lines of `text` as a script in the pane, and wait until it
    ended."""
    nonce = uuid.uuid4().hex[:12]
    script = os.path.join(app.home, f"script-{nonce}.sh")
    with open(script, "w") as f:
        f.write(f"{text}\necho ended-{nonce}\n")
    app.pane_run(f"/bin/sh {script}", pane=pane["id"])
    wait_for(
        lambda: f"ended-{nonce}" in (app.pane_text(pane=pane["id"], scrollback=True) or ""),
        timeout=60,
        message="the script to end",
    )


def _run_marked(app, pane, seconds):
    """Run a command of `seconds` with its own OSC 133 marks. CI's login
    shell sends no marks, so the script prints them."""
    _run_script(app, pane, f"printf '\\033]133;C\\007'\nsleep {seconds}\nprintf '\\033]133;D;0\\007'")


def test_a_finished_command_notifies_by_the_ghostty_keys(app, ghostty_config, fresh_tab, live_pane):
    """The defaults post for a command of 5 s or more in a pane that is not
    focused. `never` posts nothing."""
    posted = f"pane {live_pane['id']} notification posted".lower()

    def count():
        return app.app_log().lower().count(posted)

    app.cli_json("tab", "new")
    _run_marked(app, live_pane, 1)
    _run_marked(app, live_pane, 6)
    wait_for(lambda: count() > 0, timeout=30, message="the notification of the long command")
    assert count() == 1, "the short command posted too"

    # The last command proves by its line that the log has caught up.
    ghostty_config("notify-on-command-finish = never\n")
    _run_marked(app, live_pane, 6)
    ghostty_config("notify-on-command-finish-after = 1s\n")
    _run_marked(app, live_pane, 2)
    wait_for(lambda: count() > 1, timeout=30, message="the notification with a shorter time")
    assert count() == 2, "never posted a notification"


def test_a_program_notifies_by_desktop_notifications(app, ghostty_config, fresh_tab, live_pane):
    """OSC 9 from a pane that is not focused posts, and posts nothing under
    `desktop-notifications = false`."""
    posted = f"pane {live_pane['id']} notification posted".lower()

    def count():
        return app.app_log().lower().count(posted)

    def notify():
        _run_script(app, live_pane, "printf '\\033]9;hello\\007'")

    app.cli_json("tab", "new")
    ghostty_config("desktop-notifications = false\n")
    notify()
    ghostty_config("")
    notify()
    wait_for(lambda: count() > 0, timeout=30, message="the notification of the program")
    assert count() == 1, "desktop-notifications = false posted a notification"


BAD_HOST = "e2e-badhost.invalid"
FAILED_CONNECT = f"remote host {BAD_HOST}:"


def _failed_connects(app):
    """How many connects to the bad host failed. A failed connect writes no
    line into the pane (its badge shows it); the reason goes to the log."""
    return app.app_log().count(FAILED_CONNECT)


def _unreachable_remote_pane(app, name):
    # A host that never answers fails the folder check of `project create`.
    app.cli("project", "create", f"{BAD_HOST}:/tmp", "--name", name, "--select", "--skip-folder-check")
    pane = wait_for(lambda: app.panes(), timeout=30, message="the remote pane")[0]
    wait_for(
        lambda: _failed_connects(app) >= 1,
        timeout=60,
        message="the log line of the failed connect",
    )
    text = app.pane_text(pane=pane["id"], scrollback=True) or ""
    assert BAD_HOST not in text, "a failed connect writes no line into the pane"
    return pane


def test_pane_key_at_unconnected_remote_pane_fails_at_once(app):
    """`pane key` goes to the local server, which sends it to the host's
    server over the host's ssh master (design/011 §8). With no master, the
    verb fails at once with the host error, and the pane stays."""
    projects = app.cli_json("project", "list")["projects"]
    original = next(p for p in projects if p.get("active"))
    try:
        pane = _unreachable_remote_pane(app, "deadremotecli")
        started = time.monotonic()
        result = app.cli("pane", "key", "return", "--pane", pane["id"], check=False)
        assert result.returncode == 1, (result.returncode, result.stderr)
        assert f"The host {BAD_HOST} is not connected." in result.stderr, result.stderr
        assert time.monotonic() - started < 10
        assert pane["id"] in {p["id"] for p in app.panes()}
    finally:
        app.cli("project", "select", original["name"], check=False)


def test_unreachable_remote_pane_tries_again_on_project_select(app):
    """A remote pane that cannot connect stays, shows its badge, and tries
    again (#281, 0057, 0304). The project's selection is a trigger that a test
    can drive. The name does not resolve, so the try after the trigger fails
    again, in the same pane with the same session."""
    projects = app.cli_json("project", "list")["projects"]
    original = next(p for p in projects if p.get("active"))
    try:
        pane = _unreachable_remote_pane(app, "deadremote")
        before = _failed_connects(app)

        app.cli("project", "select", original["name"])
        app.cli("project", "select", "deadremote")

        wait_for(
            lambda: _failed_connects(app) > before,
            timeout=90,
            message="the second failed connect",
        )
        panes = {p["id"]: p for p in app.panes()}
        assert pane["id"] in panes
        assert panes[pane["id"]]["session"] == pane["session"]
    finally:
        app.cli("project", "select", original["name"], check=False)


def test_typing_at_unreachable_remote_pane_tries_again(app):
    """Typing in a pane that cannot connect starts a try at once: the pane
    stays, and the connect fails a second time. The text goes nowhere. This
    is a rule of the keyboard, so `pane type` (the surface's `sendText`)
    drives it: the CLI's `pane key` goes to the server (design/011 §8)."""
    projects = app.cli_json("project", "list")["projects"]
    original = next(p for p in projects if p.get("active"))
    try:
        pane = _unreachable_remote_pane(app, "deadremotekey")
        before = _failed_connects(app)

        app.pane_type("\n", pane["id"])

        wait_for(
            lambda: _failed_connects(app) > before,
            timeout=60,
            message="the failed connect after the key",
        )
        assert pane["id"] in {p["id"] for p in app.panes()}
    finally:
        app.cli("project", "select", original["name"], check=False)
