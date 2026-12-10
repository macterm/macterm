"""Tests of desktop/lib.sh that need no screen, no app and no capture:

    python3 -m unittest discover -s scripts/record-demos/desktop

They source lib.sh in bash and give it stub screens: the grants, the
windows, the focused space of AeroSpace and the frontmost app are shell functions
that a test replaces. They need bash and perl.
"""
import json
import os
import shutil
import subprocess
import tempfile
import unittest

LIB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib.sh")

# A ready screen: both grants, the take app (pid 500) alone in the frame
# (100,80 1120x700), a widget of Notification Center on the desktop, the
# full-screen window that Notification Center always has, and a window that
# AeroSpace hides with 1 point on screen.
READY = r"""
DESK_PID=500
DESK_REGION="100 80 1120 700"
desk_grants() { echo "accessibility=1 screen=1"; }
desk_windows() {
  echo "500|Macterm Debug|0|100|80|1120|700|demo"
  echo "757|Notification Center|23|0|0|1920|1243|Notification Center"
  echo "757|Notification Center|-2147483603|20|30|164|164|"
  echo "919|Dia|0|1219|46|1904|1188|Personal"
  echo "885|MonitorControl|1000|0|1242|1|1|Gamma"
}
desk_aerospace_pids() { echo 500; }
desk_front_pid() { echo 500; }
"""


