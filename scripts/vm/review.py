"""The common steps of a UI review in the macterm VM, over `vm` and `vnc.py`.

`vm -s <n> <verb> ...` runs this file with the slot's VNC address and run
folder in the environment (VM_SELF, VM_SLOT, VM_RUN, VNC_PORT, VNC_PASSWORD).

  app [<name>]                 quit the app in the VM and open it again; waits
                               until its CLI answers. The name (default
                               "Macterm Debug") stays for the later verbs.
  set <key>=<value> ...        change settings: a key of settings.yaml (its
                               name, or section.name), theme (the light and
                               the dark theme), appearance=dark|light and
                               language=<code>|system. The app opens again when
                               appearance or language changes.
  settings <pane>              open Settings at a pane (General, Appearance, ...)
  macterm <args...>            the CLI of the app in the VM
  keycheck [<checkout>]        the server key of the VM against the build key
                               of a checkout (default: this folder's checkout)
  shots <plan> [--vary <key>=<v1>,<v2> ...] [--out <dir>] [--crop window|<x>,<y>,<w>,<h>]
                               run the plan one time for each set of values and
                               put every picture in <dir>/sheet.png at half size
  sheet <out.png> <in.png> ... [--columns <n>]

A plan is a step list of vnc.py with three more steps: `app`, `set ...` and
`settings <pane>`. Each `shot <name>` of a plan becomes <dir>/<values>-<name>.

A step that did not work stops the verb with the reason (exit 1): the app
did not start, the pane did not open, a key is not a setting.
"""
import itertools
import json
import os
import re
import shlex
import signal
import subprocess
import sys
import tempfile
import time

import vnc

HERE = os.path.dirname(os.path.abspath(__file__))
SCHEMA = os.path.join(HERE, "..", "..", "assets", "settings.schema.json")
# The Debug app has its own file (SettingsFileLocation.debugFilename).
SETTINGS_FILES = {False: "settings.yaml", True: "settings.debug.yaml"}
DEFAULT_APP = "Macterm Debug"
# Settings → its sidebar, in order (SettingsPane.visible). Intelligence shows
# only where Apple Intelligence runs: the VM asks the app.
PANES = ["General", "Appearance", "Animations", "Intelligence", "Quick Terminal", "Widgets",
         "Password Manager", "Extensions", "Keymaps", "Updates"]
START_SECONDS = 60
# The first row of the Settings sidebar, in points from the top left of the
# window: under the title bar, in the middle of the 190 pt sidebar.
ROW_X = 60
FIRST_ROW_Y = 68
PANE_SECONDS = 5
# The log of the app is quiet this long after the last pane opened.
QUIET = 0.6
# A beat for the app to read an edit of settings.yaml.
FILE_BEAT = 1.0


class Failure(Exception):
    """A step that did not work. The text is the reason."""


# ── The VM ─────────────────────────────────────────────────────────────────


