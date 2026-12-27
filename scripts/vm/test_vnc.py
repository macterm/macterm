"""Unit tests of vnc.py: python3 -m unittest discover -s scripts/vm

They need no VM and no vncdotool: a fake client records the calls. Only
RealClientTests uses the vncdotool of the tool's venv, and a server of its own.
"""
import os
import queue
import socket
import subprocess
import tempfile
import threading
import time
import types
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


class CommandTests(unittest.TestCase):
    def test_a_command_is_a_list_of_steps(self):
        for command, args, steps in [
            ("key", ["cmd-t", "pagedown"], [("key", ("cmd-t", "pagedown"))]),
            ("type", ["a b"], [("type", ("a b",))]),
            ("type", ["ls", "--enter"], [("type", ("ls",)), ("key", ("enter",))]),
            ("click", ["1", "2"], [("click", (2, 4, False))]),
            ("click", ["1", "2", "double"], [("click", (2, 4, True))]),
            ("shot", ["a b.png"], [("shot", ("a b.png",))]),
        ]:
            self.assertEqual(vnc.command_steps(command, args), steps)

    def test_an_unknown_key_is_an_error_with_the_names(self):
        for chord in ["pagedwn", "cmd-comm", "cmd-shift-super"]:
            with self.assertRaises(ValueError) as e:
                vnc.command_steps("key", ["enter", chord])
            self.assertIn("unknown key %r" % chord.split("-")[-1], str(e.exception))
            self.assertIn("pagedown", str(e.exception))
        with self.assertRaises(ValueError):
            vnc.parse_steps(["key pagedwn"])

    def test_an_unknown_modifier_is_an_error_with_the_modifiers(self):
        with self.assertRaises(ValueError) as e:
            vnc.command_steps("key", ["option-left"])
        self.assertIn("(cmd, shift, ctrl)", str(e.exception))

    def test_wrong_arguments_are_an_error(self):
        for command, args in [("key", []), ("type", []), ("type", ["a", "--entr"]), ("click", ["1"]),
                              ("click", ["1", "x"]), ("click", ["1", "2", "triple"]), ("shot", []), ("jump", [])]:
            with self.assertRaises(ValueError):
                vnc.command_steps(command, args)

    def test_key_names(self):
        for chord, key in [("pageup", "rmeta"), ("PageDown", "ralt"), ("home", "rctrl"), ("end", "rshift"),
                           ("enter", "enter"), ("delete", "bsp"), ("forwarddelete", "del"), ("f5", "f5"),
                           ("comma", ","), ("-", "-"), ("?", "/")]:
            self.assertEqual(vnc.chord_keys(chord), ([], key))
        self.assertEqual(vnc.chord_keys("cmd-comma"), (["alt"], ","))
        self.assertEqual(vnc.chord_keys("cmd--"), (["alt"], "-"))


class FakeFailure:
    def __init__(self, error):
        self.error = error


class FakeDeferred:
    def addErrback(self, callback):
        pass

    def callback(self, result):
        self.result = result


class FakeApi:
    """vncdotool.api with one FakeClient. `closes`: does disconnect close it?"""
    def __init__(self, client, closes=True):
        self.client = client
        self.closes = closes
        self.stopped = False
        client.queue = queue.Queue()
        client.factory = types.SimpleNamespace(_disconnect_callbacks=[], deferred=FakeDeferred())
        client.protocol = "protocol"
        self.reactor = types.SimpleNamespace(callFromThread=lambda call, *args: call(*args))
        client.disconnect = self.disconnect

    def connect(self, server, password, timeout):
        self.client.timeout = timeout
        return self.client

    def lose(self):
        for callback in self.client.factory._disconnect_callbacks:
            callback(FakeFailure(None))

    def disconnect(self):
        self.client.calls.append(("disconnect", self.client.timeout))
        if self.closes:
            self.lose()

    def shutdown(self):
        self.stopped = True


class DriveTests(unittest.TestCase):
    def drive(self, api, text="key enter"):
        try:
            vnc.drive(api, "5901", "secret", vnc.parse_steps(text.splitlines()))
        finally:
            self.assertTrue(api.stopped)

    def test_every_wait_has_a_limit(self):
        api = FakeApi(FakeClient())
        self.drive(api)
        self.assertEqual(api.client.calls, [("keyPress", "enter"), ("disconnect", vnc.CLOSE_TIMEOUT)])

    def test_no_answer_is_an_error_and_does_not_wait_for_disconnect(self):
        client = FakeClient()

        def no_answer(file):
            raise TimeoutError("Timeout while waiting for client response")
        client.captureScreen = no_answer
        with self.assertRaises(TimeoutError) as e:
            self.drive(FakeApi(client), "down cmd\nshot a.png")
        self.assertIn("did not answer in 30 s", str(e.exception))
        self.assertEqual(client.calls, [("keyDown", "alt"), ("keyUp", "alt")])
        self.assertEqual(client.timeout, vnc.CLOSE_TIMEOUT)
        self.assertEqual(client.factory.deferred.result, "protocol")

    def test_a_connection_lost_before_the_end_is_an_error(self):
        client = FakeClient()
        api = FakeApi(client)
        client.keyPress = lambda key: api.lose()
        with self.assertRaises(ConnectionError):
            self.drive(api)
        self.assertEqual(client.calls, [])
        # A command that waits gets the error at once.
        self.assertIsInstance(client.queue.get_nowait().error, ConnectionError)

    def test_a_connection_that_does_not_close_is_an_error(self):
        with self.assertRaises(ConnectionError):
            self.drive(FakeApi(FakeClient(), closes=False))


