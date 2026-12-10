#!/usr/bin/env python3
"""zoom.py: encode a take for the What's New sheet, and follow its focus timeline.

    zoom.py <in.mov> <out.mp4> [--trim <start s> <end s>] [--crop w:h:x:y] [--focus <file>]
            [--scale <pixels in one point>]

The delivery format is fixed (design 012 section 4): H.264 MP4, 1120 px wide,
30 fps, CRF 28, no audio, faststart. A clip over 400 KB is an error: cut the
take shorter, never encode harder. The master is never changed.

--crop is the base frame, in pixels of the master. Without it the base frame
is the whole master. --focus is the focus timeline of the take (take_focus in
lib.sh): one JSON object on each line,

    {"t": 3.2, "rect": [x, y, w, h], "ease": 1.4}    or    {"t": 9.0, "rect": "full"}

t is in seconds from the start mark of the recorder (the time of the master),
rect is in points of the screen (--scale pixels of the master each, default
POINT; the desktop take gives the backing scale of its screen), and
"full" is the base frame. At t the view starts to move to the rect, and it
arrives after ease seconds. Without --focus, the clip shows the base frame for
its whole length. The ease is a cubic in-out on the zoom factor (ease_at).

A timeline that breaks a rule (EASE_MIN to EASE_MAX, HOLD_MIN, "full" at the
end) stops the encode: fix the timeline in the demo script.
"""
import argparse
import json
import math
import os
import subprocess
import sys
from typing import List, NamedTuple, Optional, Tuple

OUT_W = 1120
# 30, not 60: at 60 fps the takes of demo 5 were 415 to 482 KB (issue 0841).
FPS = 30
CRF = 28
BUDGET = 400 * 1024
POINT = 2  # pixels of the master in one point of the guest screen
ZOOM_MAX = 2.0
EASE_MIN, EASE_MAX, EASE_DEFAULT = 1.2, 1.8, 1.4
HOLD_MIN = 1.2


class TimelineError(Exception):
    pass


class Key(NamedTuple):
    t: float
    rect: Optional[Tuple[float, float, float, float]]  # points; None is "full"
    ease: float


class View(NamedTuple):
    x: float  # pixels of the base frame: the top-left corner and the width
    y: float
    w: float


class Base(NamedTuple):
    x: int  # pixels of the master
    y: int
    w: int
    h: int


def _number(value, what, line):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise TimelineError("line %d: %s is not a number: %r" % (line, what, value))
    return float(value)


def parse_timeline(lines) -> List[Key]:
    """Read the timeline, and check its own rules (not the ones of a clip)."""
    keys = []
    for n, text in enumerate(lines, 1):
        if not text.strip():
            continue
        try:
            item = json.loads(text)
        except ValueError as e:
            raise TimelineError("line %d: not JSON: %s" % (n, e))
        if not isinstance(item, dict) or "t" not in item or "rect" not in item:
            raise TimelineError("line %d: needs t and rect: %s" % (n, text.strip()))
        t = _number(item["t"], "t", n)
        ease = _number(item.get("ease", EASE_DEFAULT), "ease", n)
        rect = item["rect"]
        if rect == "full":
            rect = None
        elif isinstance(rect, list) and len(rect) == 4:
            rect = tuple(_number(v, "rect", n) for v in rect)
            if rect[2] <= 0 or rect[3] <= 0:
                raise TimelineError("line %d: rect has no area: %s" % (n, list(rect)))
        else:
            raise TimelineError('line %d: rect is not [x, y, w, h] or "full": %r' % (n, rect))
        if t < 0:
            raise TimelineError("line %d: t is before the start mark: %s" % (n, t))
        if not EASE_MIN <= ease <= EASE_MAX:
            raise TimelineError("line %d: ease %s is not from %s to %s s" % (n, ease, EASE_MIN, EASE_MAX))
        if keys:
            # A first "full" is no move: the view is the base frame already.
            moved = 0 if len(keys) == 1 and keys[0].rect is None else keys[-1].ease
            hold = t - (keys[-1].t + moved)
            if hold < HOLD_MIN - 1e-9:  # the times have milliseconds
                raise TimelineError("line %d: the view holds %.2f s before this move, less than %s s" % (n, hold, HOLD_MIN))
        keys.append(Key(t, rect, ease))
    if keys and keys[-1].rect is not None:
        raise TimelineError('the last focus is not "full": zoom out before the end')
    return keys


