"""Drive the macterm VM's screen over Tart's VNC server.

Usage: vnc.py <port> <password-file> <command> [args]
  shot <out.png>              full screenshot, framebuffer pixels (2x points)
  type <text> [--enter]       types text; Shift is pressed explicitly
  key <chord> [<chord> ...]   e.g. enter, escape, cmd-n, cmd-shift-p, ctrl-c
  click <x> <y> [double]      x, y in screen POINTS (half the screenshot pixels)
  steps [<file>]              run a list of steps on ONE connection (stdin
                              when there is no file); see STEPS below

Tart's server drops the Shift that a client implies for `A` or `~`, so every
Shift character goes as Shift down, the key, Shift up. Command is vncdotool's
`alt` key name on this server; `cmd-` in a chord maps to it.

STEPS: one step on each line. A blank line or a line that starts with `#` is
skipped. Every key down stays down until its `up`, so a modifier can be held
across steps (the tab switcher). A `key` or `type` step does not release a
modifier that the list holds. A key or the mouse button that is still down
when the list ends, or when a step fails, is released.
  down <key>            key down: cmd, shift, ctrl, a name (tab, enter, ...) or
                        one character
  up <key>              key up
  key <chord> ...       chords, as for `key` above
  type <text>           all text after `type `, as for `type` above
  move <x> <y> [<s>]    pointer to x, y in POINTS; with <s> seconds (at most
                        600), along a line in 50 ms steps
  mdown, mup            left button down, up at the pointer; a move while it
                        is down is a drag
A new connection's pointer is at 0, 0 (the Apple menu), so `mdown`, `mup`
and a `move` with seconds need an earlier `move` or `click` in the list.
  click <x> <y> [double]
  wait <seconds>        a pause between steps (a beat, not a wait for state)
  shot <out.png>        a screenshot, as for `shot` above (also while a key
                        is held); the file is all text after `shot `
  run <command>         a shell command on the host (e.g. `macterm-vm -s 1
                        ssh ...`), while keys and the button stay down; a
                        command that fails or runs for more than 120 s stops
                        the list
The whole list is parsed before the connection opens, so a bad line sends
no key.
"""
import math
import subprocess
import sys
import time
import warnings

SHIFTED = dict(zip('~!@#$%^&*()_+{}|:"<>?', "`1234567890-=[]\\;',./"))
MODIFIERS = {"cmd": "alt", "command": "alt", "shift": "shift", "ctrl": "ctrl", "control": "ctrl"}
NAMES = {"return": "enter", "esc": "esc", "escape": "esc", "space": "space", "tab": "tab",
         "delete": "bsp", "backspace": "bsp", "up": "up", "down": "down", "left": "left", "right": "right"}


def press_char(client, char, held=()):
    base = SHIFTED.get(char) or (char.lower() if char.isupper() else None)
    if base is None:
        client.keyPress("space" if char == " " else char)
        return
    with_keys(client, ["shift"], base, held)


def with_keys(client, mods, key, held):
    """Press key with mods down. A modifier that a step list holds stays down."""
    pressed = [m for m in mods if m not in held]
    for m in pressed:
        client.keyDown(m)
    client.keyPress(key)
    for m in reversed(pressed):
        client.keyUp(m)


def chord_keys(chord):
    """Split a chord into (modifier key names, key name). Raises ValueError."""
    parts = chord.split("-")
    # A chord that ends in "-" is the minus key: cmd-- is Command and minus.
    if chord.endswith("--"):
        parts = parts[:-2] + ["-"]
    try:
        mods = [MODIFIERS[p.lower()] for p in parts[:-1]]
    except KeyError as e:
        raise ValueError("unknown modifier %s in %r" % (e, chord))
    key = parts[-1]
    if not key:
        raise ValueError("no key in %r" % chord)
    key = NAMES.get(key.lower(), key)
    if len(key) == 1:
        key = SHIFTED.get(key) or key.lower()
    return mods, key


def press_chord(client, chord, held=()):
    mods, key = chord_keys(chord)
    with_keys(client, mods, key, held)


def key_name(name):
    """The server's name for one key of a `down` or `up` step: a modifier
    (cmd, shift, ctrl), a name of NAMES, or one character. Raises ValueError,
    so a misspelled key fails before the connection opens."""
    low = name.lower()
    if low in MODIFIERS:
        return MODIFIERS[low]
    if low in NAMES:
        return NAMES[low]
    if len(name) == 1:
        return SHIFTED.get(name) or low
    raise ValueError("unknown key %r (cmd, shift, ctrl, %s, or one character)" % (name, ", ".join(sorted(NAMES))))


def points(x, y):
    return int(float(x) * 2), int(float(y) * 2)


GLIDE_STEP = 0.05
MAX_SECONDS = 600
RUN_TIMEOUT = 120


def seconds(word, what):
    value = float(word)
    if not math.isfinite(value) or not 0 <= value <= MAX_SECONDS:
        raise ValueError("%s takes seconds, 0 to %d" % (what, MAX_SECONDS))
    return value


def run_on_host(command):
    subprocess.run(command, shell=True, check=True, stdin=subprocess.DEVNULL, timeout=RUN_TIMEOUT)


