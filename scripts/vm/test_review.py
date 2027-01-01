"""Unit tests of review.py: python3 -m unittest discover -s scripts/vm

They need no VM: a fake VM answers the shell commands and records the steps.
SheetTests needs Pillow (the venv of the tool) and is skipped without it.
"""
import json
import os
import re
import tempfile
import unittest

import review

SCHEMA = review.schema_keys()


class FakeVM:
    """Answers ssh commands from a list of (pattern, code, output)."""

    def __init__(self, answers=(), run_dir=None):
        self.answers = list(answers)
        self.commands = []
        self.steps_run = []
        self.vm, self.slot = "vm", "1"
        self.run_dir = run_dir or tempfile.mkdtemp()
        self.app = "Macterm Debug"
        self.on_steps = None
        self.files = {}

    def ssh(self, command, stdin=None, check=True, timeout=120):
        self.commands.append((command, stdin))
        for pattern, code, out in self.answers:
            if re.search(pattern, command):
                if callable(out):
                    out = out()
                if check and code != 0:
                    raise review.Failure("in the VM, %s: %s" % (command, out))
                return code, out
        return 0, ""

    def steps(self, lines):
        self.steps_run.append(lines)
        for line in lines:
            if line.startswith("shot "):
                open(line[5:], "w").close()
        if self.on_steps:
            self.on_steps(lines)

    def stream(self, command, path):
        self.stream_path = path
        open(path, "w").close()
        return FakeProcess()


class FakeProcess:
    def terminate(self):
        pass

    def wait(self):
        pass


class Clock:
    def __init__(self):
        self.now = 0.0

    def __call__(self):
        return self.now

    def sleep(self, seconds):
        self.now += seconds


class SetTests(unittest.TestCase):
    def test_a_key_by_its_name_or_its_section(self):
        lines, system = review.parse_settings(["font-size=28", "terminal.cursor-shape=bar"], SCHEMA)
        self.assertEqual(lines, [("terminal", "font-size", "28"), ("terminal", "cursor-shape", '"bar"')])
        self.assertEqual(system, {})

    def test_theme_sets_the_light_and_the_dark_theme(self):
        lines, _ = review.parse_settings(["theme=Catppuccin Mocha"], SCHEMA)
        self.assertEqual(lines, [("terminal", "light-theme", '"Catppuccin Mocha"'),
                                 ("terminal", "dark-theme", '"Catppuccin Mocha"')])

    def test_appearance_and_language_are_not_in_the_file(self):
        lines, system = review.parse_settings(["appearance=dark", "language=zh-Hans"], SCHEMA)
        self.assertEqual((lines, system), ([], {"appearance": "dark", "language": "zh-Hans"}))

    def test_an_empty_value_removes_the_key(self):
        self.assertEqual(review.parse_settings(["cursor-shape="], SCHEMA)[0], [("terminal", "cursor-shape", None)])

    def test_a_bad_setting_is_an_error_before_any_change(self):
        for word, text in [("font-sise=3", "not a setting"), ("font-size=big", "takes number"),
                           ("font-size=2", "takes 4 to 128"), ("cursor-shape=round", "block, bar, underline"),
                           ("appearance=grey", "dark or light"), ("language=k o", "language code"),
                           ("font-size", "key=value"), ("=1", "key=value"), ("cursor-blink=yes", "takes boolean")]:
            with self.subTest(word=word):
                with self.assertRaises(review.Failure) as e:
                    review.parse_settings([word], SCHEMA)
                self.assertIn(text, str(e.exception))