def fit(rect, base: Base, scale: float = POINT) -> View:
    """The view that shows rect (points of the screen), in pixels of the base frame.

    The view has the aspect of the base frame and its center is the center of
    rect, moved as little as possible to stay inside the base frame. It zooms
    at most ZOOM_MAX, and its width is never less than OUT_W, so the clip
    never upscales the master."""
    rx, ry, rw, rh = (v * scale for v in rect)
    rx -= base.x
    ry -= base.y
    if rx < 0 or ry < 0 or rx + rw > base.w or ry + rh > base.h:
        raise TimelineError("rect %s (points) is not inside the base frame" % list(rect))
    aspect = base.w / base.h
    w = max(rw, rh * aspect, base.w / ZOOM_MAX, OUT_W)
    w = min(w, base.w)
    h = w / aspect
    x = min(max(rx + rw / 2 - w / 2, 0), base.w - w)
    y = min(max(ry + rh / 2 - h / 2, 0), base.h - h)
    return View(x, y, w)


def full(base: Base) -> View:
    return View(0.0, 0.0, float(base.w))


def path(keys: List[Key], base: Base, scale: float = POINT) -> List[Tuple[float, float, View]]:
    """(t, ease, view) for each move. The first view is the base frame."""
    return [(k.t, k.ease, full(base) if k.rect is None else fit(k.rect, base, scale)) for k in keys]


def curve(u: float) -> float:
    """The part of a move done at u (0 to 1) of its time: a cubic in-out.

    The first and the last quarter of the time each do 6 % of the move. From
    40 % to 60 % of the time, the speed is 2.4 times the mean. A smoothstep
    does 16 % and 1.5 times, and does not read as an ease (issue 0841)."""
    return 4 * u ** 3 if u < 0.5 else 1 - 4 * (1 - u) ** 3


def curve_expr(u: str) -> str:
    """curve as an ffmpeg expression of u."""
    return "if(lt(%s,0.5),4*%s*%s*%s,1-4*(1-%s)*(1-%s)*(1-%s))" % ((u,) * 7)


def ease_at(a: View, b: View, u: float) -> View:
    """The view at u (0 to 1) of the move from a to b.

    The eye reads a zoom as a factor, not as a width. An ease on the width
    gives a zoom in with no ease out. So the curve is on the log of the width
    (r ** s). x and y are affine in the width. Then one point of the
    content stays at the same place in the clip, and the move is a zoom about
    that point. A move with no change of width is a pan with the same s."""
    s = curve(u)
    r = b.w / a.w
    p = s if abs(r - 1) < 1e-9 else (r ** s - 1) / (r - 1)
    return View(a.x + (b.x - a.x) * p, a.y + (b.y - a.y) * p, a.w * r ** s)


def view_at(moves, base: Base, t: float) -> View:
    """The view at t (seconds of the master): the model of the expressions."""
    view = full(base)
    for start, ease, to in moves:
        if t < start:
            break
        if t < start + ease:
            return ease_at(view, to, (t - start) / ease)
        view = to
    return view


def expression(moves, base: Base, field: int, offset: float) -> str:
    """An ffmpeg expression of one field of the view (0 x, 1 y, 2 w), in `it`
    (seconds of the clip). offset is the time of the master at the start of
    the clip. It is built from the last move back to the first: each move
    wraps what follows it."""
    T = "(it+%g)" % offset
    views = [full(base)] + [to for _, _, to in moves]
    expr = "%.4f" % views[-1][field]
    for i in range(len(moves) - 1, -1, -1):
        start, ease, to = moves[i]
        a, b = views[i], to
        u = "((%s-%g)/%g)" % (T, start, ease)
        s = "(%s)" % curve_expr(u)
        r = b.w / a.w
        if field == 2:
            during = "%.4f*pow(%.10f,%s)" % (a.w, r, s)
        else:
            p = s if abs(r - 1) < 1e-9 else "((pow(%.10f,%s)-1)/%.10f)" % (r, s, r - 1)
            during = "%.4f+%.4f*%s" % (a[field], b[field] - a[field], p)
        expr = "if(lt(%s,%g),%.4f,if(lt(%s,%g),%s,%s))" % (
            T, start, a[field], T, start + ease, during, expr)
    return expr


