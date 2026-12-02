"""Read-only panes: `pane run` and `pane key` refuse a read-only pane with
`read_only`, and `pane inspect` reports the state.

The two verbs go to the session, not through the surface. The server asks the
app (`pane.surface`) before it types, and refuses every input to a read-only
pane, a keybind chord too: no surface sees the key, so no keybind runs
(design/011 §8).

The suite has no keyboard for the Read-Only Mode command, so the debug-only
`pane read-only` verb sends its `toggle_readonly` binding action instead.
libghostty reports the change asynchronously, so the test polls `pane
inspect`.
"""

import uuid

from _harness import wait_for


def _read_only(app, pane_id):
    return app.pane_inspect(pane=pane_id).get("readOnly") is True


def _toggle(app, pane_id, want):
    app.server_cli("pane", "read-only", "--pane", pane_id)
    wait_for(
        lambda: _read_only(app, pane_id) is want,
        message=f"the pane to be {'read-only' if want else 'writable'}",
    )


def _run(app, pane_id, text):
    """`pane run` without the harness's raise, to read the refusal."""
    return app.server_pane_run(text, pane_id, check=False)


def test_pane_run_and_key_refuse_a_read_only_pane(app, live_pane):
    pane_id = live_pane["id"]
    nonce = uuid.uuid4().hex[:8]
    assert not _read_only(app, pane_id)

    _toggle(app, pane_id, True)
    try:
        result = _run(app, pane_id, f"printf blocked-%s {nonce}")
        assert result.returncode == 1, result.stderr
        assert "read-only" in result.stderr

        # A key is refused too, and so is a chord that is a keybind of the
        # surface (`super+a=select_all` is a ghostty default): the session
        # encodes the chord, so no keybind runs.
        for chord in ("x", "cmd+a"):
            key = app.server_cli("pane", "key", chord, "--pane", pane_id, check=False)
            assert key.returncode == 1, key.stderr
            assert "read-only" in key.stderr
    finally:
        _toggle(app, pane_id, False)

    # Nothing of the refused text reached the shell, and the pane types again.
    app.pane_run(f"printf typed-%s {nonce}", pane=pane_id)
    wait_for(lambda: f"typed-{nonce}" in (app.pane_text(pane=pane_id) or ""), message="the marker")
    assert f"blocked-%s {nonce}" not in (app.pane_text(pane=pane_id, scrollback=True) or "")