class VM:
    """The slot that `vm` gave: ssh through `vm`, VNC through vnc.py."""

    def __init__(self, env=os.environ, run=subprocess.run):
        self.vm = env["VM_SELF"]
        self.slot = env["VM_SLOT"]
        self.run_dir = env["VM_RUN"]
        self.port = env.get("VNC_PORT")
        self.password_file = env.get("VNC_PASSWORD")
        self._run = run

    def ssh(self, command, stdin=None, check=True, timeout=120):
        """Run a shell command in the VM. Gives (code, output)."""
        result = self._run([self.vm, "-s", self.slot, "ssh", command], input=stdin, timeout=timeout,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
        if check and result.returncode != 0:
            raise Failure("in the VM, %s: %s" % (command, result.stdout.strip() or "exit %d" % result.returncode))
        return result.returncode, result.stdout

    def stream(self, command, path):
        """Start a command in the VM that writes to a file until it stops.
        Stop it with stop_stream. The command ends in the VM when its input
        ends, that is when ssh ends: a stream that writes seldom never sees a
        closed pipe."""
        remote = "%s & p=$!; cat >/dev/null; kill $p 2>/dev/null" % command
        with open(path, "w") as out:
            return subprocess.Popen([self.vm, "-s", self.slot, "ssh", remote], stdin=subprocess.PIPE,
                                    stdout=out, stderr=subprocess.STDOUT, start_new_session=True)

    def steps(self, lines):
        """Run step lines of vnc.py on one connection. A child process for
        each list: vncdotool opens one connection in each process."""
        if not lines:
            return
        result = self._run([sys.executable, os.path.join(HERE, "vnc.py"), self.port, self.password_file, "steps"],
                           input="".join(line + "\n" for line in lines), stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, universal_newlines=True, timeout=900)
        if result.returncode != 0:
            raise Failure(result.stdout.strip() or "vnc.py exit %d" % result.returncode)

    @property
    def app(self):
        try:
            with open(os.path.join(self.run_dir, "app")) as file:
                return file.read().strip() or DEFAULT_APP
        except FileNotFoundError:
            return DEFAULT_APP

    @app.setter
    def app(self, name):
        with open(os.path.join(self.run_dir, "app"), "w") as file:
            file.write(name + "\n")


def stop_stream(process):
    """Stop a stream of VM.stream: `vm` and its ssh, which are one group."""
    try:
        process.stdin.close()
        os.killpg(process.pid, signal.SIGTERM)
    except (OSError, AttributeError):
        pass
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()


def bundle(name):
    return "~/Applications/%s.app" % shlex.quote(name)


def cli(name):
    return bundle(name) + "/Contents/Resources/bin/macterm"


# ── app ────────────────────────────────────────────────────────────────────


def app_runs(vm, name):
    return vm.ssh("pgrep -x %s >/dev/null" % shlex.quote(name), check=False)[0] == 0


def start_app(vm, name=None, sleep=time.sleep, clock=time.monotonic):
    """Quit the app if it runs, open it, and wait until its CLI answers."""
    name = name or vm.app
    vm.app = name
    code, _ = vm.ssh("test -d %s" % bundle(name), check=False)
    if code != 0:
        raise Failure("no %s.app in ~/Applications of the VM (vm install)" % name)
    vm.ssh("pkill -x %s; for i in $(seq 50); do pgrep -x %s >/dev/null || exit 0; sleep 0.2; done; "
           "echo the app did not quit; exit 1" % ((shlex.quote(name),) * 2))
    vm.ssh("open -n %s" % bundle(name))
    end = clock() + START_SECONDS
    last = ""
    while clock() < end:
        code, last = vm.ssh("%s status" % cli(name), check=False)
        if code == 0:
            return last
        sleep(1)
    raise Failure("%s did not start in %d s: %s" % (name, START_SECONDS, last.strip() or "no answer"))


# ── set ────────────────────────────────────────────────────────────────────


def schema_keys(path=SCHEMA):
    """{name: [(section, key, schema)]} and {"section.key": (section, key, schema)}."""
    with open(path) as file:
        schema = json.load(file)
    defs = schema.get("$defs", {})

    def resolve(spec):
        if isinstance(spec, list):
            return [resolve(item) for item in spec]
        if not isinstance(spec, dict):
            return spec
        if "$ref" in spec:
            base = resolve(defs.get(spec["$ref"].split("/")[-1], {}))
            spec = dict(base, **{k: v for k, v in spec.items() if k != "$ref"})
        return {k: resolve(v) if k in ("oneOf", "anyOf", "items") else v for k, v in spec.items()}

    by_name, by_path = {}, {}
    for section, value in schema["properties"].items():
        for key, spec in value.get("properties", {}).items():
            entry = (section, key, resolve(spec))
            by_name.setdefault(key, []).append(entry)
            by_path["%s.%s" % (section, key)] = entry
    return by_name, by_path


def yaml_value(spec, text, where):
    """The YAML text of a value, checked against its schema. An empty value
    is None: the key goes, and the app uses its default."""
    if text == "":
        return None
    try:
        return schema_value(spec, text)
    except ValueError as e:
        raise Failure("%s takes %s, not %r" % (where, e, text))


def schema_value(spec, text):
    """The YAML text of one value of the schema, else ValueError with what
    the schema takes. A list value is not possible here."""
    alternatives = spec.get("oneOf") or spec.get("anyOf")
    if alternatives:
        base = {k: v for k, v in spec.items() if k not in ("oneOf", "anyOf")}
        takes = []
        for alternative in alternatives:
            try:
                return schema_value(dict(base, **alternative), text)
            except ValueError as e:
                takes.append(str(e))
        raise ValueError(" or ".join(t for t in takes if t))
    if "const" in spec:
        if text != str(spec["const"]):
            raise ValueError(json.dumps(spec["const"]))
        return json.dumps(spec["const"])
    if "enum" in spec:
        values = [v if isinstance(v, str) else json.dumps(v) for v in spec["enum"]]
        if text not in values:
            raise ValueError("one of " + ", ".join(values))
        return json.dumps(text) if isinstance(spec["enum"][values.index(text)], str) else text
    types = spec.get("type", [])
    types = [types] if isinstance(types, str) else types
    if "boolean" in types and text in ("true", "false"):
        return text
    if "number" in types or "integer" in types:
        whole = "integer" in types and "number" not in types
        low, high = spec.get("minimum", float("-inf")), spec.get("maximum", float("inf"))
        kind = "a whole number" if whole else "a number"
        if "minimum" in spec or "maximum" in spec:
            kind += " from %s to %s" % (spec.get("minimum", "any"), spec.get("maximum", "any"))
        if re.fullmatch(r"-?\d+" if whole else r"-?\d+(\.\d+)?", text) and low <= float(text) <= high:
            return text
        if "string" not in types:
            raise ValueError(kind)
    if "string" in types:
        if "pattern" in spec and not re.search(spec["pattern"], text):
            raise ValueError("text that matches %s" % spec["pattern"])
        return json.dumps(text)
    if "array" in types:
        raise ValueError("")
    raise ValueError(" or ".join(types) or "a value")


RESTART_KEYS = ("appearance", "language")


def parse_settings(words, schema=None):
    """Turn key=value words into ([(section, key, yaml)], {restart key: value})."""
    by_name, by_path = schema or schema_keys()
    lines, system = [], {}
    for word in words:
        key, sep, value = word.partition("=")
        if not sep or not key:
            raise Failure("set takes key=value, not %r" % word)
        if key == "appearance":
            if value not in ("dark", "light"):
                raise Failure("appearance takes dark or light")
            system[key] = value
        elif key == "language":
            if not re.fullmatch(r"[A-Za-z]{2,3}(-[A-Za-z0-9]+)*|system", value):
                raise Failure("language takes a language code (en, ko, zh-Hans) or system")
            system[key] = value
        elif key == "theme":
            for name in ("light-theme", "dark-theme"):
                section, name, spec = by_name[name][0]
                lines.append((section, name, yaml_value(spec, value, "theme")))
        else:
            entries = [by_path[key]] if key in by_path else by_name.get(key, [])
            if not entries:
                raise Failure("%s is not a setting of settings.yaml (assets/settings.schema.json)" % key)
            if len(entries) > 1:
                raise Failure("%s is in more than one section: %s" % (
                    key, ", ".join("%s.%s" % (s, k) for s, k, _ in entries)))
            section, name, spec = entries[0]
            lines.append((section, name, yaml_value(spec, value, key)))
    return lines, system


def section_rows(rows, section):
    """(start, end) of a plain block section: end is after its last indented
    row. Blank rows and comments at column 0 in it do not end it."""
    start = next((i for i, row in enumerate(rows) if re.fullmatch(r"%s:\s*(#.*)?" % re.escape(section), row)), None)
    if start is None:
        if any(re.match(r"%s:" % re.escape(section), row) for row in rows):
            raise Failure("the section %s of settings.yaml is not a plain block; edit it by hand" % section)
        return None, None
    end = start + 1
    for i in range(start + 1, len(rows)):
        if rows[i].startswith(" "):
            end = i + 1
        elif rows[i].strip() and not rows[i].startswith("#"):
            break
    return start, end


def key_rows(rows, start, end, key):
    """(first, after) of section key: its row and the deeper rows under it
    (a list), or (None, None)."""
    for i in range(start + 1, end):
        if re.match(r"  %s:" % re.escape(key), rows[i]):
            after = i + 1
            while after < end and (rows[after].startswith("   ") or rows[after].startswith("  -")
                                   or not rows[after].strip() or rows[after].startswith("#")):
                after += 1
            # Blank rows and comments after the value belong to what follows.
            while after > i + 1 and (not rows[after - 1].strip() or rows[after - 1].startswith("#")):
                after -= 1
            return i, after
    return None, None


def update_yaml(text, lines):
    """Set section.key lines in the text of settings.yaml. The file has one
    level of sections with two-space keys; Macterm writes it that way. A
    value in more than one row (a list) goes, and the new one is one row."""
    rows = text.splitlines()
    if not rows:
        rows = ["version: 1"]
    for section, key, value in lines:
        start, end = section_rows(rows, section)
        if start is None:
            if value is not None:
                rows += ["%s:" % section, "  %s: %s" % (key, value)]
            continue
        first, after = key_rows(rows, start, end, key)
        new = [] if value is None else ["  %s: %s" % (key, value)]
        if first is None:
            rows[end:end] = new
        else:
            rows[first:after] = new
        start, end = section_rows(rows, section)
        if not any(row.startswith(" ") for row in rows[start + 1:end]):
            rows[start:end] = []
    return "\n".join(rows) + "\n"


def app_id(vm, name):
    _, ident = vm.ssh("defaults read %s/Contents/Info CFBundleIdentifier" % bundle(name))
    return ident.strip()


def settings_file(vm, name):
    """The settings file of the app, from ~."""
    return "~/.config/macterm/" + SETTINGS_FILES[app_id(vm, name).endswith(".debug")]


def system_commands(vm, system, name):
    """The shell commands for appearance and language."""
    commands = []
    if system.get("appearance") == "dark":
        commands.append("defaults write -g AppleInterfaceStyle Dark")
    elif system.get("appearance") == "light":
        commands.append("defaults delete -g AppleInterfaceStyle 2>/dev/null || true")
    if "language" in system:
        ident = shlex.quote(app_id(vm, name))
        if system["language"] == "system":
            commands.append("defaults delete %s AppleLanguages 2>/dev/null || true" % ident)
        else:
            commands.append("defaults write %s AppleLanguages -array %s" % (ident, shlex.quote(system["language"])))
    return commands


def read_system(vm, system, name):
    """The values of appearance and language in the VM now."""
    now = {}
    if "appearance" in system:
        code, _ = vm.ssh("defaults read -g AppleInterfaceStyle", check=False)
        now["appearance"] = "dark" if code == 0 else "light"
    if "language" in system:
        code, out = vm.ssh("defaults read %s AppleLanguages" % shlex.quote(app_id(vm, name)), check=False)
        found = re.findall(r'"?([A-Za-z][\w-]*)"?', out) if code == 0 else []
        now["language"] = found[0] if found else "system"
    return now


def apply_settings(vm, words, schema=None, sleep=time.sleep):
    """set: write the settings, then open the app again where it must."""
    lines, system = parse_settings(words, schema)
    name = vm.app
    if lines:
        path = settings_file(vm, name)
        _, text = vm.ssh("cat %s 2>/dev/null || true" % path)
        new = update_yaml(text, lines)
        if new != text:
            # A new file in place of the old one: the watcher never reads half.
            vm.ssh("mkdir -p ~/.config/macterm && cat >~/.config/macterm/.settings.new && "
                   "mv ~/.config/macterm/.settings.new %s" % path, stdin=new)
            sleep(FILE_BEAT)
    if system:
        changed = {k: v for k, v in system.items() if read_system(vm, {k: v}, name).get(k) != v}
        if changed:
            vm.ssh(" && ".join(system_commands(vm, changed, name)))
            if app_runs(vm, name):
                start_app(vm, name, sleep=sleep)
            return True
    return False


# ── settings ───────────────────────────────────────────────────────────────


def pane_index(name, panes=PANES):
    for i, pane in enumerate(panes):
        if pane.lower() == name.lower():
            return i
    raise Failure("no Settings pane %r (%s)" % (name, ", ".join(panes)))


WINDOWS = r'''
ObjC.import("CoreGraphics");
var list = ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly | $.kCGWindowListExcludeDesktopElements, 0));
var out = [];
for (var i = 0; i < list.count; i++) {
  var w = list.objectAtIndex(i), b = w.objectForKey("kCGWindowBounds");
  out.push({owner: ObjC.unwrap(w.objectForKey("kCGWindowOwnerName")), layer: ObjC.unwrap(w.objectForKey("kCGWindowLayer")),
            x: ObjC.unwrap(b.objectForKey("X")), y: ObjC.unwrap(b.objectForKey("Y")),
            w: ObjC.unwrap(b.objectForKey("Width")), h: ObjC.unwrap(b.objectForKey("Height"))});
}
JSON.stringify(out);
'''


def windows(vm, name):
    """The windows of the app on screen, front first, in points. The window
    server gives frames with no permission; the titles need one."""
    code, out = vm.ssh("osascript -l JavaScript -e %s" % shlex.quote(WINDOWS), check=False)
    if code != 0:
        raise Failure("the window list of the VM does not read: %s" % out.strip())
    return [w for w in json.loads(out) if w["owner"] == name and w["layer"] == 0 and w["w"] > 100 and w["h"] > 100]


def terminal_windows(vm, name):
    """The count of terminal windows of the app (`macterm window list`)."""
    code, out = vm.ssh("%s window list --json" % cli(name), check=False)
    try:
        data = json.loads(out) if code == 0 else None
    except ValueError:
        data = None
    if data is None:
        raise Failure("the CLI of %s gives no window list: %s" % (name, out.strip()))
    return len(data.get("windows", []) if isinstance(data, dict) else data)


def open_settings(vm, pane, sleep=time.sleep, clock=time.monotonic):
    """Open Settings and choose a pane in its sidebar. Gives the frame of the
    Settings window in points.

    The window server gives the frame of each window of the app, front
    first. When it has one window more than the CLI has terminal windows,
    the front one is Settings: Command-comma puts it in front. The
    app logs each pane that opens (SettingsPaneTimer), so a pane that did not
    open is an error, not a picture of another pane."""
    name = vm.app
    target = PANES[pane_index(pane)]
    if not app_runs(vm, name):
        raise Failure("%s does not run (vm app)" % name)
    terminals = terminal_windows(vm, name)
    vm.steps(["key cmd-,"])
    end = clock() + PANE_SECONDS
    window = None
    while clock() < end:
        sleep(0.3)
        front = windows(vm, name)
        if len(front) > terminals:
            window = front[0]
            break
    if window is None:
        raise Failure("Settings did not open")
    # A file of its own for each call.
    handle, log = tempfile.mkstemp(prefix="settings-log-", dir=vm.run_dir)
    os.close(handle)
    stream = vm.stream("/usr/bin/log stream --level debug --style compact --predicate %s"
                       % shlex.quote('category == "SettingsPaneTimer"'), log)
    try:
        sleep(1)

        def opened():
            with open(log) as file:
                return re.findall(r"pane (.+?) opened", file.read())

        def quiet(seen):
            """Wait until no new pane opens for QUIET seconds: a line of the
            log can come late."""
            end = clock() + PANE_SECONDS
            last = clock()
            while clock() < end and clock() - last < QUIET:
                sleep(0.1)
                now = opened()
                if len(now) != len(seen):
                    seen, last = now, clock()
            return seen

        # A click on the first row (General) gives the list the keys. Then
        # Down moves the choice one row at a time, and the log names each
        # pane: a pane that this Mac does not list (Intelligence) is skipped.
        vm.steps(["click %d %d" % (window["x"] + ROW_X, window["y"] + FIRST_ROW_Y)])
        seen = quiet(opened())
        if seen and seen[-1] != PANES[0]:
            raise Failure("the click on General opened %s" % seen[-1])

        def press(key, after):
            count = len(seen)
            vm.steps(["key " + key])
            now = seen
            end = clock() + PANE_SECONDS
            while clock() < end and len(now) == count:
                sleep(0.2)
                now = opened()
            if len(now) == count:
                raise Failure("no pane opened after %s; the app opened %s" % (after, ", ".join(now) or "no pane"))
            return quiet(now)

        # General that was open already logs nothing for the click, and a
        # click that missed logs nothing too: Down must then open a pane.
        if not seen:
            seen = press("down", "the click on General and Down")
        # Then Down or Up, from the last pane in the log to the target. A
        # line that comes late only costs a step back.
        goal = pane_index(target)
        for _ in range(2 * len(PANES)):
            if seen[-1] == target:
                return window
            here = pane_index(seen[-1])
            seen = press("down" if here < goal else "up", seen[-1])
        raise Failure("the pane %s did not open; the app opened %s" % (target, ", ".join(dict.fromkeys(seen))))
    finally:
        stop_stream(stream)
        os.remove(log)


# ── keycheck ───────────────────────────────────────────────────────────────


def checkout_key(checkout, run=subprocess.run):
    result = run([os.path.join(checkout, "scripts", "build-server.sh"), "key"], cwd=checkout,
                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    if result.returncode != 0 or not result.stdout.strip():
        raise Failure("the checkout %s gives no server key: %s" % (checkout, result.stderr.strip()))
    return result.stdout.strip()


def server_line(status):
    """The server line of `macterm status`, or None."""
    for line in status.splitlines():
        if line.startswith("Server "):
            return line
    return None


def keycheck(vm, checkout, run=subprocess.run):
    """The server of the VM has the build key of the checkout."""
    key = checkout_key(checkout, run)
    code, status = vm.ssh("%s status" % cli(vm.app), check=False)
    line = server_line(status)
    if line is None:
        raise Failure("no server line in `macterm status` of the VM: %s" % (status.strip() or "exit %d" % code))
    if key not in line:
        raise Failure("the VM runs %s, and the checkout's key is %s: quit each Macterm, stop the old "
                      "server, and open only this build" % (line, key))
    return "server key %s, the checkout's (%s)" % (key, line)


# ── shots and the sheet ────────────────────────────────────────────────────

HOST_STEPS = ("app", "set", "settings")


def parse_plan(lines, schema=None):
    """A plan: vnc.py steps with app, set and settings between them. Gives
    blocks: ("vnc", [line, ...]) or (verb, words). The vnc.py lines are
    parsed now, so a bad line fails before the VM does anything."""
    blocks = []
    for number, raw in enumerate(lines, 1):
        line = raw.rstrip("\r\n")
        verb, _, rest = line.strip().partition(" ")
        if verb in HOST_STEPS:
            if verb == "settings" and not rest.strip():
                raise Failure("line %d: settings takes a pane" % number)
            try:
                words = shlex.split(rest) if verb != "settings" else [rest.strip()]
            except ValueError as e:
                raise Failure("line %d: %s" % (number, e))
            if verb == "set":
                if not words:
                    raise Failure("line %d: set takes key=value" % number)
                try:
                    parse_settings(words, schema)
                except Failure as e:
                    raise Failure("line %d: %s" % (number, e))
            blocks.append((verb, words, number))
        else:
            if blocks and blocks[-1][0] == "vnc":
                blocks[-1][1].append((number, line))
            else:
                blocks.append(("vnc", [(number, line)], number))
    for kind, body, _ in blocks:
        if kind == "vnc":
            # Check each line, with its own number.
            text = [""] * (body[-1][0])
            for number, line in body:
                text[number - 1] = line
            vnc.parse_steps(text)
    return blocks


def parse_vary(words):
    """--vary key=a,b words → [(key, [a, b])]."""
    axes = []
    for word in words:
        key, sep, values = word.partition("=")
        # An empty value is one too: `cursor-shape=,block` is the default and block.
        items = values.split(",")
        if not sep or not key or items == [""]:
            raise Failure("--vary takes key=value,value, not %r" % word)
        axes.append((key, items))
    return axes


def variants(axes):
    """Each set of values, the first axis outermost, with its label."""
    if not axes:
        return [("", [])]
    out = []
    for values in itertools.product(*[items for _, items in axes]):
        label = "-".join(re.sub(r"[^\w.]+", "_", v) or "default" for v in values)
        out.append((label, ["%s=%s" % (key, value) for (key, _), value in zip(axes, values)]))
    return out


def rename_shots(lines, out_dir, label):
    """Put each picture of the step lines in out_dir, with the label first."""
    renamed, files = [], []
    for line in lines:
        verb, _, rest = line.strip().partition(" ")
        if verb == "shot":
            base = os.path.basename(rest.strip())
            path = os.path.abspath(os.path.join(out_dir, "%s-%s" % (label, base) if label else base))
            renamed.append("shot " + path)
            files.append(path)
        else:
            renamed.append(line)
    return renamed, files


def run_plan(vm, blocks, out_dir, label, settings=None, schema=None, sleep=time.sleep):
    """Run one pass of a plan. Gives the pictures, in order."""
    files = []
    for kind, body, number in blocks:
        try:
            if kind == "app":
                start_app(vm, body[0] if body else None, sleep=sleep)
            elif kind == "set":
                (settings or apply_settings)(vm, body, schema)
            elif kind == "settings":
                open_settings(vm, body[0], sleep=sleep)
            else:
                lines, shots = rename_shots([line for _, line in body], out_dir, label)
                vm.steps(lines)
                for shot in shots:
                    if not os.path.isfile(shot):
                        raise Failure("the picture %s was not made" % shot)
                files += shots
        except Failure as e:
            raise Failure("%s, line %d: %s" % (label or "plan", number, e))
    return files


def crop_box(crop, window):
    """The box of a picture to keep, in pixels (2 for each point)."""
    if crop is None:
        return None
    if crop == "window":
        if window is None:
            raise Failure("--crop window needs a window of the app in front")
        x, y, w, h = window["x"], window["y"], window["w"], window["h"]
    else:
        try:
            x, y, w, h = (float(v) for v in crop.split(","))
        except ValueError:
            raise Failure("--crop takes window or x,y,w,h in points")
    return tuple(int(round(v * 2)) for v in (x, y, x + w, y + h))


def columns_for(count, axes):
    """The pictures of one pass, once for each value of the last axis, go
    across; without values, a square."""
    if axes:
        per_pass = max(1, count // len(variants(axes)))
        return per_pass * len(axes[-1][1])
    return max(1, int(round(count ** 0.5)))


LABEL_PX = 28


def sheet(out, files, columns, box=None, image_module=None):
    """Put the pictures in one sheet at half size, each with its name under
    it. box is one box for all pictures or a list with one for each."""
    if image_module is None:
        from PIL import Image, ImageDraw
    else:
        Image, ImageDraw = image_module
    pictures = []
    boxes = box if isinstance(box, list) else [box] * len(files)
    for path, one in zip(files, boxes):
        picture = Image.open(path).convert("RGB")
        if one:
            picture = picture.crop(one)
        pictures.append(picture.resize((max(1, picture.width // 2), max(1, picture.height // 2))))
    cell_w = max(p.width for p in pictures)
    cell_h = max(p.height for p in pictures) + LABEL_PX
    rows = (len(pictures) + columns - 1) // columns
    canvas = Image.new("RGB", (cell_w * columns, cell_h * rows), "white")
    draw = ImageDraw.Draw(canvas)
    for i, (path, picture) in enumerate(zip(files, pictures)):
        x, y = (i % columns) * cell_w, (i // columns) * cell_h
        canvas.paste(picture, (x, y))
        draw.text((x + 6, y + picture.height + 6), os.path.basename(path), fill="black")
    canvas.save(out)
    return out


def shots(vm, plan_file, vary, out_dir, crop=None, columns=None, settings=None, schema=None, sleep=time.sleep):
    with open(plan_file) as file:
        blocks = parse_plan(file, schema)
    axes = parse_vary(vary)
    passes = variants(axes)
    # Check every value before the first picture.
    for _, words in passes:
        parse_settings(words, schema)
    os.makedirs(out_dir, exist_ok=True)
    files, boxes = [], []
    for label, words in passes:
        if words:
            try:
                (settings or apply_settings)(vm, words, schema)
            except Failure as e:
                raise Failure("%s: %s" % (label, e))
        made = run_plan(vm, blocks, out_dir, label, settings=settings, schema=schema, sleep=sleep)
        # The window of each pass: a restart of the app can move it.
        window = None
        if crop == "window":
            front = windows(vm, vm.app)
            window = front[0] if front else None
        box = crop_box(crop, window)
        files += made
        boxes += [box] * len(made)
    if not files:
        raise Failure("the plan has no shot")
    out = os.path.join(out_dir, "sheet.png")
    sheet(out, files, columns or columns_for(len(files), axes), boxes)
    return out, files


# ── main ───────────────────────────────────────────────────────────────────


def options(args, names):
    """Split --name value options (each can repeat) from the other words."""
    found, rest = {n: [] for n in names}, []
    i = 0
    while i < len(args):
        if args[i] in names:
            if i + 1 >= len(args):
                raise Failure("%s takes a value" % args[i])
            found[args[i]].append(args[i + 1])
            i += 2
        else:
            rest.append(args[i])
            i += 1
    return found, rest


def main(argv=None, env=os.environ):
    argv = sys.argv[1:] if argv is None else argv
    if not argv:
        raise SystemExit(__doc__)
    verb, args = argv[0], argv[1:]
    try:
        if verb == "sheet":
            found, rest = options(args, ["--columns"])
            if len(rest) < 2:
                raise Failure("sheet takes <out.png> <in.png> ...")
            columns = int(found["--columns"][-1]) if found["--columns"] else columns_for(len(rest) - 1, [])
            print(sheet(rest[0], rest[1:], columns))
            return
        vm = VM(env)
        if verb == "app":
            print(start_app(vm, args[0] if args else None).strip())
        elif verb == "set":
            if not args:
                raise Failure("set takes key=value ...")
            apply_settings(vm, args)
        elif verb == "settings":
            if len(args) != 1:
                raise Failure("settings takes one pane name (quote a name with a space)")
            window = open_settings(vm, args[0])
            print("settings %s %d,%d,%d,%d" % (args[0], window["x"], window["y"], window["w"], window["h"]))
        elif verb == "macterm":
            code, out = vm.ssh(" ".join([cli(vm.app)] + [shlex.quote(a) for a in args]), check=False)
            sys.stdout.write(out)
            raise SystemExit(code)
        elif verb == "keycheck":
            checkout = args[0] if args else subprocess.run(
                ["git", "rev-parse", "--show-toplevel"], stdout=subprocess.PIPE, universal_newlines=True).stdout.strip()
            print(keycheck(vm, checkout))
        elif verb == "shots":
            found, rest = options(args, ["--vary", "--out", "--crop", "--columns"])
            if len(rest) != 1:
                raise Failure("shots takes one plan file")
            out_dir = found["--out"][-1] if found["--out"] else "shots"
            columns = int(found["--columns"][-1]) if found["--columns"] else None
            out, files = shots(vm, rest[0], found["--vary"], out_dir,
                               crop=found["--crop"][-1] if found["--crop"] else None, columns=columns)
            for path in files:
                print(path)
            print(out)
        else:
            raise Failure("unknown verb %s" % verb)
    except (Failure, ValueError, OSError, subprocess.SubprocessError) as e:
        raise SystemExit("vm %s: %s" % (verb, str(e) or type(e).__name__))


if __name__ == "__main__":
    main()