class YamlTests(unittest.TestCase):
    FILE = "# head\nversion: 1\ngeneral:\n  auto-tile: true\nterminal:\n  font-size: 13\n  cursor-blink: false\n"

    def test_changes_a_key_in_place(self):
        self.assertEqual(review.update_yaml(self.FILE, [("terminal", "font-size", "28")]),
                         self.FILE.replace("font-size: 13", "font-size: 28"))

    def test_adds_a_key_at_the_end_of_its_section(self):
        self.assertEqual(review.update_yaml(self.FILE, [("general", "confirm-close", '"never"')]),
                         self.FILE.replace("auto-tile: true\n", 'auto-tile: true\n  confirm-close: "never"\n'))

    def test_adds_a_section(self):
        self.assertTrue(review.update_yaml(self.FILE, [("animations", "splits", "false")])
                        .endswith("cursor-blink: false\nanimations:\n  splits: false\n"))

    def test_an_empty_file_gets_a_version(self):
        self.assertEqual(review.update_yaml("", [("terminal", "font-size", "20")]),
                         "version: 1\nterminal:\n  font-size: 20\n")

    def test_removes_a_key_and_a_section_with_no_key(self):
        text = review.update_yaml(self.FILE, [("terminal", "font-size", None)])
        self.assertNotIn("font-size", text)
        text = review.update_yaml(text, [("terminal", "cursor-blink", None), ("general", "nothing", None)])
        self.assertEqual(text, "# head\nversion: 1\ngeneral:\n  auto-tile: true\n")

    def test_refuses_what_it_cannot_edit_safely(self):
        for text, line in [("terminal: {font-size: 3}\n", ("terminal", "font-size", "4")),
                           ("keys:\n  passthrough:\n    - vim\n", ("keys", "passthrough", '"x"'))]:
            with self.subTest(text=text):
                with self.assertRaises(review.Failure):
                    review.update_yaml(text, [line])


class AppTests(unittest.TestCase):
    def test_starts_the_app_and_waits_for_its_cli(self):
        answers = iter([(1, "no server"), (2, "Server x"), (0, "Macterm Debug 1\nServer y")])
        vm = FakeVM([("status$", 0, None)])
        vm.ssh = self.wrap(vm, answers)
        clock = Clock()
        self.assertIn("Server y", review.start_app(vm, sleep=clock.sleep, clock=clock))
        commands = [c for c, _ in vm.commands]
        self.assertTrue(commands[1].startswith("pkill -x 'Macterm Debug'"))
        self.assertEqual(commands[2], "open -n ~/Applications/'Macterm Debug'.app")

    def wrap(self, vm, answers):
        plain = vm.ssh

        def ssh(command, stdin=None, check=True, timeout=120):
            if command.endswith(" status"):
                vm.commands.append((command, stdin))
                return next(answers)
            return plain(command, stdin, check, timeout)
        return ssh

    def test_an_app_that_does_not_answer_is_an_error_with_its_text(self):
        vm = FakeVM([(r" status$", 2, "Is Macterm running?")])
        clock = Clock()
        with self.assertRaises(review.Failure) as e:
            review.start_app(vm, sleep=clock.sleep, clock=clock)
        self.assertIn("did not start in 60 s: Is Macterm running?", str(e.exception))

    def test_an_app_that_is_not_installed(self):
        vm = FakeVM([("^test -d", 1, "")])
        with self.assertRaises(review.Failure) as e:
            review.start_app(vm, "Other")
        self.assertIn("no Other.app", str(e.exception))
        self.assertEqual(vm.app, "Other")

    def test_the_name_stays_for_the_later_verbs(self):
        vm = review.VM({"VM_SELF": "vm", "VM_SLOT": "1", "VM_RUN": tempfile.mkdtemp()})
        self.assertEqual(vm.app, "Macterm Debug")
        vm.app = "Macterm"
        self.assertEqual(review.VM({"VM_SELF": "vm", "VM_SLOT": "1", "VM_RUN": vm.run_dir}).app, "Macterm")


