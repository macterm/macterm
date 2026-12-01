"""The checks of the pane zoom that need no trackpad (design/012 §4).

`pane pinch`, `pane capture` and `pane hit` are Debug actions that the
server relays to the app (the Zig CLI). `pane capture` writes the frame of a
pane as a binary PPM. `pane hit` gives the word that libghostty finds under
a point, through the path of a mouse event.

- Sharpness: each glyph of a picture at 2x has the pixels of the same glyph
  at twice the font size. A layer scale or a soft picture fails this.
- Hit test: a point resolves to the cell that the picture draws under it,
  at 1x and at 2x.
"""

import json
import os
import uuid

from _harness import wait_for

ESC = "\x1b"
# The font size of the config of the suite (`MactermConfig.defaults`).
FONT_SIZE = 16
ZOOM = 2


def _read_ppm(path):
    """(width, height, rows): rows[y] is the RGB bytes of row y."""
    with open(path, "rb") as f:
        data = f.read()
    magic, size, maxval, pixels = data.split(b"\n", 3)
    assert magic == b"P6" and maxval == b"255", path
    width, height = (int(v) for v in size.split())
    stride = width * 3
    return width, height, [pixels[y * stride : (y + 1) * stride] for y in range(height)]


def _capture(app, session, font_size=None):
    path = os.path.join(app.home, f"frame-{uuid.uuid4().hex[:8]}.ppm")
    args = ["pane", "capture", path, "--session", session, "--json"]
    if font_size is not None:
        args += ["--font-size", str(font_size)]
    scale = json.loads(app.server_cli(*args).stdout)["capture"]["scale"]
    return (*_read_ppm(path), scale)


def _pinch(app, session, spec):
    app.server_cli("pane", "pinch", spec, "--session", session)


def _show(app, pane, text):
    """Clear the pane, hide the cursor and print `text`, then hold: `sleep`
    draws nothing more, also when the pane changes its size."""
    name = uuid.uuid4().hex[:8]
    path = os.path.join(app.home, f"pattern-{name}.txt")
    flag = os.path.join(app.home, f"shown-{name}")
    with open(path, "w") as f:
        f.write(f"{ESC}[2J{ESC}[H{ESC}[?25l{text}")
    app.pane_run(f'/bin/sh -c "clear; cat {path}; touch {flag}; sleep 600"', pane=pane)
    wait_for(
        lambda: os.path.exists(flag), timeout=60, message="the pattern on the screen"
    )


