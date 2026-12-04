"""A precise scroll of a pane, driven with no trackpad.

`pane scroll` is a Debug action that the server relays to the app (the Zig
CLI, `pane.scroll`). It sends one precise (pixel) scroll event through the
view's own wheel path, so a delta smaller than a row leaves a sub-row
remainder and moves no row, and a larger delta moves the viewport into the
scrollback. No model and no Accessibility grant is needed.
"""

import json
import uuid

from _harness import wait_for

SEQ_LINES = 300


def _scroll(app, session, pixels=None):
    args = ["pane", "scroll", "--session", session, "--json"]
    if pixels is not None:
        # One word: a separate negative value reads as an option.
        args.insert(2, f"--pixels={pixels}")
    return json.loads(app.cli(*args).stdout)["scroll"]


def _fill_scrollback(app, pane):
    """Print more lines than the screen has rows, and wait for the last."""
    nonce = uuid.uuid4().hex[:8]
    app.pane_run(f'/bin/sh -c "seq 1 {SEQ_LINES}; echo done-{nonce}"', pane=pane["id"])
    wait_for(
        lambda: f"done-{nonce}" in (app.pane_text(pane=pane["id"]) or ""),
        timeout=60,
        message="the end of the seq output",
    )


def _settled_scrollbar(app, session):
    """The scrollbar report after all of the `seq` output reached the surface.

    `pane dump` reads the server's copy of the screen, and the app's surface
    gets the same output later. So when `done-<nonce>` is in the dump, the
    surface can still be parsing it, and its scrollbar report grows. Wait for
    a report at the bottom, with at least the 300 `seq` rows and the `done`
    row, whose rows did not change since the previous read."""
    previous = None

    def settled():
        nonlocal previous
        s = _scroll(app, session)
        total, visible, offset = s.get("total"), s.get("visible"), s.get("offset")
        rows = (total, visible, offset)
        same = rows == previous
        previous = rows
        if not total or total < SEQ_LINES + 1 or offset != total - visible:
            return None
        return same and s

    return wait_for(settled, timeout=30, message="a settled scrollbar report at the bottom")


def test_a_precise_scroll_keeps_a_sub_row_remainder_and_moves_rows(app, live_pane):
    session = live_pane["session"]
    _fill_scrollback(app, live_pane)

    start = _settled_scrollbar(app, session)
    cell = start["cell_height"]
    assert cell > 0

    # A delta well under a row: a remainder, and no row moves.
    small = _scroll(app, session, pixels=1)
    assert small["sub_row"] != start["sub_row"]
    assert abs(small["sub_row"]) < cell
    assert small["offset"] == start["offset"]

    # A delta of many rows scrolls back into the scrollback.
    back = _scroll(app, session, pixels=20 * cell)
    assert abs(back["sub_row"]) < cell
    moved = wait_for(
        lambda: (s := _scroll(app, session))["offset"] is not None and s["offset"] < start["offset"] and s,
        timeout=10,
        message="the viewport moved up",
    )
    assert moved["total"] == start["total"]

    # The same delta down goes back to the bottom.
    _scroll(app, session, pixels=-40 * cell)
    wait_for(
        lambda: _scroll(app, session)["offset"] == start["offset"],
        timeout=10,
        message="the viewport back at the bottom",
    )


def test_a_bad_delta_is_a_usage_error(app, live_pane):
    result = app.cli("pane", "scroll", "--pixels", "up", "--session", live_pane["session"], check=False)
    assert result.returncode == 64
