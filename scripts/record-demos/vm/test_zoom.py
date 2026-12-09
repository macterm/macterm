"""Tests of zoom.py: python3 -m unittest discover -s scripts/record-demos/vm

The unit tests need nothing. SyntheticTests needs ffmpeg and ffprobe, and no
VM: it draws two boxes at known places on a master of 2880x1800, encodes it
with a focus timeline, and finds the boxes in each frame of the clip. From
where a box is and how large it is, it gets the view of the frame, and
compares it with the model (zoom.view_at).
"""
import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest

import zoom

FULL_MASTER = zoom.Base(0, 0, 2880, 1800)


def keys(*items):
    return zoom.parse_timeline(json.dumps(i) for i in items)


def evaluate(expr, it):
    """Evaluate an expression of zoom.expression the way ffmpeg does."""
    py = re.sub(r"\bif\(", "IF(", expr)
    py = re.sub(r"\blt\(", "LT(", py)
    return eval(py, {"IF": lambda c, a, b: a if c else b, "LT": lambda a, b: a < b, "it": it})


class ParseTests(unittest.TestCase):
    def test_reads_rects_full_and_the_default_ease(self):
        got = keys({"t": 0, "rect": "full"}, {"t": 1.8, "rect": [10, 20, 300, 200], "ease": 0.5},
                   {"t": 4, "rect": "full"})
        self.assertEqual(got, [zoom.Key(0, None, 0.6), zoom.Key(1.8, (10, 20, 300, 200), 0.5),
                               zoom.Key(4, None, 0.6)])

    def test_skips_blank_lines(self):
        self.assertEqual(zoom.parse_timeline(["\n", '{"t": 1, "rect": "full"}\n']), [zoom.Key(1, None, 0.6)])

    def assertRejects(self, text, *items):
        with self.assertRaises(zoom.TimelineError) as e:
            keys(*items)
        self.assertIn(text, str(e.exception))

    def test_a_hold_shorter_than_the_minimum_is_an_error(self):
        # The move to the rect ends at 1.6 s; the next starts 1.1 s later.
        self.assertRejects("holds 1.10 s", {"t": 1, "rect": [0, 0, 400, 300]}, {"t": 2.7, "rect": "full"})

    def test_a_hold_of_the_minimum_passes(self):
        keys({"t": 1, "rect": [0, 0, 400, 300]}, {"t": 2.8, "rect": "full"})

    def test_an_ease_out_of_range_is_an_error(self):
        self.assertRejects("ease 0.3", {"t": 1, "rect": "full", "ease": 0.3})
        self.assertRejects("ease 1", {"t": 1, "rect": "full", "ease": 1})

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

    def test_never_upscales_a_small_frame(self):
        view = zoom.fit((0, 0, 10, 10), zoom.Base(0, 0, 1600, 1000))
        self.assertEqual(view.w, zoom.OUT_W)


class PathTests(unittest.TestCase):
    def setUp(self):
        self.moves = zoom.path(keys({"t": 2, "rect": [700, 400, 40, 20], "ease": 0.5},
                                    {"t": 5, "rect": "full", "ease": 0.6}), FULL_MASTER)
        self.zoomed = self.moves[0][2]

    def test_holds_before_between_and_after_the_moves(self):
        for t in (0, 1.99):
            self.assertEqual(zoom.view_at(self.moves, FULL_MASTER, t), zoom.full(FULL_MASTER))
        for t in (2.5, 4, 4.99):
            self.assertEqual(zoom.view_at(self.moves, FULL_MASTER, t), self.zoomed)
        self.assertEqual(zoom.view_at(self.moves, FULL_MASTER, 5.6), zoom.full(FULL_MASTER))

    def test_eases_with_smoothstep(self):
        w = lambda t: zoom.view_at(self.moves, FULL_MASTER, t).w
        self.assertAlmostEqual(w(2.25), 2160)  # half way at half the ease
        self.assertAlmostEqual(w(2.125), 2880 - 1440 * 0.15625)  # not linear (0.25)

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
        self.assertEqual(graph, "trim=start=1:end=4,setpts=PTS-STARTPTS,fps=30,scale=1120:-2:flags=lanczos")

    def test_a_focus_is_a_zoompan_of_the_delivery_size(self):
        base = zoom.Base(238, 56, 2404, 1584)
        graph = zoom.filters(base, (2880, 1800), None, zoom.path(keys({"t": 1, "rect": "full"}), base))
        self.assertTrue(graph.startswith("fps=30,crop=2404:1584:238:56,format=yuv444p,zoompan=z='2404/("))
        self.assertTrue(graph.endswith(":d=1:s=1120x738:fps=30"))


@unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "needs ffmpeg and ffprobe")
class SyntheticTests(unittest.TestCase):
    """A synthetic recording: a red box A and a green box B on grey."""
    BASE = zoom.Base(238, 56, 2404, 1584)  # the window crop of a take
    A = (130, 150, 200, 300)  # points: near the left edge of the crop, so its view clamps
    B = (560, 330, 700, 450)  # points: large, so its view zooms less than 2x
    TRIM = (1.0, 11.0)
    TIMELINE = [{"t": 0, "rect": "full"}, {"t": 2.0, "rect": list(A), "ease": 0.6},
                {"t": 4.0, "rect": "full", "ease": 0.6}, {"t": 6.0, "rect": list(B), "ease": 0.7},
                {"t": 8.0, "rect": "full", "ease": 0.5}]

    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp(prefix="zoom-test-")
        master = os.path.join(cls.dir, "take.mov")
        boxes = ",".join("drawbox=x=%d:y=%d:w=%d:h=%d:c=%s:t=fill" % (*(v * zoom.POINT for v in r), c)
                         for r, c in ((cls.A, "0xFF0000"), (cls.B, "0x00FF00")))
        subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                        "color=c=0x282828:s=2880x1800:r=60:d=12," + boxes,
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", master], check=True)
        focus = os.path.join(cls.dir, "take.focus.jsonl")
        with open(focus, "w") as f:
            f.writelines(json.dumps(k) + "\n" for k in cls.TIMELINE)
        cls.clip = os.path.join(cls.dir, "clip.mp4")
        zoom.main([master, cls.clip, "--trim", *map(str, cls.TRIM),
                   "--crop", "%d:%d:%d:%d" % (cls.BASE.w, cls.BASE.h, cls.BASE.x, cls.BASE.y),
                   "--focus", focus])
        cls.moves = zoom.path(zoom.parse_timeline(json.dumps(k) for k in cls.TIMELINE), cls.BASE)
        cls.h = zoom.out_height(cls.BASE)
        raw = subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-i", cls.clip, "-f", "rawvideo",
                              "-pix_fmt", "rgb24", "-"], check=True, capture_output=True).stdout
        size = zoom.OUT_W * cls.h * 3
        cls.frames = [raw[i:i + size] for i in range(0, len(raw), size)]

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.dir)

    def box(self, frame, channel):
        """The box of one color channel in a frame: x0, y0, x1, y1 (inclusive)."""
        on = bytes(range(256)).maketrans(bytes(range(256)), bytes(1 if v > 148 else 0 for v in range(256)))
        plane = frame[channel::3].translate(on)
        rows = [y for y in range(self.h) if 1 in plane[y * zoom.OUT_W:(y + 1) * zoom.OUT_W]]
        cols = [plane.find(1, y * zoom.OUT_W, (y + 1) * zoom.OUT_W) - y * zoom.OUT_W for y in rows]
        ends = [plane.rfind(1, y * zoom.OUT_W, (y + 1) * zoom.OUT_W) - y * zoom.OUT_W for y in rows]
        return min(cols), rows[0], max(ends), rows[-1]

    def view(self, n):
        """The view of frame n, from the box that its move is about."""
        t = self.TRIM[0] + n / zoom.FPS
        rect, channel = (self.A, 0) if t < 6.0 else (self.B, 1)
        x0, y0, x1, y1 = self.box(self.frames[n], channel)
        bx, by, bw, bh = (v * zoom.POINT for v in rect)
        # Pixels of the clip for one pixel of the master. The edges of a box are
        # good to a pixel, so k is good to about half a percent.
        k = ((x1 - x0 + 1) / bw + (y1 - y0 + 1) / bh) / 2
        return t, k, zoom.View(bx - self.BASE.x - x0 / k, by - self.BASE.y - y0 / k, zoom.OUT_W / k)

    def test_the_clip_has_the_delivery_format(self):
        info = json.loads(subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "stream=codec_name,width,height,r_frame_rate",
             "-of", "json", self.clip], check=True, capture_output=True, text=True).stdout)["streams"]
        self.assertEqual(info, [{"codec_name": "h264", "width": 1120, "height": self.h, "r_frame_rate": "30/1"}])
        self.assertEqual(len(self.frames), 300)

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
        # A quarter into the ease the view moved 16 % of the way, not 25 %.
        quarter = (full_w - widths[frame(2.15)]) / (full_w - a_w)
        self.assertAlmostEqual(quarter, zoom.smoothstep(0.25), delta=0.03)
        # The hold on A: every frame has the same view, within a pixel of the clip.
        hold = [widths[n] for n in range(frame(2.6) + 1, frame(4.0))]
        self.assertLess((max(hold) - min(hold)) * zoom.OUT_W / a_w, 1)
        # B is large: it zooms less than 2x, and the clip ends on the whole frame.
        self.assertGreater(self.moves[3][2].w, self.BASE.w / 2)
        self.assertAlmostEqual(widths[len(self.frames) - 1], full_w, delta=full_w * 0.003)


if __name__ == "__main__":
    unittest.main()