def out_height(base: Base) -> int:
    return int(round(base.h * OUT_W / base.w / 2)) * 2


def filters(base: Base, master: Tuple[int, int], trim, moves) -> str:
    # fps comes before trim: screencapture writes a frame only when the screen
    # changes, so the master can have no frame at the start of the trim.
    graph = ["fps=%d" % FPS]
    if trim:
        graph.append("trim=start=%g:end=%g,setpts=PTS-STARTPTS" % trim)
    if (base.w, base.h) != master:
        graph.append("crop=%d:%d:%d:%d" % (base.w, base.h, base.x, base.y))
    if not moves:
        graph.append("scale=%d:-2:flags=lanczos" % OUT_W)
        return ",".join(graph)
    # zoompan, not crop: crop evaluates w and h one time only. zoompan takes
    # the zoom, x and y of each frame as expressions of time.
    offset = trim[0] if trim else 0.0
    w = expression(moves, base, 2, offset)
    # yuv444p: zoompan rounds x and y down to the chroma grid, 2 px in 4:2:0.
    graph.append("format=yuv444p")
    graph.append("zoompan=z='%d/(%s)':x='%s':y='%s':d=1:s=%dx%d:fps=%d" % (
        base.w, w, expression(moves, base, 0, offset), expression(moves, base, 1, offset),
        OUT_W, out_height(base), FPS))
    return ",".join(graph)


def probe(path_in) -> Tuple[int, int, float]:
    run = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
         "stream=width,height:format=duration", "-of", "json", path_in],
        capture_output=True, text=True)
    if run.returncode != 0:
        raise TimelineError("ffprobe cannot read %s: %s" % (path_in, run.stderr.strip()))
    out = run.stdout
    info = json.loads(out)
    stream = info["streams"][0]
    return stream["width"], stream["height"], float(info["format"]["duration"])


def parse_crop(text, master) -> Base:
    try:
        w, h, x, y = (int(v) for v in text.split(":"))
    except ValueError:
        raise TimelineError("--crop is not w:h:x:y: %s" % text)
    if w <= 0 or h <= 0 or x < 0 or y < 0 or x + w > master[0] or y + h > master[1]:
        raise TimelineError("--crop %s is not inside the master (%dx%d)" % (text, *master))
    return Base(x, y, w, h)


def main(argv=None):
    p = argparse.ArgumentParser(description="Encode a take for the What's New sheet.")
    p.add_argument("input")
    p.add_argument("output")
    p.add_argument("--trim", nargs=2, type=float, metavar=("START", "END"))
    p.add_argument("--crop")
    p.add_argument("--focus")
    p.add_argument("--scale", type=float, default=POINT)
    args = p.parse_args(argv)
    try:
        mw, mh, duration = probe(args.input)
        base = parse_crop(args.crop, (mw, mh)) if args.crop else Base(0, 0, mw, mh)
        end = args.trim[1] if args.trim else duration
        moves = []
        if args.focus:
            with open(args.focus) as f:
                keys = parse_timeline(f)
            if keys and keys[-1].t + keys[-1].ease > end:
                raise TimelineError("the last zoom out ends at %.2f s, after the end of the clip (%.2f s)"
                                    % (keys[-1].t + keys[-1].ease, end))
            if not args.scale > 0:
                raise TimelineError("--scale is not more than 0: %s" % args.scale)
            moves = path(keys, base, args.scale)
    except TimelineError as e:
        sys.exit("zoom: %s" % e)
    graph = filters(base, (mw, mh), tuple(args.trim) if args.trim else None, moves)
    subprocess.run(
        ["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-i", args.input, "-vf", graph,
         "-c:v", "libx264", "-crf", str(CRF), "-preset", "slow", "-pix_fmt", "yuv420p",
         "-an", "-movflags", "+faststart", args.output], check=True)
    size = os.path.getsize(args.output)
    if size > BUDGET:
        os.remove(args.output)
        sys.exit("zoom: %s had %d KB, more than the budget of %d KB: cut the take shorter"
                 % (args.output, size // 1024, BUDGET // 1024))


if __name__ == "__main__":
    main()
