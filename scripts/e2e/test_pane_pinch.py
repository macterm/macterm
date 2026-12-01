"""The zoom of a pane's picture (design/012 §4), driven with no trackpad.

`pane pinch` is a Debug action that the server relays to the app (the Zig
CLI, `pane.pinch`). The zoom scales the picture only: the grid that the
terminal core has (`pane inspect`) and the size that the shell reads
(`tput cols` and `tput lines`) must not change. Reset goes back to 1x.
"""

import json
import re
import uuid

from _harness import wait_for


def _pinch(app, session, spec):
    result = app.server_cli("pane", "pinch", spec, "--session", session, "--json")
    return json.loads(result.stdout)["zoom"]


def _grid(app, session):
    inspect = app.pane_inspect(session=session)
    return inspect["cols"], inspect["rows"]


def _tput(app, pane):
    """`tput cols` and `tput lines` as the shell in the pane reads them now."""
    nonce = uuid.uuid4().hex[:12]
    app.pane_run(
        f'/bin/sh -c "printf tput-%s-%s-%s {nonce} $(tput cols) $(tput lines); echo"',
        pane=pane,
    )

    pattern = re.compile(rf"^tput-{nonce}-(\d+)-(\d+)", re.MULTILINE)

    def read():
        found = pattern.search(app.pane_text(pane=pane, scrollback=True) or "")
        return (int(found[1]), int(found[2])) if found else None

    return wait_for(read, timeout=60, message="the tput line")


def test_pinch_zooms_the_picture_and_keeps_the_grid(app, live_pane):
    session = live_pane["session"]
    grid = _grid(app, session)
    size = _tput(app, live_pane["id"])

    zoom = _pinch(app, session, "2@40,30")
    # The point 40,30 stays in place: 2 * 40 + offset_x == 40.
    assert zoom == {"scale": 2, "offset_x": -40, "offset_y": -30}
    assert _grid(app, session) == grid
    assert _tput(app, live_pane["id"]) == size

    # The cap is 3x.
    assert _pinch(app, session, "4@40,30")["scale"] == 3
    assert _grid(app, session) == grid

    reset = _pinch(app, session, "reset")
    assert reset == {"scale": 1, "offset_x": 0, "offset_y": 0}
    assert _grid(app, session) == grid
    assert _tput(app, live_pane["id"]) == size


def test_pinch_refuses_a_bad_zoom(app, live_pane):
    result = app.server_cli(
        "pane", "pinch", "0@1,1", "--session", live_pane["session"], check=False
    )
    assert result.returncode == 64
