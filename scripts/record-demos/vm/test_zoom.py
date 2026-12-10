"""Tests of zoom.py and of the focus part of lib.sh:

    python3 -m unittest discover -s scripts/record-demos/vm

ParseTests, FitTests and PathTests need nothing, and LibTests needs bash and
perl. SyntheticTests needs ffmpeg and ffprobe, and no VM. It draws two boxes
at known places on a master of 2880x1800, encodes it with a focus timeline,
and finds the boxes in each frame of the clip. From the place and the size of
a box, it gets the view of the frame, and compares it with the model
(zoom.view_at).
"""
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

import zoom

FULL_MASTER = zoom.Base(0, 0, 2880, 1800)

# What the eye reads as an ease (issue 0841), in the part of a move done
# (the log of the zoom, or the place of a pan) at a part of its time: the
# first and the last quarter of the time each do less than QUARTER_MAX of the
# move, and the speed at the middle (from 40 % to 60 % of the time) is at
# least MIDDLE_SPEED_MIN times the mean speed.
QUARTER_MAX = 0.08
MIDDLE_SPEED_MIN = 2.0


def smoothstep(u):
    """The curve of issue 0839, which Ethan did not see as an ease."""
    return u * u * (3 - 2 * u)


def ease_faults(done):
    """The rules of an ease that done (a function of the part of the time,
    0 to 1) breaks."""
    faults = []
    if done(0.25) >= QUARTER_MAX:
        faults.append("the first quarter does %.1f %%" % (100 * done(0.25)))
    if 1 - done(0.75) >= QUARTER_MAX:
        faults.append("the last quarter does %.1f %%" % (100 * (1 - done(0.75))))
    middle = (done(0.6) - done(0.4)) / 0.2
    if middle < MIDDLE_SPEED_MIN:
        faults.append("the speed at the middle is %.2f times the mean" % middle)
    return faults


def measured(us, dones):
    """done as a function of u, from the frames: linear between two frames."""
    def done(u):
        for (u0, d0), (u1, d1) in zip(zip(us, dones), zip(us[1:], dones[1:])):
            if u0 <= u <= u1:
                return d0 + (d1 - d0) * (u - u0) / (u1 - u0)
        raise ValueError("no frame near u=%s" % u)
    return done


def keys(*items):
    return zoom.parse_timeline(json.dumps(i) for i in items)


def evaluate(expr, it):
    """Evaluate an expression of zoom.expression with the meaning that ffmpeg gives it."""
    py = re.sub(r"\bif\(", "IF(", expr)
    py = re.sub(r"\blt\(", "LT(", py)
    # IF evaluates both of its branches, so pow also sees times outside a move.
    def pow_(a, b):
        try:
            return a ** b
        except OverflowError:
            return float("inf")
    return eval(py, {"IF": lambda c, a, b: a if c else b, "LT": lambda a, b: a < b, "pow": pow_, "it": it})


