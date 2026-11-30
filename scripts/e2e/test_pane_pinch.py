"""The zoom of a pane's picture (design/012 §4), driven with no trackpad.

`pane pinch` is a Debug action that the server relays to the app (the Zig
CLI, `pane.pinch`). The zoom scales the picture only: the grid that the
terminal core has (`pane inspect`) and the size that the shell reads
(`tput cols` and `tput lines`) must not change. Reset goes back to 1x.
"""

import json
import uuid

from _harness import wait_for


def _pinch(app, session, spec):
    result = app.server_cli("pane", "pinch", spec, "--session", session, "--json")
    return json.loads(result.stdout)["zoom"]


def _grid(app, session):
    inspect = app.pane_inspect(session=session)
    return inspect["cols"], inspect["rows"]


def _tput(app, session):
    """`tput cols` and `tput lines` as the shell in the pane reads them now."""
    nonce = uuid.uuid4().hex[:12]
    app.pane_run(
        f'/bin/sh -c "printf tput-%s-%s-%s {nonce} $(tput cols) $(tput lines); echo"',
        session=session,
    )

    def read():
        for line in (app.pane_text(session=session, scrollback=True) or "").splitlines():
            if line.startswith(f"tput-{nonce}-"):
                cols, lines = line.removeprefix(f"tput-{nonce}-").split("-")[:2]
                return int(cols), int(lines)
        return None

    return wait_for(read, timeout=60, message="the tput line")


def test_pinch_zooms_the_picture_and_keeps_the_grid(app, live_pane):
    session = live_pane["session"]
    grid = _grid(app, session)
    size = _tput(app, session)

    zoom = _pinch(app, session, "2@40,30")
    assert zoom["scale"] == 2
    assert zoom["offset_x"] <= 0 and zoom["offset_y"] <= 0
    assert _grid(app, session) == grid
    assert _tput(app, session) == size

    # The cap is 3x.
    assert _pinch(app, session, "4@40,30")["scale"] == 3
    assert _grid(app, session) == grid

    reset = _pinch(app, session, "reset")
    assert reset == {"scale": 1, "offset_x": 0, "offset_y": 0}
    assert _grid(app, session) == grid
    assert _tput(app, session) == size


def test_pinch_refuses_a_bad_zoom(app, live_pane):
    result = app.server_cli("pane", "pinch", "0@1,1", "--session", live_pane["session"], check=False)
    assert result.returncode == 64
