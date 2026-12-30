"""Tests of desktop/lib.sh that need no screen, no app and no capture:

    python3 -m unittest discover -s scripts/record-demos/desktop

They source lib.sh in bash and give it stub screens: the grants, the main
display, the windows, the focused space of AeroSpace and the frontmost app
are shell functions that a test replaces. They need bash and perl.
"""
import json
import os
import shutil
import subprocess
import tempfile
import unittest

LIB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib.sh")

# A ready screen: the grants, a main display of 1920x1243 points at scale 2,
# the take app (pid 500) alone at its frame (100,80 1120x700), a widget on
# the desktop, the full-screen window that Notification Center always has,
# and a window that AeroSpace hides with 1 point on screen.
READY = r"""
DESK_PID=500
DESK_REGION="100 80 1120 700"
desk_grants() { echo "accessibility=1 screen=1"; }
desk_automation() { :; }
desk_main_screen() { echo "2 1920 1243"; }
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
TAKE = "500|Macterm Debug|0|100|80|1120|700|demo"


def windows(*rows):
    return "desk_windows() { %s }" % " ".join('echo "%s";' % r for r in rows)


SETTINGS_RB = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "settings.rb")


def read_setting(path, key=None, default=None):
    """settings.rb, the reader of record-demos.sh: (exit code, value)."""
    args = ["/usr/bin/ruby", SETTINGS_RB, path] + ([key, default] if key else [])
    run = subprocess.run(args, capture_output=True, text=True)
    return run.returncode, run.stdout.strip()


@unittest.skipUnless(os.path.exists("/usr/bin/ruby"), "needs /usr/bin/ruby")
class SettingsReaderTests(unittest.TestCase):
    def read(self, text, key=None, default="dflt"):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "settings.yaml")
            if text is not None:
                with open(path, "w", encoding="utf-8") as f:
                    f.write(text)
            return read_setting(path, key, default if key else None)

    def test_no_file_and_no_key_give_the_default(self):
        self.assertEqual(self.read(None, "keys.recent_tab"), (0, "dflt"))
        self.assertEqual(self.read("version: 1\n", "keys.recent_tab"), (0, "dflt"))
        self.assertEqual(self.read("keys:\n", "keys.recent_tab"), (0, "dflt"))

    def test_a_value_in_each_style(self):
        text = ('\ufeffversion: 1 # mark\nkeys:\n  recent_tab: "ctrl+`"\ngeneral: {copy-mode-keys: helix}\n'
                'base: &q {width: 0.625}\nquick-terminal: *q\n')
        self.assertEqual(self.read(text, "keys.recent_tab"), (0, "ctrl+`"))
        self.assertEqual(self.read(text, "general.copy-mode-keys"), (0, "helix"))
        self.assertEqual(self.read(text, "quick-terminal.width"), (0, "0.625"))

    def test_a_file_that_the_app_refuses_fails(self):
        for text in ("general:\n  copy-mode-keys: [vim\n",
                     "animations:\n  splits: true\nanimations:\n  smooth-cursor: true\n",
                     "quick-terminal:\n  x: 0.5\n  x: 0.7\n"):
            self.assertEqual(self.read(text)[0], 2, text)
            self.assertEqual(self.read(text, "animations.splits")[0], 2, text)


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
        self.assertEqual(self.faults("desk_automation() { return 1; }"),
                         ["the app that runs the take cannot send keys through System Events (Automation)"])

    def test_a_probe_that_fails_is_a_fault(self):
        # No window list, no display: never "the frame is empty".
        got = self.faults("desk_windows() { return 1; }\ndesk_main_screen() { return 1; }")
        self.assertEqual(got, ["cannot read the main display", "the take window is not at the frame 100|80|1120|700"])

    def test_the_take_window_must_be_at_the_frame(self):
        got = self.faults(windows("500|Macterm Debug|0|100|80|1100|700|demo"))
        self.assertEqual(got, ["the take window is not at the frame 100|80|1120|700"])

    def test_the_frame_must_be_on_the_main_display(self):
        got = self.faults('DESK_REGION="1000 80 1120 700"\n' + windows("500|Macterm Debug|0|1000|80|1120|700|demo"))
        self.assertEqual(got, ["the frame is not inside the main display (1920x1243)"])

    def test_a_window_of_another_app_in_the_frame(self):
        got = self.faults(windows(TAKE, "919|Dia|0|1000|500|800|600|Personal"))
        self.assertEqual(got, ["a window of Dia is in the frame: Personal"])

    def test_a_window_one_point_in_the_frame_does_not_count(self):
        # The right edge of the frame is 1220: a window from 1219 overlaps 1 point.
        self.assertEqual(self.faults(windows(TAKE, "919|Dia|0|1219|46|1904|1188|Personal")), [])
        self.assertEqual(len(self.faults(windows(TAKE, "919|Dia|0|1218|46|1904|1188|Personal"))), 1)

    def test_only_normal_windows_count_in_the_frame(self):
        # A desktop widget (a negative layer) and the menu bar stay as they are.
        self.assertEqual(self.faults(windows(TAKE, "1|Macterm|-2147483602|150|100|344|344|",
                                             "428|Window Server|24|0|0|1920|38|Menubar")), [])

    def test_a_notification_banner(self):
        got = self.faults(windows(TAKE, "757|Notification Center|23|1540|40|364|80|"))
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
        for call in ("desk_key 36", "desk_key 0 command", "desk_type hello", "desk_line ls", "desk_mouse move 200 200 0.5"):
            code, _, err = self.bash(READY + 'desk_front_pid() { echo 919; }\nosascript() { echo SENT >&2; }\n' + call)
            self.assertNotEqual(code, 0, call)
            self.assertNotIn("SENT", err, call)
            self.assertIn("not in front", err, call)

    def test_the_key_checks_the_front_in_the_same_script(self):
        code, _, err = self.bash(READY + 'osascript() { echo "$@" >&2; }\ndesk_key 35 command shift')
        self.assertEqual(code, 0, err)
        self.assertIn("if not frontmost of (first process whose unix id is 500) then error", err)
        self.assertIn("key code 35 using {command down, shift down}", err)
        # The script fails when another app came to the front: the take stops.
        code, _, err = self.bash(READY + "osascript() { return 1; }\ndesk_key 36")
        self.assertNotEqual(code, 0)
        self.assertIn("not in front", err)

    def test_the_pointer_stays_in_the_frame(self):
        for call in ("desk_mouse move 50 200 0.5", "desk_mouse click 200 900", "desk_mouse drag 200 200 1300 200 0.5"):
            code, _, err = self.bash(READY + 'osascript() { echo SENT >&2; }\n' + call)
            self.assertNotEqual(code, 0, call)
            self.assertNotIn("SENT", err, call)
            self.assertIn("not in the frame", err, call)
        code, _, err = self.bash(READY + 'osascript() { echo SENT >&2; }\ndesk_mouse drag 200 200 1219 779 0.5')
        self.assertEqual(code, 0, err)
        self.assertIn("SENT", err)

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

    def test_never_an_installed_app(self):
        with tempfile.TemporaryDirectory() as d:
            home = os.path.realpath(d)
            app = os.path.join(home, "Applications", "Macterm.app", "Contents")
            os.makedirs(app)
            open(os.path.join(app, "Info.plist"), "w").close()
            # A link resolves to the installed app too.
            os.symlink(os.path.join(home, "Applications", "Macterm.app"), os.path.join(home, "link.app"))
            for path in ("$HOME/Applications/Macterm.app", "$HOME/link.app"):
                code, _, err = self.bash('DESK_DIR=$(mktemp -d)\ndesk_app "%s"' % path, HOME=home)
                self.assertNotEqual(code, 0, path)
                self.assertIn("never an installed app", err, path)
        code, _, err = self.bash('desk_app "/nowhere/X.app"')
        self.assertNotEqual(code, 0)
        self.assertIn("not an app", err)

    def test_the_domain_is_fixed(self):
        code, out, err = self.bash('echo "$DESK_DOMAIN"', DESK_DOMAIN="com.thdxg.macterm")
        self.assertEqual((code, out.strip()), (0, "com.thdxg.macterm.take"), err)

    def test_the_settings_go_in_the_file_of_the_copy(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "home", ".config", "macterm", "settings.yaml")
            code, _, err = self.bash('desk_pref intelligence.project-insights true\n'
                                     'desk_pref terminal.font-size 11\n'
                                     'desk_pref terminal.padding-x 8\n'
                                     'desk_settings_write "%s"' % path)
            self.assertEqual(code, 0, err)
            with open(path) as f:
                self.assertEqual(f.read(), "version: 1\nintelligence:\n  project-insights: true\n"
                                           "terminal:\n  font-size: 11\n  padding-x: 8\n")
            if os.path.exists("/usr/bin/ruby"):  # the reader of record-demos.sh reads it back
                for key, want in (("terminal.font-size", "11"), ("terminal.padding-x", "8"),
                                  ("intelligence.project-insights", "true")):
                    self.assertEqual(read_setting(path, key, "none"), (0, want))

    def test_a_setting_needs_a_section_and_a_value(self):
        for call in ("desk_pref font-size 11", "desk_pref terminal.font-size"):
            code, _, _ = self.bash(call)
            self.assertNotEqual(code, 0, call)

    def lock(self, d, pid):
        lock = os.path.join(d, "lock")
        os.mkdir(lock)
        if pid is not None:
            with open(os.path.join(lock, "pid"), "w") as f:
                f.write(str(pid))
        return lock

    def test_one_take_at_a_time(self):
        with tempfile.TemporaryDirectory() as d:
            lock = self.lock(d, os.getpid())  # a live process
            code, _, err = self.bash("desk_begin demo", DESK_LOCK=lock, DESK_OUT=os.path.join(d, "out"))
            self.assertNotEqual(code, 0)
            self.assertIn("another take runs", err)
            self.assertTrue(os.path.exists(os.path.join(lock, "pid")))

    def test_a_stale_lock_and_its_icons(self):
        # A take that was killed: its pid is gone, and the desktop icons are
        # still hidden. The next take shows them, takes the lock, and its end
        # removes the lock and its folder.
        with tempfile.TemporaryDirectory() as d:
            lock = self.lock(d, 999999)
            with open(os.path.join(lock, "icons"), "w") as f:
                f.write("1\n")
            code, out, err = self.bash('defaults() { echo "defaults $*" >&2; }\nkillall() { :; }\nsleep() { :; }\n'
                                       'desk_begin demo\necho "$DESK_DIR"', DESK_LOCK=lock, DESK_OUT=os.path.join(d, "out"))
            self.assertEqual(code, 0, err)
            self.assertIn("defaults write com.apple.finder CreateDesktop -bool true", err)
            self.assertTrue(out.strip().startswith("/tmp/mdt."), out)
            self.assertFalse(os.path.exists(out.strip()))
            self.assertFalse(os.path.exists(lock))

    def test_a_lock_with_no_pid_yet(self):
        # Another take made the folder and writes its pid now: wait, then
        # take a lock that stays with no pid.
        with tempfile.TemporaryDirectory() as d:
            lock = self.lock(d, None)
            code, out, err = self.bash('desk_lock\ncat "$DESK_LOCK/pid"\necho $$', DESK_LOCK=lock)
            self.assertEqual(code, 0, err)
            mine, pid = out.split()
            self.assertEqual(mine, pid)

    def test_the_end_goes_on_after_an_error(self):
        # A failed `defaults` must not stop the cleanup of the folder and the lock.
        with tempfile.TemporaryDirectory() as d:
            lock = os.path.join(d, "lock")
            code, out, err = self.bash('defaults() { return 1; }\nkillall() { :; }\nsleep() { :; }\n'
                                       'desk_begin demo\necho hidden >"$DESK_LOCK/icons"\necho "$DESK_DIR"',
                                       DESK_LOCK=lock, DESK_OUT=os.path.join(d, "out"))
            self.assertEqual(code, 0, err)
            self.assertFalse(os.path.exists(out.strip()))
            self.assertFalse(os.path.exists(lock))

    def test_the_icons_come_back_as_they_were(self):
        for was, want in (("absent", "delete com.apple.finder CreateDesktop"),
                          ("0", "write com.apple.finder CreateDesktop -bool false"),
                          ("true", "write com.apple.finder CreateDesktop -bool true")):
            with tempfile.TemporaryDirectory() as d:
                lock = self.lock(d, os.getpid())
                with open(os.path.join(lock, "icons"), "w") as f:
                    f.write(was + "\n")
                code, out, err = self.bash('defaults() { echo "defaults $*"; }\nkillall() { :; }\nsleep() { :; }\n'
                                           "desk_icons_restore", DESK_LOCK=lock)
                self.assertEqual(code, 0, err)
                self.assertIn("defaults " + want, out, was)
                self.assertFalse(os.path.exists(os.path.join(lock, "icons")))

    def test_the_crop_is_in_pixels(self):
        code, out, err = self.bash("desk_crop 100 80 1120 700 2")
        self.assertEqual((code, out.strip()), (0, "crop=2240:1400:200:160"), err)

    def test_the_frames_of_the_progress_file(self):
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "capture.progress")
            code, out, _ = self.bash('desk_progress_frames "$P"', P=p)
            self.assertEqual((code, out.strip()), (0, "0"))
            with open(p, "w") as f:
                f.write("frame=1\nfps=0.00\nprogress=continue\nframe=4\nfps=60.0\nprogress=continue\n")
            code, out, err = self.bash('desk_progress_frames "$P"', P=p)
            self.assertEqual((code, out.strip()), (0, "4"), err)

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
        self.assertEqual(faults("60/1", "720", "12.0"), [])
        self.assertEqual(faults("60/1", "740", "12.0"), [])
        self.assertEqual(faults("30/1", "720", "12.0"), ["the master is 30/1 fps, not 60/1"])
        # A capture that stopped early: the clock ran 12 s, the master has 8 s.
        self.assertEqual(faults("60/1", "480", "12.0"), ["the master has 480 frames, 720 expected (12.0 s at 60 fps)"])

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
DESK_REGION="100 80 1120 700" DESK_SCALE=2 DESK_APP_REV=abc1234+ TAKE_FOCUS=""
desk_facts /x/clip.mp4 /x/strip.png 12.0 360 358400 "60/1 721 12.02 721 41 2"
desk_facts /x/clip.mp4 /x/strip.png 12.0 300 358400 ""
""")
        self.assertEqual(code, 0, err)
        self.assertIn("Length: 12.0 s. Size: 350 KB (budget 400 KB).", out)
        self.assertIn("Frames: 360, 360 expected (12.0 s at 30 fps).", out)
        self.assertIn("Master: 60/1 fps, 721 frames in 12.02 s of the clock. The screen gave no new frame for 41 of them;"
                      " the capture dropped 2.", out)
        self.assertIn("Frame: 100 80 1120 700 points at scale 2. App: the Debug build of abc1234+.", out)
        self.assertIn("Frames: 300, 360 expected (12.0 s at 30 fps): FRAMES ARE MISSING.", out)
        self.assertIn("(none: the whole frame)", out)