class ParseTests(unittest.TestCase):
    def test_reads_rects_full_and_the_default_ease(self):
        got = keys({"t": 0, "rect": "full"}, {"t": 2.2, "rect": [10, 20, 300, 200], "ease": 1.2},
                   {"t": 4.6, "rect": "full"})
        self.assertEqual(got, [zoom.Key(0, None, 1.4), zoom.Key(2.2, (10, 20, 300, 200), 1.2),
                               zoom.Key(4.6, None, 1.4)])

    def test_skips_blank_lines(self):
        self.assertEqual(zoom.parse_timeline(["\n", '{"t": 1, "rect": "full"}\n']), [zoom.Key(1, None, 1.4)])

    def assertRejects(self, text, *items):
        with self.assertRaises(zoom.TimelineError) as e:
            keys(*items)
        self.assertIn(text, str(e.exception))

    def test_a_hold_shorter_than_the_minimum_is_an_error(self):
        # The move to the rect ends at 2.4 s; the next starts 1.1 s later.
        self.assertRejects("holds 1.10 s", {"t": 1, "rect": [0, 0, 400, 300]}, {"t": 3.5, "rect": "full"})

    def test_a_hold_of_the_minimum_passes(self):
        keys({"t": 1, "rect": [0, 0, 400, 300]}, {"t": 3.6, "rect": "full"})

    def test_a_first_full_is_no_move(self):
        keys({"t": 1, "rect": "full"}, {"t": 2.2, "rect": [0, 0, 400, 300]}, {"t": 4.8, "rect": "full"})
        # A "full" that is not the first key is a move.
        self.assertRejects("holds 1.00 s", {"t": 1, "rect": [0, 0, 400, 300]}, {"t": 3.6, "rect": "full"},
                           {"t": 6.0, "rect": [0, 0, 400, 300]}, {"t": 8.6, "rect": "full"})

    def test_an_ease_out_of_range_is_an_error(self):
        self.assertRejects("ease 1.0", {"t": 1, "rect": "full", "ease": 1.0})
        self.assertRejects("ease 1.9", {"t": 1, "rect": "full", "ease": 1.9})

    def test_the_last_focus_must_be_full(self):
        self.assertRejects('not "full"', {"t": 1, "rect": [0, 0, 400, 300]})

    def test_bad_lines_are_errors(self):
        with self.assertRaisesRegex(zoom.TimelineError, "not JSON"):
            zoom.parse_timeline(["{"])
        self.assertRejects("needs t and rect", {"t": 1})
        self.assertRejects("rect is not", {"t": 1, "rect": [1, 2, 3]})
        self.assertRejects("no area", {"t": 1, "rect": [1, 2, 0, 3]})
        self.assertRejects("t is not a number", {"t": "1", "rect": "full"})
        self.assertRejects("before the start mark", {"t": -0.1, "rect": "full"})
        with self.assertRaisesRegex(zoom.TimelineError, "t is not a number"):
            zoom.parse_timeline(['{"t": NaN, "rect": "full"}'])


class FitTests(unittest.TestCase):
    def test_a_small_rect_zooms_at_most_two_times(self):
        view = zoom.fit((700, 400, 40, 20), FULL_MASTER)
        self.assertEqual(view.w, 1440)  # 2880 / 2: at least 1440x900 pixels of the master
        self.assertEqual((view.x + view.w / 2, view.y + view.w / 1.6 / 2), (1440, 820))

    def test_a_wide_rect_sets_the_width_and_keeps_the_aspect(self):
        view = zoom.fit((100, 300, 1000, 100), FULL_MASTER)
        self.assertEqual(view.w, 2000)
        self.assertEqual(view.y + 2000 / 1.6 / 2, 700)  # the center of the rect

    def test_a_tall_rect_sets_the_height(self):
        view = zoom.fit((100, 100, 100, 700), FULL_MASTER)
        self.assertEqual(view.w, 1400 * 1.6)

    def test_the_view_moves_inside_the_frame(self):
        view = zoom.fit((0, 0, 10, 10), FULL_MASTER)
        self.assertEqual((view.x, view.y), (0, 0))
        view = zoom.fit((1430, 890, 10, 10), FULL_MASTER)
        self.assertEqual((view.x + view.w, view.y + view.w / 1.6), (2880, 1800))

    def test_a_crop_is_the_frame(self):
        base = zoom.Base(238, 56, 2404, 1584)
        view = zoom.fit((130, 150, 200, 300), base)
        self.assertEqual((view.x, view.w), (0, 1202))
        with self.assertRaises(zoom.TimelineError):
            zoom.fit((100, 150, 200, 300), base)  # starts left of the crop

    def test_the_scale_of_a_screen(self):
        # A screen at scale 1: one point is one pixel of the master.
        base = zoom.Base(0, 0, 2240, 1400)
        self.assertEqual(zoom.fit((500, 300, 600, 300), base, scale=1), zoom.View(240, 100, 1120))
        # The same place at scale 2 has half the points.
        self.assertEqual(zoom.fit((250, 150, 300, 150), base, scale=2), zoom.View(240, 100, 1120))

    def test_a_scale_must_be_more_than_zero(self):
        for scale in ("0", "-2"):
            run = subprocess.run([sys.executable, zoom.__file__, "in.mov", "out.mp4", "--scale", scale],
                                 capture_output=True, text=True)
            self.assertNotEqual(run.returncode, 0, scale)
            self.assertIn("scale", run.stderr, scale)

    def test_never_upscales_a_small_frame(self):
        view = zoom.fit((0, 0, 10, 10), zoom.Base(0, 0, 1600, 1000))
        self.assertEqual(view.w, zoom.OUT_W)


