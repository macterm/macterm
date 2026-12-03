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
across steps (the tab switcher). A key that is still down when the list ends,
or when a step fails, is released.
  down <key>            key down: cmd, shift, ctrl, or a key (tab, a, ...)
  up <key>              key up
  key <chord> ...       chords, as for `key` above
  type <text>           all text after `type `, as for `type` above
  move <x> <y>          pointer to x, y in POINTS
  click <x> <y> [double]
  wait <seconds>        a pause between steps (a beat, not a wait for state)
  shot <out.png>        a screenshot, as for `shot` above (also while a key
                        is held)
The whole list is parsed before the connection opens, so a bad line sends
no key.
"""
import sys
import time
import warnings

SHIFTED = dict(zip('~!@#$%^&*()_+{}|:"<>?', "`1234567890-=[]\\;',./"))
MODIFIERS = {"cmd": "alt", "command": "alt", "shift": "shift", "ctrl": "ctrl", "control": "ctrl"}
NAMES = {"return": "enter", "esc": "esc", "escape": "esc", "space": "space", "tab": "tab",
         "delete": "bsp", "backspace": "bsp", "up": "up", "down": "down", "left": "left", "right": "right"}


def press_char(client, char):
    base = SHIFTED.get(char) or (char.lower() if char.isupper() else None)
    if base is None:
        client.keyPress("space" if char == " " else char)
        return
    client.keyDown("shift")
    client.keyPress(base)
    client.keyUp("shift")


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


def press_chord(client, chord):
    mods, key = chord_keys(chord)
    for m in mods:
        client.keyDown(m)
    client.keyPress(key)
    for m in reversed(mods):
        client.keyUp(m)


def key_name(name):
    """The server's name for one key of a `down` or `up` step."""
    low = name.lower()
    if low in MODIFIERS:
        return MODIFIERS[low]
    if low in NAMES:
        return NAMES[low]
    if len(name) == 1:
        return SHIFTED.get(name) or low
    return name


def points(x, y):
    return int(float(x) * 2), int(float(y) * 2)


def parse_steps(lines):
    """Turn step lines into a list of (verb, args). Raises ValueError with the
    line number for the first bad line."""
    steps = []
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
                if len(words) != 2:
                    raise ValueError("move takes x y")
                steps.append((verb, points(*words)))
            elif verb == "click":
                if len(words) not in (2, 3) or words[2:] not in ([], ["double"]):
                    raise ValueError("click takes x y [double]")
                steps.append((verb, points(*words[:2]) + (len(words) == 3,)))
            elif verb == "wait":
                if len(words) != 1 or float(words[0]) < 0:
                    raise ValueError("wait takes seconds")
                steps.append((verb, (float(words[0]),)))
            elif verb == "shot":
                if len(words) != 1:
                    raise ValueError("shot takes one file")
                steps.append((verb, (words[0],)))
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


def run_steps(client, steps, sleep=time.sleep):
    held = []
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
                    press_chord(client, chord)
                    sleep(0.05)
            elif verb == "type":
                for char in args[0]:
                    press_char(client, char)
            elif verb == "move":
                client.mouseMove(*args)
            elif verb == "click":
                click(client, *args)
            elif verb == "wait":
                sleep(args[0])
            elif verb == "shot":
                client.captureScreen(args[0])
    finally:
        for key in reversed(held):
            client.keyUp(key)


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
            run_steps(client, steps)
        else:
            raise SystemExit("unknown command %s" % command)
    finally:
        client.disconnect()
        api.shutdown()


if __name__ == "__main__":
    main()