class ApplyTests(unittest.TestCase):
    def test_writes_the_file_in_one_step(self):
        vm = FakeVM([("^cat ~", 0, "version: 1\n")])
        self.assertFalse(review.apply_settings(vm, ["font-size=20"], SCHEMA, sleep=lambda s: None))
        command, stdin = vm.commands[-1]
        self.assertIn("mv ~/.config/macterm/.settings.new ~/.config/macterm/settings.yaml", command)
        self.assertEqual(stdin, "version: 1\nterminal:\n  font-size: 20\n")

    def test_no_write_when_nothing_changes(self):
        vm = FakeVM([("^cat ~", 0, "version: 1\nterminal:\n  font-size: 20\n")])
        review.apply_settings(vm, ["font-size=20"], SCHEMA, sleep=lambda s: None)
        self.assertFalse(any("mv " in c for c, _ in vm.commands))

    def test_the_debug_app_has_its_own_file(self):
        vm = FakeVM([("CFBundleIdentifier", 0, "com.thdxg.macterm.debug\n")])
        review.apply_settings(vm, ["font-size=20"], SCHEMA, sleep=lambda s: None)
        self.assertTrue(vm.commands[-1][0].endswith("mv ~/.config/macterm/.settings.new ~/.config/macterm/settings.debug.yaml"))

    def test_dark_opens_the_app_again_only_when_it_changes(self):
        vm = FakeVM([("^defaults read -g", 1, "does not exist"), ("^pgrep", 0, "")])
        restarts = []
        review.start_app, old = (lambda vm, name=None, sleep=None: restarts.append(name)), review.start_app
        try:
            self.assertTrue(review.apply_settings(vm, ["appearance=dark"], SCHEMA))
            self.assertIn("defaults write -g AppleInterfaceStyle Dark", [c for c, _ in vm.commands])
            self.assertEqual(restarts, ["Macterm Debug"])
            vm = FakeVM([("^defaults read -g", 0, "Dark")])
            self.assertFalse(review.apply_settings(vm, ["appearance=dark"], SCHEMA))
        finally:
            review.start_app = old

    def test_language_goes_to_the_domain_of_the_app(self):
        vm = FakeVM([("CFBundleIdentifier", 0, "com.thdxg.macterm.debug\n"),
                     ("AppleLanguages$", 0, '(\n    en\n)\n'), ("^pgrep", 1, "")])
        self.assertTrue(review.apply_settings(vm, ["language=ko"], SCHEMA))
        self.assertIn("defaults write com.thdxg.macterm.debug AppleLanguages -array ko", [c for c, _ in vm.commands])


class SettingsTests(unittest.TestCase):
    WINDOW = [{"owner": "Macterm Debug", "layer": 0, "x": 300, "y": 100, "w": 630, "h": 600}]

    def vm(self, key=True, panes=("Appearance",)):
        terminals = [{"focused": True}] * (1 if key else 2)
        vm = FakeVM([("^pgrep", 0, ""), ("window list --json", 0, json.dumps({"windows": terminals})),
                     ("^osascript", 0, json.dumps(self.WINDOW * 2))])
        order = iter(panes)

        def on_steps(steps):
            if steps == ["key down"]:
                pane = next(order, None)
                if pane:
                    with open(vm.stream_path, "a") as log:
                        log.write("Macterm Debug: [SettingsPaneTimer] pane %s opened in 20 ms\n" % pane)
        vm.on_steps = on_steps
        return vm

    def test_opens_a_pane_row_by_row_and_checks_the_log(self):
        vm = self.vm(panes=("Appearance", "Animations", "Quick Terminal"))
        clock = Clock()
        window = review.open_settings(vm, "quick terminal", sleep=clock.sleep, clock=clock)
        self.assertEqual(window["x"], 300)
        self.assertEqual(vm.steps_run[0], ["key cmd-,"])
        self.assertEqual(vm.steps_run[1][0], "click 360 168")
        self.assertEqual(vm.steps_run[2:], [["key down"]] * 3)

    def test_a_late_line_of_the_click_does_not_count_as_a_down(self):
        vm = self.vm(panes=("Appearance", "Animations"))
        step = vm.on_steps

        def on_steps(lines):
            if lines[0].startswith("click"):
                # The pane before was Updates: the click opens General.
                with open(vm.stream_path, "a") as log:
                    log.write("pane General opened in 30 ms\n")
            step(lines)
        vm.on_steps = on_steps
        clock = Clock()
        review.open_settings(vm, "Animations", sleep=clock.sleep, clock=clock)
        self.assertEqual(vm.steps_run[2:], [["key down"]] * 2)

    def test_a_pane_that_does_not_open_is_an_error(self):
        vm = self.vm(panes=("Appearance",))
        clock = Clock()
        with self.assertRaises(review.Failure) as e:
            review.open_settings(vm, "Widgets", sleep=clock.sleep, clock=clock)
        self.assertIn("no pane opened after Appearance", str(e.exception))

    def test_settings_that_does_not_come_to_the_front_is_an_error(self):
        clock = Clock()
        with self.assertRaises(review.Failure) as e:
            review.open_settings(self.vm(key=False), "Appearance", sleep=clock.sleep, clock=clock)
        self.assertEqual(str(e.exception), "Settings did not open")

    def test_an_unknown_pane_names_the_panes(self):
        with self.assertRaises(review.Failure) as e:
            review.open_settings(self.vm(), "Fonts")
        self.assertIn("General, Appearance", str(e.exception))

    def test_general_is_the_click_alone(self):
        vm = self.vm()
        clock = Clock()
        review.open_settings(vm, "General", sleep=clock.sleep, clock=clock)
        self.assertEqual(len(vm.steps_run), 2)