@unittest.skipUnless(shutil.which("bash") and shutil.which("perl"), "needs bash and perl")
class LibTests(unittest.TestCase):
    def bash(self, script, **env):
        run = subprocess.run(["bash", "-c", 'source "$LIB"\n' + script], capture_output=True, text=True,
                             env=dict(os.environ, LIB=LIB, **env))
        return run.returncode, run.stdout, run.stderr

    def faults(self, change=""):
        code, out, err = self.bash(READY + change + "\ndesk_faults")
        self.assertEqual(code, 0, err)
        return out.splitlines()

    def test_a_ready_screen_has_no_faults(self):
        self.assertEqual(self.faults(), [])

    def test_the_grants_of_the_terminal(self):
        self.assertEqual(self.faults('desk_grants() { echo "accessibility=0 screen=0"; }'),
                         ["Accessibility is not granted to the app that runs the take",
                          "Screen Recording is not granted to the app that runs the take"])
        self.assertEqual(self.faults('desk_grants() { echo "accessibility=1 screen=0"; }'),
                         ["Screen Recording is not granted to the app that runs the take"])

    def test_a_window_of_another_app_in_the_frame(self):
        got = self.faults('desk_windows() { echo "919|Dia|0|1000|500|800|600|Personal"; }')
        self.assertEqual(got, ["a window of Dia is in the frame: Personal"])

    def test_a_window_one_point_in_the_frame_does_not_count(self):
        # The right edge of the frame is 1220: a window from 1219 overlaps 1 point.
        self.assertEqual(self.faults('desk_windows() { echo "919|Dia|0|1219|46|1904|1188|Personal"; }'), [])
        got = self.faults('desk_windows() { echo "919|Dia|0|1218|46|1904|1188|Personal"; }')
        self.assertEqual(len(got), 1)

    def test_only_normal_windows_count_in_the_frame(self):
        # A desktop widget (a negative layer) and the menu bar stay as they are.
        self.assertEqual(self.faults('desk_windows() { echo "1|Macterm|-2147483602|150|100|344|344|"; '
                                     'echo "428|Window Server|24|0|0|1920|38|Menubar"; }'), [])

    def test_a_notification_banner(self):
        got = self.faults('desk_windows() { echo "757|Notification Center|23|1540|40|364|80|"; }')
        self.assertEqual(got, ["a notification banner shows: close it"])

    def test_another_window_in_the_space_of_aerospace(self):
        got = self.faults("desk_aerospace_pids() { echo 500; echo 919; echo 77; }")
        self.assertEqual(got, ["the focused space of AeroSpace has other windows (pids 919 77): use an empty one"])

    def test_no_aerospace_is_no_fault(self):
        self.assertEqual(self.faults("desk_aerospace_pids() { :; }"), [])

    def test_the_take_app_must_be_in_front(self):
        self.assertEqual(self.faults("desk_front_pid() { echo 919; }"), ["the take app is not the frontmost app"])

    def test_no_frame_yet(self):
        self.assertEqual(self.faults('DESK_REGION=""'), ["no frame: call desk_window first"])

    def test_no_key_goes_to_another_app(self):
        # osascript would send the key: it must never run.
        for call in ("desk_key 36", "desk_key 0 command", "desk_type hello", "desk_line ls", "desk_mouse move 1 2 0.5"):
            code, _, err = self.bash(READY + 'desk_front_pid() { echo 919; }\nosascript() { echo SENT >&2; }\n' + call)
            self.assertNotEqual(code, 0, call)
            self.assertNotIn("SENT", err, call)
            self.assertIn("not in front", err, call)

    def test_a_key_goes_to_the_take_app_in_front(self):
        code, _, err = self.bash(READY + 'osascript() { echo "$@" >&2; }\ndesk_key 35 command shift')
        self.assertEqual(code, 0, err)
        self.assertIn("key code 35 using {command down, shift down}", err)

    def test_the_front_pid_in_both_spellings(self):
        for info in ('"pid"=4242', 'pid = 4242'):
            code, out, err = self.bash('lsappinfo() { case "$1" in front) echo ASN:0x0-0x1:;; info) echo "%s";; esac; }\n'
                                       'desk_front_pid' % info.replace('"', '\\"'))
            self.assertEqual((code, out.strip()), (0, "4242"), err)
        code, out, _ = self.bash("lsappinfo() { :; }\ndesk_front_pid")
        self.assertEqual((code, out), (0, ""))

    def test_the_socket_comes_right_after_the_verb(self):
        with tempfile.TemporaryDirectory() as d:
            cli = os.path.join(d, "macterm")
            with open(cli, "w") as f:
                f.write('#!/bin/sh\necho "$@"\n')
            os.chmod(cli, 0o755)
            code, out, err = self.bash('DESK_CLI="$CLI" DESK_SOCKET=/tmp/s/.server\n'
                                       'desk_cli pane run --pane 2 ls --socket x\ndesk_cli status',
                                       CLI=cli)
        self.assertEqual(code, 0, err)
        self.assertEqual(out.splitlines(), ["pane run --socket /tmp/s/.server --pane 2 ls --socket x",
                                            "status --socket /tmp/s/.server"])

    def test_never_the_installed_app(self):
        code, _, err = self.bash('DESK_DIR=$(mktemp -d)\ndesk_app "/Applications/Macterm.app"')
        self.assertNotEqual(code, 0)
        self.assertIn("never the installed app", err)

    def test_one_take_at_a_time(self):
        with tempfile.TemporaryDirectory() as d:
            lock = os.path.join(d, "lock")
            os.mkdir(lock)
            with open(os.path.join(lock, "pid"), "w") as f:
                f.write(str(os.getpid()))  # a live process
            code, _, err = self.bash("desk_begin demo", DESK_LOCK=lock, DESK_OUT=os.path.join(d, "out"))
            self.assertNotEqual(code, 0)
            self.assertIn("another take runs", err)
            # A lock of a process that is gone is stale: the take goes on, and
            # its end removes the lock and its folder.
            with open(os.path.join(lock, "pid"), "w") as f:
                f.write("999999")
            code, out, err = self.bash('desk_begin demo\necho "$DESK_DIR"', DESK_LOCK=lock,
                                       DESK_OUT=os.path.join(d, "out"))
            self.assertEqual(code, 0, err)
            self.assertTrue(out.strip().startswith("/tmp/mdt."), out)
            self.assertFalse(os.path.exists(out.strip()))
            self.assertFalse(os.path.exists(lock))

    def test_the_crop_is_in_pixels(self):
        code, out, err = self.bash("desk_crop 100 80 1120 700 2")
        self.assertEqual((code, out.strip()), (0, "crop=2240:1400:200:160"), err)

    def test_the_counts_of_the_capture(self):
        with tempfile.TemporaryDirectory() as d:
            log = os.path.join(d, "capture.log")
            with open(log, "w") as f:
                f.write("Input #0, avfoundation\nframe=  120 fps= 60 q=-0.0 size= 1024KiB time=00:00:02.00 dup=3 drop=0\r"
                        "frame=  721 fps= 60 q=-0.0 Lsize= 9000KiB time=00:00:12.01 bitrate= 6000kbits/s dup=41 drop=2 speed=1x\n")
            code, out, err = self.bash('desk_capture_counts "$LOG"', LOG=log)
        self.assertEqual((code, out.strip()), (0, "721 41 2"), err)

    def test_the_rate_of_the_master(self):
        def faults(*args):
            code, out, err = self.bash("desk_rate_faults %s" % " ".join(args))
            self.assertEqual(code, 0, err)
            return out.splitlines()
        self.assertEqual(faults("60/1", "720", "12.0", "40"), [])
        self.assertEqual(faults("30/1", "720", "12.0", "0"), ["the master is 30/1 fps, not 60/1"])
        self.assertEqual(faults("60/1", "500", "12.0", "0"), ["the master has 500 frames, 720 expected (12.0 s at 60 fps)"])
        self.assertEqual(faults("60/1", "720", "12.0", "144"),
                         ["20 % of the frames are copies (more than 10 %): the screen gave fewer frames"])

    def test_the_six_frames_of_the_strip(self):
        code, out, err = self.bash("desk_strip_select 360")
        self.assertEqual((code, out.strip()),
                         (0, "eq(n\\,0)+eq(n\\,71)+eq(n\\,143)+eq(n\\,215)+eq(n\\,287)+eq(n\\,359)"), err)

    def test_a_focus_is_in_points_of_the_frame(self):
        with tempfile.TemporaryDirectory() as d:
            code, out, err = self.bash("""
TAKE_REC_MARK=$(perl -MTime::HiRes=time -e 'printf "%.3f", time - 2')
TAKE_FOCUS="$D/focus.jsonl" TAKE_FOCUS_DX=100 TAKE_FOCUS_DY=80
take_focus full
take_focus 300 120.5 720 450 1.6
take_focus full
cat "$TAKE_FOCUS"
""", D=d)
        self.assertEqual(code, 0, err)
        lines = [json.loads(line) for line in out.splitlines()]
        self.assertEqual([(i["rect"], i.get("ease")) for i in lines],
                         [("full", None), ([200, 40.5, 720, 450], 1.6), ("full", None)])
        for i in lines:
            self.assertAlmostEqual(i["t"], 2, delta=0.3)

    def test_the_facts_of_the_review(self):
        code, out, err = self.bash("""
DESK_REGION="100 80 1120 700" DESK_SCALE=2 TAKE_FOCUS=""
desk_facts /x/clip.mp4 /x/strip.png 12.0 360 358400 "60/1 721 12.02 721 41 2" abc1234
desk_facts /x/clip.mp4 /x/strip.png 12.0 300 358400 "" abc1234
""")
        self.assertEqual(code, 0, err)
        self.assertIn("Length: 12.0 s. Size: 350 KB (budget 400 KB).", out)
        self.assertIn("Frames: 360, 360 expected (12.0 s at 30 fps).", out)
        self.assertIn("Master: 60/1 fps, 721 frames in 12.0 s; the capture copied 41 frames and dropped 2.", out)
        self.assertIn("Frame: 100 80 1120 700 points at scale 2. App: the Debug build of abc1234.", out)
        self.assertIn("Frames: 300, 360 expected (12.0 s at 30 fps): FRAMES ARE MISSING.", out)
        self.assertIn("(none: the whole frame)", out)