class PathTests(unittest.TestCase):
    def setUp(self):
        self.moves = zoom.path(keys({"t": 2, "rect": [700, 400, 40, 20], "ease": 1.2},
                                    {"t": 5, "rect": "full", "ease": 1.4}), FULL_MASTER)
        self.zoomed = self.moves[0][2]

    def test_holds_before_between_and_after_the_moves(self):
        for t in (0, 1.99):
            self.assertEqual(zoom.view_at(self.moves, FULL_MASTER, t), zoom.full(FULL_MASTER))
        for t in (3.2, 4, 4.99):
            self.assertEqual(zoom.view_at(self.moves, FULL_MASTER, t), self.zoomed)
        self.assertEqual(zoom.view_at(self.moves, FULL_MASTER, 6.4), zoom.full(FULL_MASTER))

    def test_eases_the_zoom_factor_with_a_cubic(self):
        w = lambda t: zoom.view_at(self.moves, FULL_MASTER, t).w
        # The zoom goes from 1x to 2x: half way is 2 ** 0.5, not a width of 2160.
        self.assertAlmostEqual(w(2.6), 2880 / 2 ** 0.5)
        # A quarter into the ease, the zoom did 6.25 % of its log.
        self.assertAlmostEqual(w(2.3), 2880 / 2 ** 0.0625)

    def test_the_curve_reads_as_an_ease(self):
        self.assertEqual(ease_faults(zoom.curve), [])
        self.assertEqual((zoom.curve(0), zoom.curve(0.5), zoom.curve(1)), (0, 0.5, 1))
        for u in (0.1, 0.3, 0.5, 0.7, 0.95):
            self.assertAlmostEqual(evaluate(zoom.curve_expr("it"), u), zoom.curve(u))

    def test_the_curve_of_0839_does_not_read_as_an_ease(self):
        self.assertEqual(len(ease_faults(smoothstep)), 3)

    def test_a_zoom_keeps_one_point_in_place(self):
        a, b = zoom.full(FULL_MASTER), self.zoomed
        f = (b.x - a.x) / (a.w - b.w)  # the place, in widths of the view, that both views show the same
        for u in (0.1, 0.3, 0.5, 0.8):
            v = zoom.ease_at(a, b, u)
            self.assertAlmostEqual(v.x + f * v.w, a.x + f * a.w, places=6)

    def test_a_pan_eases_with_the_same_curve(self):
        a, b = zoom.View(0, 0, 1440), zoom.View(1000, 200, 1440)
        self.assertEqual(zoom.ease_at(a, b, 0.25), zoom.View(62.5, 12.5, 1440))

    def test_the_expression_is_the_model(self):
        for offset in (0, 1.5):
            exprs = [zoom.expression(self.moves, FULL_MASTER, f, offset) for f in range(3)]
            for i in range(0, 80):
                it = i / 10
                want = zoom.view_at(self.moves, FULL_MASTER, it + offset)
                got = [evaluate(e, it) for e in exprs]
                for g, v in zip(got, want):
                    self.assertAlmostEqual(g, v, places=2, msg="it=%s offset=%s" % (it, offset))

    def test_no_focus_is_a_plain_scale(self):
        graph = zoom.filters(FULL_MASTER, (2880, 1800), (1, 4), [])
        self.assertEqual(graph, "fps=30,trim=start=1:end=4,setpts=PTS-STARTPTS,scale=1120:-2:flags=lanczos")

    def test_a_focus_is_a_zoompan_of_the_delivery_size(self):
        base = zoom.Base(238, 56, 2404, 1584)
        graph = zoom.filters(base, (2880, 1800), None, zoom.path(keys({"t": 1, "rect": "full"}), base))
        self.assertTrue(graph.startswith("fps=30,crop=2404:1584:238:56,format=yuv444p,zoompan=z='2404/("))
        self.assertTrue(graph.endswith(":d=1:s=1120x738:fps=30"))