PYTHON = os.path.expanduser("~/.local/share/macterm-vm/venv/bin/python")


@unittest.skipUnless(os.path.exists(PYTHON), "no venv of the VM tool on this machine")
class RealClientTests(unittest.TestCase):
    """vnc.py with the real vncdotool ends for each server that is not there."""

    def run_against(self, serve, *args, steps=""):
        """Run vnc.py against serve(connection), with an answer limit of 1 s."""
        with socket.socket() as server, tempfile.NamedTemporaryFile("w", suffix="vnc") as password:
            password.write("secret\n")
            password.flush()
            server.bind(("127.0.0.1", 0))
            port = str(server.getsockname()[1])

            def answer():
                with server.accept()[0] as connection:
                    serve(connection)
            if serve:
                server.listen()
                thread = threading.Thread(target=answer, daemon=True)
                thread.start()
            else:
                server.close()
            code = "import sys, vnc; vnc.ANSWER_TIMEOUT = 1; vnc.CLOSE_TIMEOUT = 1; vnc.main()"
            result = subprocess.run([PYTHON, "-c", code, port, password.name, *args], timeout=20, input=steps,
                                    cwd=os.path.dirname(os.path.abspath(vnc.__file__)),
                                    stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
            if serve:
                thread.join(5)
            return result

    def fails(self, serve, message, *args, steps=""):
        result = self.run_against(serve, *(args or ("key", "enter")), steps=steps)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn(message, result.stderr)
        self.assertEqual(result.stderr.count("\n"), 1, result.stderr)

    @staticmethod
    def greet(connection):
        """The start of a session with no password and a 1x1 screen."""
        connection.sendall(b"RFB 003.008\n")
        connection.recv(12)
        connection.sendall(b"\x01\x01")
        connection.recv(1)
        connection.sendall(b"\0\0\0\0")
        connection.recv(1)
        connection.sendall(b"\0\x01\0\x01" + b"\x20\x18\0\x01\0\xff\0\xff\0\xff\0\x08\x10\0\0\0" + b"\0\0\0\0")

    def test_no_server(self):
        self.fails(None, "refused")

    def test_a_server_that_says_nothing(self):
        self.fails(lambda connection: time.sleep(4), "did not answer")

    def test_a_server_that_closes_at_once(self):
        self.fails(lambda connection: connection.close(), vnc.LOST)

    def test_a_screenshot_with_no_answer(self):
        def serve(connection):
            self.greet(connection)
            time.sleep(4)
        self.fails(serve, "did not answer", "shot", "/dev/null")

    def test_a_connection_lost_during_a_screenshot(self):
        def serve(connection):
            self.greet(connection)
            time.sleep(0.3)
            connection.close()
        self.fails(serve, vnc.LOST, "shot", "/dev/null")

    def recorder(self, got):
        """A server that answers no screenshot and records all that it gets."""
        def serve(connection):
            self.greet(connection)
            while True:
                data = connection.recv(4096)
                if not data:
                    return
                got.append(data)
        return serve

    def test_held_keys_are_released_after_a_failed_screenshot(self):
        got = []
        self.fails(self.recorder(got), "did not answer", "steps", steps="down cmd\ndown shift\nshot a.png\n")
        # Key up of left Shift (0xffe1), then of left Command (0xffe9).
        self.assertIn(b"\x04\0\0\0\0\0\xff\xe1\x04\0\0\0\0\0\xff\xe9", b"".join(got))

    def test_held_keys_do_not_slow_the_error_of_a_lost_connection(self):
        def serve(connection):
            self.greet(connection)
            time.sleep(0.3)
            connection.close()
        start = time.monotonic()
        self.fails(serve, vnc.LOST, "steps", steps="down cmd\ndown shift\ndown ctrl\nshot a.png\n")
        self.assertLess(time.monotonic() - start, 2.5)

    def test_a_key_goes_to_a_server_that_answers(self):
        got = []
        result = self.run_against(self.recorder(got), "key", "pagedown")
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        # Key down and key up of right Command (keysym 0xffea).
        self.assertIn(b"\x04\x01\0\0\0\0\xff\xea\x04\0\0\0\0\0\xff\xea", b"".join(got))


if __name__ == "__main__":
    unittest.main()