def parse_steps(lines):
    """Turn step lines into a list of (verb, args). Raises ValueError with the
    line number for the first bad line."""
    steps = []
    pointer = None
    button = False
    for number, raw in enumerate(lines, 1):
        line = raw.rstrip("\r\n")
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        verb, _, rest = line.lstrip().partition(" ")
        words = rest.split()
        try:
            if verb in ("down", "up"):
                if len(words) != 1:
                    raise ValueError("%s takes one key" % verb)
                steps.append((verb, (key_name(words[0]),)))
            elif verb == "key":
                if not words:
                    raise ValueError("key takes one chord or more")
                for chord in words:
                    chord_keys(chord)
                steps.append((verb, tuple(words)))
            elif verb == "type":
                if not rest:
                    raise ValueError("type takes text")
                steps.append((verb, (rest,)))
            elif verb == "move":
                if len(words) not in (2, 3):
                    raise ValueError("move takes x y [seconds]")
                target = points(*words[:2])
                if len(words) == 2:
                    steps.append((verb, target))
                else:
                    if pointer is None:
                        raise ValueError("move with seconds needs an earlier move or click")
                    count = max(1, round(seconds(words[2], "move") / GLIDE_STEP))
                    steps.append(("glide", (pointer, target, count)))
                pointer = target
            elif verb == "click":
                if len(words) not in (2, 3) or words[2:] not in ([], ["double"]):
                    raise ValueError("click takes x y [double]")
                pointer = points(*words[:2])
                steps.append((verb, pointer + (len(words) == 3,)))
            elif verb in ("mdown", "mup"):
                if words:
                    raise ValueError("%s takes nothing" % verb)
                if pointer is None:
                    # A new connection's pointer is at 0, 0: the Apple menu.
                    raise ValueError("%s needs an earlier move or click" % verb)
                if button == (verb == "mdown"):
                    raise ValueError("the button is already %s" % ("down" if button else "up"))
                button = verb == "mdown"
                steps.append((verb, ()))
            elif verb == "wait":
                if len(words) != 1:
                    raise ValueError("wait takes seconds")
                steps.append((verb, (seconds(words[0], "wait"),)))
            elif verb == "run":
                if not rest.strip():
                    raise ValueError("run takes a command")
                steps.append((verb, (rest.strip(),)))
            elif verb == "shot":
                if not rest.strip():
                    raise ValueError("shot takes a file")
                steps.append((verb, (rest.strip(),)))
            else:
                raise ValueError("unknown step %r" % verb)
        except ValueError as e:
            raise ValueError("line %d: %s" % (number, e))
    return steps


def click(client, x, y, double):
    client.mouseMove(x, y)
    client.mousePress(1)
    if double:
        time.sleep(0.12)
        client.mousePress(1)


def glide(client, start, end, count, sleep):
    """Move from start to end in count steps of GLIDE_STEP seconds."""
    for i in range(1, count + 1):
        sleep(GLIDE_STEP)
        client.mouseMove(*(round(a + (b - a) * i / count) for a, b in zip(start, end)))


def run_steps(client, steps, sleep=time.sleep, shell=None):
    shell = shell or run_on_host
    held = []
    button = False
    try:
        for verb, args in steps:
            if verb == "down":
                client.keyDown(args[0])
                if args[0] not in held:
                    held.append(args[0])
            elif verb == "up":
                client.keyUp(args[0])
                if args[0] in held:
                    held.remove(args[0])
            elif verb == "key":
                for chord in args:
                    press_chord(client, chord, held)
                    sleep(0.05)
            elif verb == "type":
                for char in args[0]:
                    press_char(client, char, held)
            elif verb == "move":
                client.mouseMove(*args)
            elif verb == "glide":
                glide(client, *args, sleep)
            elif verb == "click":
                click(client, *args)
            elif verb == "mdown":
                client.mouseDown(1)
                button = True
            elif verb == "mup":
                client.mouseUp(1)
                button = False
            elif verb == "wait":
                sleep(args[0])
            elif verb == "shot":
                client.captureScreen(args[0])
            elif verb == "run":
                shell(args[0])
    finally:
        # Release the button and each key, also when one release fails.
        failed = None
        if button:
            try:
                client.mouseUp(1)
            except Exception as e:  # noqa: BLE001
                failed = e
        for key in reversed(held):
            try:
                client.keyUp(key)
            except Exception as e:  # noqa: BLE001
                failed = failed or e
        if failed and sys.exc_info()[0] is None:
            raise failed


def main():
    port, password_file, command, args = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
    steps = None
    if command == "steps":
        source = open(args[0]) if args and args[0] != "-" else sys.stdin
        try:
            steps = parse_steps(source)
        except ValueError as e:
            raise SystemExit("vnc.py steps: %s" % e)
    password = open(password_file).read().split("\n")[0]
    warnings.filterwarnings("ignore")
    from vncdotool import api
    client = api.connect("127.0.0.1::%s" % port, password=password)
    try:
        if command == "shot":
            client.captureScreen(args[0])
        elif command == "type":
            for char in args[0]:
                press_char(client, char)
            if "--enter" in args[1:]:
                client.keyPress("enter")
        elif command == "key":
            for chord in args:
                press_chord(client, chord)
                time.sleep(0.05)
        elif command == "click":
            click(client, *points(args[0], args[1]), args[2:3] == ["double"])
        elif command == "steps":
            try:
                run_steps(client, steps)
            except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as e:
                raise SystemExit("vnc.py steps: %s" % e)
        else:
            raise SystemExit("unknown command %s" % command)
    finally:
        client.disconnect()
        api.shutdown()


if __name__ == "__main__":
    main()