ON = bytes.maketrans(bytes(range(256)), bytes(1 if v > 148 else 0 for v in range(256)))


def box(frame, channel, height):
    """The box of one color channel in a frame of the clip: x0, y0, x1, y1 (inclusive)."""
    plane = frame[channel::3].translate(ON)
    rows = [y for y in range(height) if 1 in plane[y * zoom.OUT_W:(y + 1) * zoom.OUT_W]]
    cols = [plane.find(1, y * zoom.OUT_W, (y + 1) * zoom.OUT_W) - y * zoom.OUT_W for y in rows]
    ends = [plane.rfind(1, y * zoom.OUT_W, (y + 1) * zoom.OUT_W) - y * zoom.OUT_W for y in rows]
    return min(cols), rows[0], max(ends), rows[-1]


def box_view(frame, channel, rect, base, height):
    """The view of a frame, from a box at rect (points of the master)."""
    x0, y0, x1, y1 = box(frame, channel, height)
    bx, by, bw, bh = (v * zoom.POINT for v in rect)
    # Pixels of the clip for one pixel of the master. The error of an edge
    # of a box is one pixel, so the error of k is about 0.5 %.
    k = ((x1 - x0 + 1) / bw + (y1 - y0 + 1) / bh) / 2
    return k, zoom.View(bx - base.x - x0 / k, by - base.y - y0 / k, zoom.OUT_W / k)


def clip_frames(clip, height):
    raw = subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", clip, "-f", "rawvideo",
                          "-pix_fmt", "rgb24", "-"], check=True, capture_output=True).stdout
    size = zoom.OUT_W * height * 3
    return [raw[i:i + size] for i in range(0, len(raw), size)]


def move_done(views, a, b):
    """The part of the zoom from a to b that each view did, in the log of the zoom."""
    return [math.log(v.w / a.w) / math.log(b.w / a.w) for v in views]


@unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "needs ffmpeg and ffprobe")
class SyntheticTests(unittest.TestCase):
    """A synthetic recording: a red box A and a green box B on grey.

    The master has a variable frame rate, as screencapture writes it: a frame
    only when the screen changes, so bursts of frames and gaps of more than a
    second (MASTER_FRAMES, of a 60 fps source). The clip starts at 1 s, in a
    gap. B shows from the frame at 4 s of the master, so the clip shows where
    its frames come from."""
    B_SHOWS = 4.0
    MASTER_FRAMES = "eq(n,240)+not(mod(n,7))*lt(mod(n,113),40)"
    BASE = zoom.Base(238, 56, 2404, 1584)  # the window crop of a take
    A = (130, 150, 200, 300)  # points: near the left edge of the crop, so its view clamps
    B = (560, 330, 700, 450)  # points: large, so its view zooms less than 2x
    TRIM = (1.0, 11.0)
    TO_B = 6.8  # the move to B: the frames before it measure A, the frames from it B
    TIMELINE = [{"t": 0, "rect": "full"}, {"t": 1.8, "rect": list(A), "ease": 1.2},
                {"t": 4.4, "rect": "full", "ease": 1.2}, {"t": TO_B, "rect": list(B), "ease": 1.4},
                {"t": 9.4, "rect": "full", "ease": 1.2}]

    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp(prefix="zoom-test-")
        master = os.path.join(cls.dir, "take.mov")
        boxes = ",".join("drawbox=x=%d:y=%d:w=%d:h=%d:c=%s:t=fill:enable='gte(t,%g)'"
                         % (*(v * zoom.POINT for v in r), c, shows)
                         for r, c, shows in ((cls.A, "0xFF0000", 0), (cls.B, "0x00FF00", cls.B_SHOWS)))
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                        "color=c=0x282828:s=2880x1800:r=60:d=12," + boxes + ",select='%s'" % cls.MASTER_FRAMES,
                        "-fps_mode", "vfr", "-c:v", "libx264", "-pix_fmt", "yuv420p", master], check=True)
        focus = os.path.join(cls.dir, "take.focus.jsonl")
        with open(focus, "w") as f:
            f.writelines(json.dumps(k) + "\n" for k in cls.TIMELINE)
        cls.master = master
        cls.clip = os.path.join(cls.dir, "clip.mp4")
        zoom.main([master, cls.clip, "--trim", *map(str, cls.TRIM),
                   "--crop", "%d:%d:%d:%d" % (cls.BASE.w, cls.BASE.h, cls.BASE.x, cls.BASE.y),
                   "--focus", focus])
        cls.moves = zoom.path(zoom.parse_timeline(json.dumps(k) for k in cls.TIMELINE), cls.BASE)
        cls.h = zoom.out_height(cls.BASE)
        cls.frames = clip_frames(cls.clip, cls.h)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir)

    def encode(self, *args):
        out = os.path.join(self.dir, "other.mp4")
        zoom.main([self.master, out, *args])
        return out

    def test_no_focus_is_the_whole_master(self):
        out = self.encode()
        raw = subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", out, "-frames:v", "1",
                              "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], check=True, capture_output=True).stdout
        x0, y0, x1, _ = box(raw, 0, 700)
        k = zoom.OUT_W / 2880
        self.assertLess(abs(x0 - self.A[0] * zoom.POINT * k), 2)
        self.assertLess(abs(y0 - self.A[1] * zoom.POINT * k), 2)
        self.assertLess(abs(x1 - x0 + 1 - self.A[2] * zoom.POINT * k), 2)

    def test_a_clip_over_the_budget_is_an_error_and_is_removed(self):
        with mock.patch.object(zoom, "BUDGET", 1024), self.assertRaisesRegex(SystemExit, "cut the take shorter"):
            self.encode("--trim", "1", "3")
        self.assertFalse(os.path.exists(os.path.join(self.dir, "other.mp4")))

    def test_a_zoom_out_after_the_end_is_an_error(self):
        focus = os.path.join(self.dir, "late.focus.jsonl")
        with open(focus, "w") as f:
            f.write('{"t": 2, "rect": [130, 150, 200, 300]}\n{"t": 5, "rect": "full"}\n')
        with self.assertRaisesRegex(SystemExit, "after the end of the clip"):
            self.encode("--trim", "1", "5.3", "--focus", focus)

    def view(self, n):
        """The view of frame n, from the box that its move is about."""
        t = self.TRIM[0] + n / zoom.FPS
        rect, channel = (self.A, 0) if t < self.TO_B else (self.B, 1)
        k, view = box_view(self.frames[n], channel, rect, self.BASE, self.h)
        return t, k, view

    def test_the_clip_has_the_delivery_format(self):
        info = json.loads(subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "stream=codec_name,width,height,r_frame_rate",
             "-of", "json", self.clip], check=True, capture_output=True, text=True).stdout)["streams"]
        self.assertEqual(info, [{"codec_name": "h264", "width": 1120, "height": self.h, "r_frame_rate": "30/1"}])
        self.assertEqual(len(self.frames), 300)

    def test_the_master_has_a_variable_frame_rate(self):
        times = [float(v) for v in subprocess.run(
            ["ffprobe", "-v", "error", "-select_streams", "v", "-show_entries", "frame=pts_time",
             "-of", "csv=p=0", self.master], check=True, capture_output=True, text=True).stdout.replace(",", " ").split()]
        gaps = [b - a for a, b in zip(times, times[1:])]
        self.assertLess(len(times), 60)
        self.assertGreater(max(gaps), 1.0)
        self.assertLess(min(gaps), 0.2)
        self.assertFalse(any(abs(t - self.TRIM[0]) < 0.05 for t in times))  # no frame at the start of the trim

    def test_each_frame_shows_the_master_at_its_time(self):
        shown = [n for n in range(len(self.frames)) if 1 in self.frames[n][1::3].translate(ON)]
        self.assertEqual(shown[0], round((self.B_SHOWS - self.TRIM[0]) * zoom.FPS))

    def test_each_frame_follows_the_timeline_and_stays_inside_the_master(self):
        for n in range(len(self.frames)):
            t, k, got = self.view(n)
            want = zoom.view_at(self.moves, self.BASE, t)
            # Where the view starts, in pixels of the clip, and how wide it is.
            why = "frame %d (t=%.3f): %s, want %s" % (n, t, got, want)
            self.assertLess(abs(got.x - want.x) * k, 3, why)
            self.assertLess(abs(got.y - want.y) * k, 3, why)
            self.assertLess(abs(got.w - want.w) / want.w, 0.01, why)
            # Inside the base frame, to the same error of the measure.
            self.assertGreater(got.x * k, -3)
            self.assertGreater(got.y * k, -3)
            self.assertGreater((self.BASE.w - got.x - got.w) * k, -3)
            self.assertGreater((self.BASE.h - got.y - got.w * self.BASE.h / self.BASE.w) * k, -3)

    def test_zooms_in_with_an_ease_and_holds(self):
        widths = {n: self.view(n)[2].w for n in range(len(self.frames))}
        frame = lambda t: round((t - self.TRIM[0]) * zoom.FPS)
        full_w, a_w = self.BASE.w, self.moves[1][2].w
        self.assertEqual(a_w, self.BASE.w / 2)  # A is small: the limit of 2x
        # A quarter into the ease the zoom did 6 % of its way (in log), not 25 %.
        quarter = math.log(full_w / widths[frame(2.1)]) / math.log(full_w / a_w)
        self.assertAlmostEqual(quarter, zoom.curve(0.25), delta=0.03)
        # The hold on A: every frame has the same view, within a pixel of the clip.
        hold = [widths[n] for n in range(frame(3.0) + 1, frame(4.4))]
        self.assertLess((max(hold) - min(hold)) * zoom.OUT_W / a_w, 1)
        # B is large: it zooms less than 2x, and the clip ends on the whole frame.
        self.assertGreater(self.moves[3][2].w, self.BASE.w / 2)
        self.assertAlmostEqual(widths[len(self.frames) - 1], full_w, delta=full_w * 0.003)

    # In the log of the zoom: the most that one frame may do of a move, and the
    # error of the move at half the ease. At EASE_MIN a frame does at most 7.9 %.
    STEP_MAX = 0.09
    HALF_ERROR = 0.05

    def test_each_zoom_eases_in_and_out(self):
        """In the log of the zoom factor: no frame does more than STEP_MAX of
        the move, the move is half done at half the ease, the speed is
        highest in the middle third and low in the first and the last tenth,
        and the move reads as an ease (ease_faults)."""
        for i, (start, ease, to) in enumerate(self.moves):
            if i == 0:
                continue  # the first focus is "full": no move
            a = self.moves[i - 1][2]
            first = int(math.ceil((start - self.TRIM[0]) * zoom.FPS))
            last = int(math.floor((start + ease - self.TRIM[0]) * zoom.FPS))
            ns = range(first - 1, last + 2)
            done = [math.log(self.view(n)[2].w / a.w) / math.log(to.w / a.w) for n in ns]
            steps = [b - a for a, b in zip(done, done[1:])]
            why = "move %d at %s s: %s" % (i, start, ["%.3f" % d for d in done])
            self.assertLess(max(steps), self.STEP_MAX, why)
            self.assertGreater(min(steps), -0.02, why)  # no frame goes back
            half = done[ns.index(int(round((start + ease / 2 - self.TRIM[0]) * zoom.FPS)))]
            self.assertAlmostEqual(half, 0.5, delta=self.HALF_ERROR, msg=why)
            peak = max(range(len(steps)), key=lambda k: steps[k])
            self.assertTrue(len(steps) / 3 <= peak <= 2 * len(steps) / 3, why)
            tenth = max(1, len(steps) // 10)
            for edge in steps[:tenth] + steps[-tenth:]:
                self.assertLess(edge, steps[peak] * 0.4, why)
            us = [(self.TRIM[0] + n / zoom.FPS - start) / ease for n in ns]
            self.assertEqual(ease_faults(measured(us, done)), [], why)


@unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "needs ffmpeg and ffprobe")
class ConstantRateTests(unittest.TestCase):
    """The ease that the eye reads, on a master with a constant frame rate
    (60 fps), so that no gap of the master can hide or make a step. One zoom
    in of 2x and one zoom out. The same master, encoded with the curve of
    issue 0839 (smoothstep), must break the rules of an ease: the test then
    fails for that curve."""
    RECT = (600, 300, 240, 300)  # points: a red box, the place of the zoom
    TIMELINE = [{"t": 0, "rect": "full"}, {"t": 1.2, "rect": list(RECT), "ease": 1.4},
                {"t": 3.8, "rect": "full", "ease": 1.4}]
    END = 5.4

    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp(prefix="zoom-cfr-")
        cls.master = os.path.join(cls.dir, "take.mov")
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                        "color=c=0x282828:s=2880x1800:r=60:d=%g,drawbox=x=%d:y=%d:w=%d:h=%d:c=0xFF0000:t=fill"
                        % (cls.END, *(v * zoom.POINT for v in cls.RECT)),
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", cls.master], check=True)
        cls.focus = os.path.join(cls.dir, "take.focus.jsonl")
        with open(cls.focus, "w") as f:
            f.writelines(json.dumps(k) + "\n" for k in cls.TIMELINE)
        cls.moves = zoom.path(zoom.parse_timeline(json.dumps(k) for k in cls.TIMELINE), FULL_MASTER)
        cls.h = zoom.out_height(FULL_MASTER)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir)

    def faults(self, name):
        clip = os.path.join(self.dir, name)
        zoom.main([self.master, clip, "--focus", self.focus])
        frames = clip_frames(clip, self.h)
        self.assertEqual(len(frames), round(self.END * zoom.FPS))
        views = [box_view(f, 0, self.RECT, FULL_MASTER, self.h)[1] for f in frames]
        found = {}
        for i in (1, 2):
            start, ease, to = self.moves[i]
            a = self.moves[i - 1][2]
            ns = range(int(start * zoom.FPS), int(math.ceil((start + ease) * zoom.FPS)) + 1)
            done = move_done([views[n] for n in ns], a, to)
            found[i] = ease_faults(measured([(n / zoom.FPS - start) / ease for n in ns], done))
        return found

    def test_each_zoom_reads_as_an_ease(self):
        self.assertEqual(self.faults("clip.mp4"), {1: [], 2: []})

    def test_the_curve_of_0839_fails_the_rules(self):
        expr = lambda u: "(%s*%s*(3-2*%s))" % (u, u, u)
        with mock.patch.object(zoom, "curve", smoothstep), mock.patch.object(zoom, "curve_expr", expr):
            found = self.faults("smoothstep.mp4")
        for i in (1, 2):
            self.assertEqual(len(found[i]), 3, found[i])