class KeyTests(unittest.TestCase):
    def run_key(self, key):
        class Result:
            returncode, stdout, stderr = 0, key + "\n", ""
        return lambda *a, **k: Result()

    def test_the_same_key_passes_and_is_named(self):
        vm = FakeVM([(" status$", 0, "Macterm Debug 1.34 (pid 3)\nServer 1.0.1+thdxg.abc123 (pid 4)\n")])
        self.assertIn("server key abc123", review.keycheck(vm, "/co", run=self.run_key("abc123")))

    def test_another_key_is_an_error_with_both(self):
        vm = FakeVM([(" status$", 0, "Server 1.0.1+thdxg.old999 (pid 4)\n")])
        with self.assertRaises(review.Failure) as e:
            review.keycheck(vm, "/co", run=self.run_key("abc123"))
        self.assertIn("old999", str(e.exception))
        self.assertIn("abc123", str(e.exception))

    def test_no_server_line(self):
        vm = FakeVM([(" status$", 2, "Is Macterm running?")])
        with self.assertRaises(review.Failure):
            review.keycheck(vm, "/co", run=self.run_key("abc123"))


class PlanTests(unittest.TestCase):
    def test_host_steps_split_the_vnc_steps(self):
        blocks = review.parse_plan(["settings Quick Terminal\n", "key down\n", "shot a.png\n",
                                    "set font-size=20\n", "# note\n", "shot b.png\n"])
        self.assertEqual([(k, b) for k, b, _ in blocks], [
            ("settings", ["Quick Terminal"]), ("vnc", [(2, "key down"), (3, "shot a.png")]),
            ("set", ["font-size=20"]), ("vnc", [(5, "# note"), (6, "shot b.png")])])

    def test_a_bad_line_names_its_number(self):
        with self.assertRaises(ValueError) as e:
            review.parse_plan(["settings General", "key enter", "set font-size=3", "jump"])
        self.assertIn("line 4", str(e.exception))
        with self.assertRaises(review.Failure) as e:
            review.parse_plan(["key enter", "settings"])
        self.assertIn("line 2", str(e.exception))

    def test_variants_first_axis_outermost(self):
        axes = review.parse_vary(["appearance=dark,light", "cursor-shape=,bar"])
        self.assertEqual(review.variants(axes), [
            ("dark-default", ["appearance=dark", "cursor-shape="]), ("dark-bar", ["appearance=dark", "cursor-shape=bar"]),
            ("light-default", ["appearance=light", "cursor-shape="]),
            ("light-bar", ["appearance=light", "cursor-shape=bar"])])

    def test_a_bad_vary(self):
        for word in ["font-size", "font-size=", "=1,2"]:
            with self.assertRaises(review.Failure):
                review.parse_vary([word])

    def test_columns(self):
        axes = review.parse_vary(["appearance=dark,light", "font-size=13,20,28"])
        self.assertEqual(review.columns_for(12, axes), 6)
        self.assertEqual(review.columns_for(9, []), 3)

    def test_shots_run_each_variant_and_name_the_pictures(self):
        out = tempfile.mkdtemp()
        plan = os.path.join(out, "plan.txt")
        with open(plan, "w") as file:
            file.write("key escape\nshot a.png\n")
        vm = FakeVM()
        applied = []
        sheets = []
        review.sheet, old = (lambda path, files, columns, box=None: sheets.append((files, columns))), review.sheet
        try:
            path, files = review.shots(vm, plan, ["appearance=dark,light", "font-size=13,28"], out,
                                       settings=lambda vm, words, schema=None: applied.append(words), schema=SCHEMA)
        finally:
            review.sheet = old
        self.assertEqual(applied, [["appearance=dark", "font-size=13"], ["appearance=dark", "font-size=28"],
                                   ["appearance=light", "font-size=13"], ["appearance=light", "font-size=28"]])
        self.assertEqual([os.path.basename(f) for f in files],
                         ["dark-13-a.png", "dark-28-a.png", "light-13-a.png", "light-28-a.png"])
        self.assertEqual(sheets, [(files, 2)])
        self.assertEqual(path, os.path.join(out, "sheet.png"))

    def test_a_bad_value_stops_before_the_first_picture(self):
        out = tempfile.mkdtemp()
        plan = os.path.join(out, "plan.txt")
        with open(plan, "w") as file:
            file.write("shot a.png\n")
        vm = FakeVM()
        with self.assertRaises(review.Failure):
            review.shots(vm, plan, ["font-size=13,huge"], out, settings=lambda *a: None, schema=SCHEMA)
        self.assertEqual(vm.steps_run, [])

    def test_a_failed_step_names_the_variant_and_the_line(self):
        out = tempfile.mkdtemp()
        plan = os.path.join(out, "plan.txt")
        with open(plan, "w") as file:
            file.write("key escape\nsettings Fonts\n")
        with self.assertRaises(review.Failure) as e:
            review.shots(FakeVM([("^pgrep", 0, "")]), plan, ["font-size=13"], out,
                         settings=lambda *a: None, schema=SCHEMA)
        self.assertIn("13, line 2: no Settings pane 'Fonts'", str(e.exception))

    def test_crop_is_in_points(self):
        self.assertEqual(review.crop_box("10,20,30,40", None), (20, 40, 80, 120))
        self.assertEqual(review.crop_box("window", {"x": 1, "y": 2, "w": 3, "h": 4}), (2, 4, 8, 12))
        self.assertIsNone(review.crop_box(None, None))
        with self.assertRaises(review.Failure):
            review.crop_box("window", None)


try:
    import PIL  # noqa: F401
except ImportError:
    PIL = None


@unittest.skipIf(PIL is None, "no Pillow: run with the venv of the tool")
class SheetTests(unittest.TestCase):
    def test_half_size_with_names(self):
        from PIL import Image
        out = tempfile.mkdtemp()
        files = []
        for i, color in enumerate(["red", "blue", "green"]):
            path = os.path.join(out, "p%d.png" % i)
            Image.new("RGB", (200, 100), color).save(path)
            files.append(path)
        review.sheet(os.path.join(out, "s.png"), files, 2, box=(0, 0, 100, 100))
        sheet = Image.open(os.path.join(out, "s.png"))
        self.assertEqual(sheet.size, (100, (50 + review.LABEL_PX) * 2))
        self.assertEqual(sheet.getpixel((10, 10)), (255, 0, 0))
        self.assertEqual(sheet.getpixel((60, 10)), (0, 0, 255))


if __name__ == "__main__":
    unittest.main()
