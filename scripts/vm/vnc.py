"""Drive the macterm VM's screen over Tart's VNC server.

Usage: vnc.py <port> <password-file> <command> [args]
  shot <out.png>              full screenshot, framebuffer pixels (2x points)
  type <text> [--enter]       types text; Shift is pressed explicitly
  key <chord> [<chord> ...]   e.g. enter, escape, cmd-n, cmd-shift-p, ctrl-c
  click <x> <y> [double]      x, y in screen POINTS (half the screenshot pixels)

Tart's server drops the Shift that a client implies for `A` or `~`, so every
Shift character goes as Shift down, the key, Shift up. Command is vncdotool's
`alt` key name on this server; `cmd-` in a chord maps to it.
"""
import sys
import time
import warnings

warnings.filterwarnings("ignore")
from vncdotool import api  # noqa: E402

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


def press_chord(client, chord):
    parts = chord.split("-")
    # A chord that ends in "-" is the minus key: cmd-- is Command and minus.
    if chord.endswith("--"):
        parts = parts[:-2] + ["-"]
    mods = [MODIFIERS[p.lower()] for p in parts[:-1]]
    key = parts[-1]
    key = NAMES.get(key.lower(), key)
    for m in mods:
        client.keyDown(m)
    if len(key) == 1:
        client.keyPress(SHIFTED.get(key) or key.lower())
    else:
        client.keyPress(key)
    for m in reversed(mods):
        client.keyUp(m)


def main():
    port, password_file, command, args = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
    password = open(password_file).read().split("\n")[0]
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
            x, y = int(float(args[0]) * 2), int(float(args[1]) * 2)
            client.mouseMove(x, y)
            client.mousePress(1)
            if args[2:3] == ["double"]:
                time.sleep(0.12)
                client.mousePress(1)
        else:
            raise SystemExit("unknown command %s" % command)
    finally:
        client.disconnect()
        api.shutdown()


if __name__ == "__main__":
    main()