def _background(rows):
    """The color that most of the frame has."""
    counts = {}
    for row in rows[:: max(len(rows) // 40, 1)]:
        for x in range(0, len(row), 3 * 7):
            pixel = row[x : x + 3]
            counts[pixel] = counts.get(pixel, 0) + 1
    return max(counts, key=counts.get)


# ── Sharpness ───────────────────────────────────────────────────────────────

GLYPHS = "A B W M g j y @ # 0 8 &"


def _glyphs(width, rows, background):
    """The ink of each glyph of the first text line, left to right, as a
    tuple of row bytes cropped to the glyph's own box."""
    ink_rows = [y for y, row in enumerate(rows) if row != background * width]
    assert ink_rows, "the frame has no text"
    # The text is one line, so the ink rows are one run.
    top = ink_rows[0]
    bottom = top
    while bottom + 1 < len(rows) and rows[bottom + 1] != background * width:
        bottom += 1
    band = rows[top : bottom + 1]
    columns = [
        any(row[x * 3 : x * 3 + 3] != background for row in band) for x in range(width)
    ]
    glyphs = []
    x = 0
    while x < width:
        if not columns[x]:
            x += 1
            continue
        start = x
        while x < width and columns[x]:
            x += 1
        lines = [row[start * 3 : x * 3] for row in band]
        blank = background * (x - start)
        while lines and lines[0] == blank:
            lines.pop(0)
        while lines and lines[-1] == blank:
            lines.pop()
        glyphs.append(tuple(lines))
    return glyphs


def _different_pixels(a, b):
    return sum(
        1
        for line_a, line_b in zip(a, b, strict=True)
        for x in range(0, len(line_a), 3)
        if max(abs(line_a[x + i] - line_b[x + i]) for i in range(3)) > 24
    )


def test_a_zoomed_picture_is_as_sharp_as_the_font_at_that_size(app, live_pane):
    session = live_pane["session"]
    _show(app, live_pane["id"], GLYPHS)

    # The pane draws at the font size of the config, so the reference is
    # that size times the zoom.
    _, _, plain, _ = _capture(app, session)
    _, _, at_config_size, _ = _capture(app, session, font_size=FONT_SIZE)
    assert plain == at_config_size, f"the font size of the pane is not {FONT_SIZE}"

    _pinch(app, session, f"{ZOOM}@0,0")
    try:
        width, _, zoomed, _ = _capture(app, session)
    finally:
        _pinch(app, session, "reset")
    ref_width, _, reference, _ = _capture(app, session, font_size=FONT_SIZE * ZOOM)

    background = _background(reference)
    got = _glyphs(width, zoomed, background)
    want = _glyphs(ref_width, reference, background)
    assert len(want) == len(GLYPHS.split()), (
        f"found {len(want)} glyphs at font size {FONT_SIZE * ZOOM}"
    )
    assert len(got) == len(want), (
        f"the picture at {ZOOM}x has {len(got)} glyphs, not {len(want)}"
    )
    for char, a, b in zip(GLYPHS.split(), got, want, strict=True):
        size_a = (len(a[0]) // 3, len(a))
        size_b = (len(b[0]) // 3, len(b))
        assert size_a == size_b, (
            f"{char!r}: {size_a} pixels at {ZOOM}x, {size_b} at font size {FONT_SIZE * ZOOM}"
        )
        different = _different_pixels(a, b)
        assert different <= size_b[0] * size_b[1] * 0.02, (
            f"{char!r}: {different} pixels are not the same"
        )


# ── Hit test ────────────────────────────────────────────────────────────────

LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
HIT_ROWS = 4
HIT_COLUMNS = 26
# Four colors that a channel threshold tells apart after color conversion.
COLORS = [(210, 40, 40), (40, 210, 40), (40, 40, 210), (210, 210, 40)]
CLASSES = [tuple(v > 120 for v in color) for color in COLORS]


def _color_index(column, row):
    """The color of a letter cell. A neighbor of a cell in any direction
    has another color, so a hit one cell off shows."""
    return (column // 2 + 2 * row) % len(COLORS)


def _hit_pattern():
    """Rows of one-letter words, each on its own color, with a cell of the
    default background between them. The letters are invisible (SGR 8), so
    a cell has one color all over. Each letter is in one cell only."""
    lines = []
    for row in range(HIT_ROWS):
        line = ""
        for column in range(HIT_COLUMNS):
            if column % 2:
                line += " "
                continue
            r, g, b = COLORS[_color_index(column, row)]
            letter = LETTERS[row * (HIT_COLUMNS // 2) + column // 2]
            line += f"{ESC}[48;2;{r};{g};{b}m{ESC}[8m{letter}{ESC}[0m"
        lines.append(line)
    return "\r\n".join(lines)


def _class_at(rows, x, y):
    """The color index at a pixel when the 5x5 pixels around it have it,
    else None (the default background, or the edge of a cell)."""
    found = None
    for dy in range(-2, 3):
        for dx in range(-2, 3):
            pixel = rows[y + dy][(x + dx) * 3 : (x + dx) * 3 + 3]
            if len(pixel) < 3:
                return None
            key = tuple(v > 120 for v in pixel)
            if key not in CLASSES or found not in (None, key):
                return None
            found = key
    return CLASSES.index(found)


def _colored_box(width, height, rows):
    xs, ys = [], []
    for y in range(0, height, 2):
        for x in range(0, width, 2):
            if tuple(v > 120 for v in rows[y][x * 3 : x * 3 + 3]) in CLASSES:
                xs.append(x)
                ys.append(y)
    assert xs, "the frame has no colored cell"
    return min(xs), min(ys), max(xs), max(ys)


def _check_hits(app, session, zoom):
    width, height, rows, scale = _capture(app, session)
    left, top, right, bottom = _colored_box(width, height, rows)
    checked, wrong = 0, []
    steps_x, steps_y = 23, 9
    for i in range(steps_x):
        for j in range(steps_y):
            x = 2 + int(left + (right - left - 4) * (i + 0.37) / steps_x)
            y = 2 + int(top + (bottom - top - 4) * (j + 0.41) / steps_y)
            drawn = _class_at(rows, x, y)
            if drawn is None:
                continue
            checked += 1
            point = f"{x / scale:.2f},{y / scale:.2f}"
            result = app.server_cli(
                "pane", "hit", point, "--session", session, check=False
            )
            word = result.stdout.split(" at ", 1)[0] if result.returncode == 0 else ""
            index = LETTERS.find(word) if len(word) == 1 else -1
            if index < 0:
                wrong.append(
                    f"{point}: {result.stdout.strip() or result.stderr.strip()}"
                )
                continue
            row, column = divmod(index, HIT_COLUMNS // 2)
            if _color_index(column * 2, row) != drawn:
                wrong.append(
                    f"{point}: the cell of {word!r} is not the cell under the point"
                )
    assert checked >= 20, f"only {checked} points at {zoom}x are inside a cell"
    assert not wrong, f"at {zoom}x: " + "; ".join(wrong)
    return left / scale, top / scale


def test_a_point_resolves_to_the_cell_drawn_under_it(app, live_pane):
    session = live_pane["session"]
    _show(app, live_pane["id"], _hit_pattern())

    left, top = _check_hits(app, session, 1)
    _pinch(app, session, f"{ZOOM}@{left:.2f},{top:.2f}")
    try:
        _check_hits(app, session, ZOOM)
    finally:
        _pinch(app, session, "reset")
