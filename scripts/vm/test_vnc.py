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
                    "shot", "down ctr", "down alt", "up option", "move 1 2 soon", "move 1 2 -1",
                    "move 1 2 3 4", "mdown", "mup", "move 1 2\nmdown now", "run", "run   ",
                    "move 1 1\nmove 1 2 1e308", "move 1 1\nmove 1 2 601", "move 1 1\nmup",
                    "move 1 1\nmdown\nmdown"]:
            with self.assertRaises(ValueError) as e:
                vnc.parse_steps(["key enter"] + bad.split("\n"))
            self.assertIn("line %d" % (1 + len(bad.split("\n"))), str(e.exception), bad)

    def test_a_glide_starts_at_the_last_pointer(self):
        self.assertEqual(vnc.parse_steps(["click 1 2", "move 10 2 0.2", "move 10 12 0.01"]), [
            ("click", (2, 4, False)), ("glide", ((2, 4), (20, 4), 4)), ("glide", ((20, 4), (20, 24), 1))])

    def test_a_glide_needs_a_start(self):
        with self.assertRaises(ValueError) as e:
            vnc.parse_steps(["move 1 2 0.5"])
        self.assertIn("line 1", str(e.exception))

    def test_run_keeps_the_rest_of_the_line(self):
        self.assertEqual(vnc.parse_steps(["run  macterm-vm -s 1 ssh 'a  b' "]),
                         [("run", ("macterm-vm -s 1 ssh 'a  b'",))])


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

    def test_a_drag_holds_the_button_through_small_moves(self):
        calls = run("move 0 0\nmdown\nmove 10 5 0.15\nwait 0.5\nmup\n")
        self.assertEqual(calls, [
            ("mouseMove", 0, 0), ("mouseDown", 1),
            ("sleep", 0.05), ("mouseMove", 7, 3),
            ("sleep", 0.05), ("mouseMove", 13, 7),
            ("sleep", 0.05), ("mouseMove", 20, 10),
            ("sleep", 0.5), ("mouseUp", 1)])

    def test_run_goes_between_steps_with_the_button_down(self):
        client = FakeClient()
        steps = vnc.parse_steps("move 1 1\nmdown\nrun macterm tab new\nmup\n".splitlines())
        vnc.run_steps(client, steps, shell=lambda c: client.calls.append(("shell", c)))
        self.assertEqual(client.calls, [
            ("mouseMove", 2, 2), ("mouseDown", 1), ("shell", "macterm tab new"), ("mouseUp", 1)])

    def test_a_failed_run_releases_the_button_and_keys(self):
        client = FakeClient()

        def fail(command):
            raise RuntimeError(command)
        steps = vnc.parse_steps("down cmd\nmove 1 1\nmdown\nrun false\nmup\n".splitlines())
        with self.assertRaises(RuntimeError):
            vnc.run_steps(client, steps, shell=fail)
        self.assertEqual(client.calls[-2:], [("mouseUp", 1), ("keyUp", "alt")])

    def test_a_failure_in_a_glide_releases_the_button(self):
        client = FakeClient(fail_on=("mouseMove", 4, 2))
        with self.assertRaises(RuntimeError):
            run("move 1 1\nmdown\nmove 3 1 0.1\nmup\n", client)
        self.assertEqual(client.calls[-1], ("mouseUp", 1))

    def test_a_glide_of_zero_seconds_is_one_move(self):
        self.assertEqual(run("move 1 1\nmove 5 5 0"), [("mouseMove", 2, 2), ("sleep", 0.05), ("mouseMove", 10, 10)])

    def test_a_button_still_down_at_the_end_is_released(self):
        self.assertEqual(run("move 1 1\nmdown\n")[-1], ("mouseUp", 1))

    def test_the_default_run_uses_the_host_shell(self):
        vnc.run_steps(FakeClient(), vnc.parse_steps(["run true"]))
        with self.assertRaises(vnc.subprocess.CalledProcessError):
            vnc.run_steps(FakeClient(), vnc.parse_steps(["run false"]))

    def test_click(self):
        self.assertEqual(run("click 5 6 double"), [
            ("mouseMove", 10, 12), ("mousePress", 1), ("mousePress", 1)])


if __name__ == "__main__":
    unittest.main()