LIB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib.sh")


@unittest.skipUnless(shutil.which("bash") and shutil.which("perl"), "needs bash and perl")
class LibTests(unittest.TestCase):
    """take_mark, take_focus, take_fetch and take_encode, with a stub for ssh."""

    def bash(self, script, **env):
        run = subprocess.run(["bash", "-c", 'source "$LIB"\n' + script], capture_output=True, text=True,
                             env=dict(os.environ, LIB=LIB, TAKE_TIMED="1", **env))
        return run.returncode, run.stdout, run.stderr

    def test_the_start_mark_is_on_the_clock_of_the_host(self):
        # The guest's clock is 5 s ahead. The recorder started 3 s ago, on the
        # guest's clock; it records TAKE_REC_LAG later.
        t0 = time.time() + 5 - 3
        code, out, err = self.bash("""
take_ssh() { case "$1" in cat*) echo "$T0" ;; *) perl -MTime::HiRes=time -e 'printf "%.3f", time + 5' ;; esac; }
take_mark
echo "$TAKE_REC_MARK"
rm -f "$TAKE_FOCUS"
""", T0="%.3f" % t0)
        self.assertEqual(code, 0, err)
        self.assertAlmostEqual(float(out), t0 - 5 + 0.7, delta=0.05)

    def test_a_clock_that_is_not_a_number_stops_the_take(self):
        code, _, err = self.bash('take_ssh() { case "$1" in cat*) echo 12.5 ;; *) echo "Welcome" ;; esac; }\ntake_mark')
        self.assertNotEqual(code, 0)
        self.assertIn("not a number: Welcome", err)

    def test_take_focus_writes_the_timeline(self):
        code, out, err = self.bash("""
TAKE_REC_MARK=$(perl -MTime::HiRes=time -e 'printf "%.3f", time - 2')
TAKE_FOCUS=$(mktemp)
take_focus full
take_focus 10 20.5 300 200 1.6
take_focus full 1.2
cat "$TAKE_FOCUS"; rm -f "$TAKE_FOCUS"
""")
        self.assertEqual(code, 0, err)
        lines = [json.loads(line) for line in out.splitlines()]
        self.assertEqual([(i["rect"], i.get("ease")) for i in lines],
                         [("full", None), ([10, 20.5, 300, 200], 1.6), ("full", 1.2)])
        for i in lines:
            self.assertAlmostEqual(i["t"], 2, delta=0.3)

    def test_take_focus_refuses_bad_calls(self):
        for call, text in (("take_focus 1 2 x 4", "not a number: x"), ("take_focus 1 2 3", "take_focus full |"),
                           ("take_focus full 1 2", "take_focus full |")):
            code, _, err = self.bash("TAKE_REC_MARK=1\nTAKE_FOCUS=/dev/null\n" + call)
            self.assertNotEqual(code, 0, call)
            self.assertIn(text, err, call)
        code, _, err = self.bash("TAKE_REC_MARK=$(perl -e 'print time + 10')\nTAKE_FOCUS=/dev/null\ntake_focus full")
        self.assertIn("before the start mark", err)
        code, _, err = self.bash("take_focus full")
        self.assertIn("before take_rec_start", err)

    @unittest.skipUnless(sys.platform == "darwin", "take_fetch uses the stat of macOS")
    def test_take_fetch_and_take_encode_carry_the_timeline(self):
        with tempfile.TemporaryDirectory() as d:
            code, out, err = self.bash("""
take_ssh() { case "$1" in stat*) echo 3 ;; cat*) printf abc ;; esac; }
python3() { echo "$@"; }
TAKE_FOCUS=$(mktemp); echo '{"t": 1, "rect": "full"}' >"$TAKE_FOCUS"
take_fetch "$D/take.mov"
cat "$D/take.focus.jsonl"
take_encode "$D/take.mov" "$D/clip.mp4" 1 4 10:10:0:0
rm -f "$TAKE_FOCUS" "$D/take.focus.jsonl"
take_encode "$D/take.mov" "$D/clip.mp4"
""", D=d)
        self.assertEqual(code, 0, err)
        lines = out.splitlines()
        self.assertEqual(lines[0], '{"t": 1, "rect": "full"}')
        self.assertTrue(lines[1].endswith("zoom.py %s/take.mov %s/clip.mp4 --trim 1 4 --crop 10:10:0:0 --focus %s/take.focus.jsonl" % (d, d, d)), lines[1])
        self.assertTrue(lines[2].endswith("zoom.py %s/take.mov %s/clip.mp4" % (d, d)), lines[2])


if __name__ == "__main__":
    unittest.main()
