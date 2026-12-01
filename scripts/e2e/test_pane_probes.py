"""The checks of the pane zoom that need no trackpad (design/012 §4).

`pane pinch`, `pane capture` and `pane hit` are Debug actions that the
server relays to the app (the Zig CLI). `pane capture` writes the frame of a
pane as a binary PPM. `pane hit` gives the word that libghostty finds under
a point, through the path of a mouse event.

- Sharpness: at 2x and at 3x, each glyph has the pixels of the same glyph
  at zoom times the font size, in cells of the same size, at the same place
  in its cell. Each zoomed cell is zoom times the cell at 1x, and the grid
  starts at zoom times its place at 1x. A layer scale or a soft picture
  fails this.
- Hit test: a point resolves to the cell that the picture draws under it,
  at 1x and at 2x.
"""

import json
import os
import uuid

import pytest
from _harness import wait_for

ESC = "\x1b"
# The font size of the config of the suite (`MactermConfig.defaults`).
FONT_SIZE = 16
# The zoom of the hit test.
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


def _capture(app, session, font_size=None, cell=None):
    path = os.path.join(app.home, f"frame-{uuid.uuid4().hex[:8]}.ppm")
    args = ["pane", "capture", path, "--session", session, "--json"]
    if font_size is not None:
        args += ["--font-size", str(font_size)]
    if cell is not None:
        args += ["--cell", f"{cell[0]}x{cell[1]}"]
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

# The descenders and the wide glyphs come first: a narrow pane drops the
# glyphs at the end of the line.
GLYPHS = "g j y @ W M & A B # 0 8".split()
# Two cell colors that alternate along the row of cells over the glyphs.
CELL_COLORS = [(200, 60, 60), (60, 60, 200)]