@unittest.skipUnless(shutil.which("bash") and shutil.which("perl") and shutil.which("ffmpeg")
                     and shutil.which("ffprobe"), "needs bash, perl and ffmpeg")
class EncodeTests(unittest.TestCase):
    """desk_encode on a synthetic master: 60 fps, a frame of 1120x700 points
    at scale 2, and a focus timeline in points of the screen (the frame at
    100,80). It goes through vm/zoom.py, and makes the strip and the facts."""

    def test_the_clip_the_strip_and_the_facts(self):
        with tempfile.TemporaryDirectory() as d:
            master = os.path.join(d, "take.mov")
            subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                            "color=c=0x282828:s=2240x1400:r=60:d=6,drawbox=x=400:y=200:w=600:h=400:c=0xFF0000:t=fill",
                            "-c:v", "libx264", "-pix_fmt", "yuv420p", master], check=True)
            run = subprocess.run(["bash", "-c", """
source "$LIB"
DESK_OUT="$D" DESK_MASTER="$D/take.mov" DESK_SCALE=2 DESK_REGION="100 80 1120 700" DESK_APP_SRC="$D/X.app"
TAKE_FOCUS="$D/take.focus.jsonl" TAKE_FOCUS_DX=100 TAKE_FOCUS_DY=80
printf '%s\n' '{"t": 0, "rect": "full"}' '{"t": 1.2, "rect": [300, 180, 300, 200], "ease": 1.4}' \
  '{"t": 3.8, "rect": "full", "ease": 1.4}' >"$TAKE_FOCUS"
echo "60/1 360 6.0 360 0 0" >"$D/master.facts"
desk_encode 0 5.4
"""], capture_output=True, text=True, env=dict(os.environ, LIB=LIB, D=d))
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertTrue(os.path.getsize(os.path.join(d, "clip.mp4")) > 0)
            strip = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "csv=p=0",
                                    os.path.join(d, "strip.png")], capture_output=True, text=True).stdout.strip()
            self.assertEqual(strip, "1680,700")  # 3x2 frames of 560x350
            self.assertIn("Frames: 162, 162 expected (5.4 s at 30 fps).", run.stdout)
            self.assertIn("Master: 60/1 fps, 360 frames in 6.0 s", run.stdout)
            self.assertIn('{"t": 1.2, "rect": [300, 180, 300, 200], "ease": 1.4}', run.stdout)


if __name__ == "__main__":
    unittest.main()
