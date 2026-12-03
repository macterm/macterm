"""Unit tests of the step mode of vnc.py: python3 -m unittest discover -s scripts/vm

They need no VM and no vncdotool: a fake client records the calls.
"""
import unittest

import vnc


class FakeClient:
    def __init__(self, fail_on=None):
        self.calls = []
        self.fail_on = fail_on

    def __getattr__(self, name):
        def record(*args):
            self.calls.append((name,) + args)
            if self.fail_on == (name,) + args:
                raise RuntimeError("connection lost")
        return record


def run(text, client=None):
    client = client or FakeClient()
    vnc.run_steps(client, vnc.parse_steps(text.splitlines(True)), sleep=lambda s: client.calls.append(("sleep", s)))
    return client.calls


class ParseTests(unittest.TestCase):
    def test_skips_blank_lines_and_comments(self):
        self.assertEqual(vnc.parse_steps(["\n", "  # a comment\n", "key enter\n"]), [("key", ("enter",))])

    def test_command_is_the_alt_key(self):
        self.assertEqual(vnc.parse_steps(["down cmd", "up Command"]), [("down", ("alt",)), ("up", ("alt",))])

    def test_type_keeps_the_rest_of_the_line(self):
        self.assertEqual(vnc.parse_steps(["type echo  'A b'\n"]), [("type", ("echo  'A b'",))])

    def test_a_shot_file_can_have_spaces(self):
        self.assertEqual(vnc.parse_steps(["shot /tmp/a b/held.png"]), [("shot", ("/tmp/a b/held.png",))])

    def test_coordinates_are_points(self):
        self.assertEqual(vnc.parse_steps(["move 10 20.5", "click 1 2 double"]),
                         [("move", (20, 41)), ("click", (2, 4, True))])

    def test_a_bad_line_names_its_number(self):
        for bad in ["jump 1 2", "down", "down cmd shift", "key", "key hyper-a", "type",
                    "move 1", "click 1 2 triple", "wait", "wait -1", "wait soon", "wait nan", "wait inf",
                    "shot", "down ctr", "down alt", "up option"]:
            with self.assertRaises(ValueError) as e:
                vnc.parse_steps(["key enter", bad])
            self.assertIn("line 2", str(e.exception), bad)


class RunTests(unittest.TestCase):
    def test_a_held_modifier_stays_down_across_steps(self):
        calls = run("down ctrl\nkey tab\nwait 0.3\nkey tab\nup ctrl\n")
        self.assertEqual(calls, [
            ("keyDown", "ctrl"),
            ("keyPress", "tab"), ("sleep", 0.05),
            ("sleep", 0.3),
            ("keyPress", "tab"), ("sleep", 0.05),
            ("keyUp", "ctrl"),
        ])

    def test_a_chord_does_not_release_a_held_modifier(self):
        self.assertEqual(run("down cmd\nkey cmd-t\ntype A\nup cmd"), [
            ("keyDown", "alt"),
            ("keyPress", "t"), ("sleep", 0.05),
            ("keyDown", "shift"), ("keyPress", "a"), ("keyUp", "shift"),
            ("keyUp", "alt")])

    def test_a_chord_presses_and_releases_its_modifiers(self):
        self.assertEqual(run("key cmd-shift-p")[:5], [
            ("keyDown", "alt"), ("keyDown", "shift"), ("keyPress", "p"), ("keyUp", "shift"), ("keyUp", "alt")])

    def test_shift_is_sent_explicitly(self):
        self.assertEqual(run("type A~"), [
            ("keyDown", "shift"), ("keyPress", "a"), ("keyUp", "shift"),
            ("keyDown", "shift"), ("keyPress", "`"), ("keyUp", "shift")])

    def test_keys_still_down_at_the_end_are_released(self):
        self.assertEqual(run("down cmd\ndown shift\n"), [
            ("keyDown", "alt"), ("keyDown", "shift"), ("keyUp", "shift"), ("keyUp", "alt")])

    def test_keys_still_down_after_a_failure_are_released(self):
        client = FakeClient(fail_on=("mouseMove", 2, 2))
        with self.assertRaises(RuntimeError):
            run("down cmd\nmove 1 1\nup cmd\n", client)
        self.assertEqual(client.calls[-1], ("keyUp", "alt"))

    def test_every_held_key_is_released_when_one_release_fails(self):
        client = FakeClient(fail_on=("keyUp", "shift"))
        with self.assertRaises(RuntimeError):
            run("down cmd\ndown shift\n", client)
        self.assertEqual(client.calls[-1], ("keyUp", "alt"))

    def test_a_shot_while_a_key_is_held(self):
        self.assertEqual(run("down ctrl\nshot mid.png\nup ctrl"), [
            ("keyDown", "ctrl"), ("captureScreen", "mid.png"), ("keyUp", "ctrl")])

    def test_click(self):
        self.assertEqual(run("click 5 6 double"), [
            ("mouseMove", 10, 12), ("mousePress", 1), ("mousePress", 1)])


if __name__ == "__main__":
    unittest.main()