def _sharpness_pattern(cells):
    """Print a row of `cells` colored cells, a blank row, and the glyphs in
    every second cell. The colored row shows the edge of each cell."""
    row = "".join(
        f"{ESC}[48;2;{r};{g};{b}m "
        for r, g, b in (CELL_COLORS[c % 2] for c in range(cells))
    )
    return f"{row}{ESC}[0m\r\n\r\n" + " ".join(GLYPHS[: (cells + 1) // 2])


def _bands(rows, background, width):
    """The runs of rows that are not all background, top to bottom, as
    (top, bottom) with bottom inclusive."""
    blank = background * width
    bands, y = [], 0
    while y < len(rows):
        if rows[y] == blank:
            y += 1
            continue
        top = y
        while y + 1 < len(rows) and rows[y + 1] != blank:
            y += 1
        bands.append((top, y))
        y += 1
    return bands


def _cells(width, rows, band, background):
    """The left edge and the width of each colored cell of `band`."""
    row = rows[(band[0] + band[1]) // 2]
    edges, previous = [], background
    for x in range(width):
        pixel = row[x * 3 : x * 3 + 3]
        if pixel != previous:
            edges.append(x)
            previous = pixel
    # The last edge is where the background starts again.
    return [(left, right - left) for left, right in zip(edges, edges[1:])]


def _glyphs(width, rows, band, background):
    """Each glyph of `band`, left to right, as (left, top, crop): the crop is
    the row bytes of the glyph's own box."""
    top, bottom = band
    lines = rows[top : bottom + 1]
    ink = [
        any(line[x * 3 : x * 3 + 3] != background for line in lines)
        for x in range(width)
    ]
    glyphs, x = [], 0
    while x < width:
        if not ink[x]:
            x += 1
            continue
        start = x
        while x < width and ink[x]:
            x += 1
        crop = [line[start * 3 : x * 3] for line in lines]
        blank = background * (x - start)
        first = 0
        while crop and crop[0] == blank:
            crop.pop(0)
            first += 1
        while crop and crop[-1] == blank:
            crop.pop()
        glyphs.append((start, top + first, tuple(crop)))
    return glyphs


def _layout(width, rows, background):
    """(cells, cell_height, row_top, glyphs) of a frame of the sharpness
    pattern. `cells` is the left edge and the width of each colored cell.
    `row_top` is the top of the row of glyphs, two rows under the top of
    the colored row."""
    bands = _bands(rows, background, width)
    assert len(bands) >= 2, f"the frame has {len(bands)} bands of ink, not 2"
    cells = _cells(width, rows, bands[0], background)
    cell_height = bands[0][1] - bands[0][0] + 1
    row_top = bands[0][0] + 2 * cell_height
    return cells, cell_height, row_top, _glyphs(width, rows, bands[1], background)


def _different_pixels(a, b):
    return sum(
        1
        for line_a, line_b in zip(a, b, strict=True)
        for x in range(0, len(line_a), 3)
        if max(abs(line_a[x + i] - line_b[x + i]) for i in range(3)) > 24
    )


@pytest.mark.parametrize("zoom", [2, 3])
def test_a_zoomed_picture_is_as_sharp_as_the_font_at_that_size(app, live_pane, zoom):
    session = live_pane["session"]
    inspect = app.pane_inspect(session=session)
    # The pattern must fit in the part of the pane that the zoom shows.
    assert inspect["rows"] // zoom >= 4, f"the pane is too short for {zoom}x"
    cells = min(2 * len(GLYPHS) - 1, inspect["cols"] // zoom - 2)
    # The number of cells is odd, so that the last cell has a glyph.
    if cells % 2 == 0:
        cells -= 1
    count = (cells + 1) // 2
    assert count >= 5, f"the pane is too narrow for {zoom}x"
    _show(app, live_pane["id"], _sharpness_pattern(cells))

    # The pane draws at the font size of the config. The zoomed picture
    # draws the font at that size times the zoom, in cells of zoom times the
    # cell at 1x. libghostty centers each glyph in its cell. The reference
    # therefore draws the font at the same size in cells of the same size.
    # Each glyph must then have the same pixels at the same place.
    width, _, plain, _ = _capture(app, session)
    _, _, at_config_size, _ = _capture(app, session, font_size=FONT_SIZE)
    assert plain == at_config_size, f"the font size of the pane is not {FONT_SIZE}"
    background = _background(plain)
    base_cells, base_height, base_top, _ = _layout(width, plain, background)

    _pinch(app, session, f"{zoom}@0,0")
    try:
        width, _, zoomed, _ = _capture(app, session)
    finally:
        _pinch(app, session, "reset")
    base_width = base_cells[0][1]
    zoomed_cell = (zoom * base_width, zoom * base_height)
    ref_width, _, reference, _ = _capture(
        app, session, font_size=FONT_SIZE * zoom, cell=zoomed_cell
    )

    got_cells, got_height, got_top, got = _layout(width, zoomed, background)
    want_cells, want_height, want_top, want = _layout(ref_width, reference, background)
    reference_size = f"font size {FONT_SIZE * zoom}"
    assert len(got_cells) == cells, f"{len(got_cells)} cells at {zoom}x, not {cells}"
    assert len(want_cells) == cells, f"{len(want_cells)} cells at {reference_size}"
    assert len(got) == count, (
        f"the picture at {zoom}x has {len(got)} glyphs, not {count}"
    )
    assert len(want) == count, f"found {len(want)} glyphs at {reference_size}"

    # The zoomed grid has whole-pixel cells: zoom times the cell at 1x.
    assert {w for _, w in got_cells} == {zoom * base_width}, (
        f"the cell widths at {zoom}x are {sorted({w for _, w in got_cells})}, "
        f"not {zoom} x {base_width}"
    )
    assert got_height == zoom * base_height, (
        f"the cell height at {zoom}x is {got_height}, not {zoom} x {base_height}"
    )
    # The zoom is about the top-left corner of the pane, so the grid starts
    # at zoom times its place at 1x. libghostty puts the first cell on a
    # whole pixel.
    first = (got_cells[0][0], got_top - 2 * got_height)
    want_first = (zoom * base_cells[0][0], zoom * (base_top - 2 * base_height))
    assert all(abs(a - b) <= 1 for a, b in zip(first, want_first, strict=True)), (
        f"the first cell at {zoom}x is at {first}, not at {want_first}"
    )

    assert ({w for _, w in want_cells}, want_height) == (
        {zoomed_cell[0]},
        zoomed_cell[1],
    ), f"the cells at {reference_size} are not {zoomed_cell[0]}x{zoomed_cell[1]}"

    for i, (char, (x_a, y_a, a), (x_b, y_b, b)) in enumerate(
        zip(GLYPHS, got, want, strict=False)
    ):
        place_a = (x_a - got_cells[2 * i][0], y_a - got_top)
        place_b = (x_b - want_cells[2 * i][0], y_b - want_top)
        assert place_a == place_b, (
            f"{char!r}: the offset in its cell is {place_a} at {zoom}x "
            f"and {place_b} at {reference_size}"
        )
        size_a = (len(a[0]) // 3, len(a))
        size_b = (len(b[0]) // 3, len(b))
        assert size_a == size_b, (
            f"{char!r}: {size_a} pixels at {zoom}x, {size_b} at {reference_size}"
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