@unittest.skipUnless(shutil.which("bash") and shutil.which("perl") and shutil.which("ffmpeg")
                     and shutil.which("ffprobe"), "needs bash, perl and ffmpeg")
class EncodeTests(unittest.TestCase):
    """desk_encode on a synthetic master: 60 fps, a frame of 1120x700 points
    at scale 2, and a focus timeline in points of the frame. It goes through
    vm/zoom.py, and makes the strip and the facts."""

    def test_the_clip_the_strip_and_the_facts(self):
        with tempfile.TemporaryDirectory() as d:
            master = os.path.join(d, "take.mov")
            subprocess.run(["ffmpeg", "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i",
                            "color=c=0x282828:s=2240x1400:r=60:d=6,drawbox=x=400:y=200:w=600:h=400:c=0xFF0000:t=fill",
                            "-c:v", "libx264", "-pix_fmt", "yuv420p", master], check=True)
            run = subprocess.run(["bash", "-c", """
source "$LIB"
DESK_OUT="$D" DESK_MASTER="$D/take.mov" DESK_SCALE=2 DESK_REGION="100 80 1120 700" DESK_APP_REV=abc1234
TAKE_FOCUS="$D/take.focus.jsonl"
printf '%s\\n' '{"t": 0, "rect": "full"}' '{"t": 1.2, "rect": [300, 180, 300, 200], "ease": 1.4}' \\
  '{"t": 3.8, "rect": "full", "ease": 1.4}' >"$TAKE_FOCUS"
echo "60/1 360 6.00 360 0 0" >"$D/master.facts"
desk_encode 0 5.4
"""], capture_output=True, text=True, env=dict(os.environ, LIB=LIB, D=d))
            self.assertEqual(run.returncode, 0, run.stderr)
            self.assertTrue(os.path.getsize(os.path.join(d, "clip.mp4")) > 0)
            strip = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "csv=p=0",
                                    os.path.join(d, "strip.png")], capture_output=True, text=True).stdout.strip()
            self.assertEqual(strip, "1680,700")  # 3x2 frames of 560x350
            self.assertIn("Frames: 162, 162 expected (5.4 s at 30 fps).", run.stdout)
            self.assertIn("Master: 60/1 fps, 360 frames in 6.00 s of the clock", run.stdout)
            self.assertIn('{"t": 1.2, "rect": [300, 180, 300, 200], "ease": 1.4}', run.stdout)


if __name__ == "__main__":
    unittest.main()
