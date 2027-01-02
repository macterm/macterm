# macterm VM

A macOS 27.2 guest for the user agent and the demo recorder, so UI checks and
recordings never touch the host's screen, keyboard or defaults domain.

## Parts

- `vm` (this folder, on PATH as `macterm-vm`): the one command that the user
  agent uses. Two slots (macOS runs at most two macOS guests at once;
  2026-11-24). `vm fresh` claims a free slot (a lock in `run/slot-<n>/lock`),
  clones `macterm-base` to `macterm-run-<n>` with 2 vCPU, 6 GB and a random
  MAC, and boots it. `vm fresh --spare` claims only when the other slot
  stays free (a demo take). `vm -s <n> down` stops and deletes the clone and
  frees the slot. `vm slots` lists them. A lock whose VM is gone is reclaimed
  after 3 hours. `install`, `gh`, `open`, `ssh`, `shot`, `type`, `key`,
  `click`, `steps`, and the review verbs (below): `app`, `set`, `settings`,
  `macterm`, `keycheck`, `shots`, `sheet`. If tart ends before the VM runs
  ("Internal Virtualization error"), `fresh` tries one more time after
  10 s, then frees the slot and exits with 5 and the text of tart.
- **A slot belongs to the session that claimed it.** A command on a slot of
  another session does nothing and exits with 4. The error names the owner and
  your slot. Without `-s`, a command uses your slot; with two slots of yours,
  `-s <n>` is necessary.
  - The lock records the session id of the app (`CLAUDE_CODE_HOST_SESSION_ID`,
    else `CLAUDE_CODE_SESSION_ID`), so every folder of the session passes.
  - Without an id on one side (a plain terminal, a lock of an older `vm`), the
    folder decides. The same folder passes, and so does any folder in the same
    worktree or in the scratchpad of the same session.
  - `vm -s <n> down --force` deletes the VM of a dead session and prints whose
    VM it is. Look at `vm slots` first.
- `vnc.py` (this folder): screenshots, typing (explicit Shift), key chords
  (`cmd-` = the `alt` key name), clicks in points, and `steps`: a list of
  steps on one connection (below). Every call ends: a server that does not
  answer in 30 s and a lost connection are errors (exit 1), with the reason on
  stderr. `vm down` stops each call of its slot that still runs.
- `setup.sh` (this folder): makes the machine state. It changes nothing that
  is already there.
- The machine state, in `~/.local/share/macterm-vm/`, not in git:
  - `id_ed25519`: the VM's own ssh key, in `admin`'s `authorized_keys`.
  - `known_hosts`: for an ssh by hand (below), not in `~/.ssh`. `vm` checks
    no host key, because each clone has a new one.
  - `venv/`: Python 3.9 venv with `vncdotool` 1.4.2 (MIT).
  - `run/`: the slot locks, the VNC address and the log of each slot.
  - `gh-token` or `gh-token-command`, if you make one: the GitHub token for
    `vm gh` (below).
- `~/.local/bin/tart` → `~/.local/share/tart/tart.app` (Tart 2.41.1, from
  `github.com/openai/tart` releases, which `cirruslabs/tart` redirects to;
  Developer ID "Cirrus Labs, Inc. (9M2P8L4D89)", notarized; FSL-1.1-ALv2).
- VM `macterm-base` in `~/.tart/vms` (below).
- Verified 2026-11-07: a Debug build installs with `vm install`, starts with
  `vm open "Macterm Debug"`, runs its zmx shells, takes `vm key cmd-t`, and
  its own CLI answers over `vm ssh`
  (`~/Applications/Macterm Debug.app/Contents/Resources/bin/macterm tab list`).

## Set up a Mac

1. Install Tart to `~/.local/share/tart/tart.app` and link
   `~/.local/bin/tart` to its binary.
2. `scripts/vm/setup.sh`.
3. Make a checkout that only the tool uses, and link the tool to it. `vm`
   finds `vnc.py` beside its real path.

   ```sh
   git clone https://github.com/macterm/macterm.git ~/.local/share/macterm-vm/checkout
   ln -sf ~/.local/share/macterm-vm/checkout/scripts/vm/vm ~/.local/bin/macterm-vm
   ```

   The checkout stays on `main`, and nothing updates it by itself. After a
   merge that changes `scripts/vm`, wait until `macterm-vm slots` shows both
   slots free, then update the tool:

   ```sh
   git -C ~/.local/share/macterm-vm/checkout pull --ff-only
   ~/.local/share/macterm-vm/checkout/scripts/vm/setup.sh
   ```

   `setup.sh` copies this README to the state folder, where the skill of the
   user agent reads it.
4. Make `macterm-base` (below), or copy it from another Mac with
   `tart export` and `tart import`.

## The base image

`macterm-base` is cloned from
`ghcr.io/cirruslabs/macos-golden-gate-vanilla:27.2` (macOS 27 = "golden
gate"). The image cache was pruned; `tart clone` it again to get a clean copy.

- 4 CPU, 8 GB, 50 GB disk, display 1440x900 (`tart set`). `vm fresh` gives
  each clone 2 CPU and 6 GB.
- User `admin`, auto-login, ssh on.
- `/Users/admin/.ssh/authorized_keys` has `id_ed25519.pub` of the state
  folder.
- Screen Recording for Terminal, for the demo recorder (issue 0755). To
  grant it: `tart run macterm-base --vnc-experimental`, open Terminal, run
  `screencapture -v -V 1 /tmp/x.mov`, turn on Terminal in System Settings →
  Privacy & Security → Screen & System Audio Recording (it asks for the
  admin password), and stop the VM. Every clone has the grant.
- A change to the base is the only time that `macterm-base` itself runs.
  Stop it before an agent runs `vm fresh`.

## Use

```sh
vm fresh                                     # prints "slot 1 up 192.168.64.x"
vm -s 1 install "<path>/Macterm Debug.app"
vm -s 1 open "Macterm Debug"
vm -s 1 key cmd-t
vm -s 1 type "ls -la" --enter
vm -s 1 click 640 300                        # points, 1440x900
vm -s 1 shot shot.png                        # 2880x1800 pixels
vm -s 1 down
```

By hand, with no `vm`:

```sh
tart run <clone> --no-graphics --no-audio --vnc-experimental   # in the background
# prints vnc://:<password>@127.0.0.1:<port>; the password changes per run
tart ip <clone>                                     # e.g. 192.168.64.4
ssh -i ~/.local/share/macterm-vm/id_ed25519 -o IdentitiesOnly=yes \
    -o UserKnownHostsFile=~/.local/share/macterm-vm/known_hosts admin@<ip>
~/.local/share/macterm-vm/venv/bin/vncdo -s 127.0.0.1::<port> -p <password> capture shot.png
tart stop <clone>
```

For a throwaway run: `tart clone macterm-base run-1`, run it,
`tart delete run-1`. Never run `macterm-base` for a test.

## GitHub in the VM

`vm -s <n> gh` copies the `gh` of this Mac to `/usr/local/bin/gh` in the clone
and signs it in, so that the palettes of the GitHub extension show real data.
Run it after `vm fresh`, before you open the app.

The token comes from the first of these that is there:

1. The file `~/.local/share/macterm-vm/gh-token` (mode 600).
2. The environment variable `GITHUB_PAT_MCP`.
3. The output of `~/.local/share/macterm-vm/gh-token-command`, an executable
   file that you make. Use it when a session does not have the variable.

With no token, `gh` is there but not signed in.

**Every program in the clone can read the token and do all that the token
permits.** `vm` never prints the token. In the clone, it is only in
`~/.config/gh/hosts.yml`, and `vm down` deletes it with the clone. Never run
`vm gh` on a clone that becomes the base image.

## Key names

A chord is modifiers and one key, with `-` between them: `cmd-shift-p`. The
modifiers are `cmd`, `shift` and `ctrl`. The key is one character or a name:

- `enter` (`return`), `escape` (`esc`), `tab`, `space`, `comma`, `minus`
- `delete` (`backspace`), `forwarddelete`
- `up`, `down`, `left`, `right`, `home`, `end`, `pageup` (`pgup`),
  `pagedown` (`pgdn`)
- `f1` to `f12`

An unknown name sends no key, and the error lists the names.

## Steps on one connection

Each `vm key`, `type` or `click` opens its own VNC connection, so a
modifier does not stay down from one call to the next, and each call costs
a connect. `vm -s <n> steps [<file>]`
runs a list of steps on one connection (stdin when there is no file), so a
modifier can stay down across steps (the tab switcher). The whole list is
parsed before the connection opens: a bad line sends no key and names its
line number. A key or the mouse button that is still down at the end, or
after a failure, is released.

```text
# hold Control, press Tab two times, take a screenshot, release
down ctrl
key tab
wait 0.4
key tab
shot held.png
up ctrl
```

| Step | Does |
| --- | --- |
| `down <key>`, `up <key>` | key down, key up: `cmd`, `shift`, `ctrl`, a key name (above) or one character |
| `key <chord> ...` | chords, as `vm key`; a modifier that the list holds stays down |
| `type <text>` | all text after `type `, as `vm type` |
| `move <x> <y> [<seconds>]` | pointer to x, y in points; with seconds (at most 600), along a line in 50 ms steps |
| `click <x> <y> [double]` | as `vm click` |
| `mdown`, `mup` | left button down, up at the pointer; a `move` while it is down is a drag |
| `wait <seconds>` | a beat between steps; never a wait for state (poll `pane dump`) |
| `shot <out.png>` | a screenshot, also while a key is down; the file is all text after `shot ` |
| `run <command>` | a shell command on the host, while keys and the button stay down; a command that fails or runs for more than 120 s stops the list |

A new connection's pointer is at 0, 0 (the Apple menu), so `mdown`, `mup`
and a `move` with seconds need an earlier `move` or `click` in the list.

To drag: `mdown`, a `move` with seconds, `wait`, `mup`. A `run` step can
change the app while the button is down (here, a CLI command in the VM):

```text
move 120 300
mdown
move 130 300 0.2
move 120 420 1
run macterm-vm -s 1 ssh '~/Applications/"Macterm Debug.app"/Contents/Resources/bin/macterm tab new --no-focus'
move 120 430 0.3
shot over.png
mup
```

`scripts/vm/test_vnc.py` tests the parser and the runner with a fake client:
`python3 -m unittest discover -s scripts/vm`. On a Mac with the venv, it also
runs the real `vncdotool` against a server that does not answer.

## Review verbs

The steps that each UI review needs, in one command each (`review.py`). A step
that did not work stops the verb with the reason and exit 1, not with a picture
of the wrong thing.

| Verb | Does |
| --- | --- |
| `app [<name>]` | quits the app in the VM, opens it again and waits until its CLI answers (60 s). The name (default `Macterm Debug`) stays for the later verbs of the slot. |
| `set <key>=<value> ...` | a key of `settings.yaml` by its name (`font-size`) or with its section (`terminal.font-size`); an empty value removes the key (`cursor-shape=` is the default); `theme` sets the light and the dark theme; `appearance=dark\|light` and `language=<code>\|system` (`ko`, `zh-Hans`). The app reads the file at once. For `appearance` and `language`, the app opens again. The schema (`assets/settings.schema.json`) checks each value first. |
| `settings <pane>` | opens Settings at a pane: `General`, `Appearance`, `Quick Terminal` ... Prints the frame of the window in points. |
| `macterm <args...>` | the CLI of the app in the VM: `macterm project create ~/dev`, `macterm project select dev`, `macterm tab new`. |
| `keycheck [<checkout>]` | the server key of the VM against `scripts/build-server.sh key` of the checkout (default: the checkout of this folder). |
| `shots <plan> [--vary <key>=<a>,<b> ...] [--out <dir>] [--crop window\|<x>,<y>,<w>,<h>]` | runs the plan one time for each set of values, then puts all pictures in `<dir>/sheet.png` at half size, each with its name. Prints each picture and the sheet. |
| `sheet <out.png> <in.png> ... [--columns <n>]` | pictures in one sheet at half size (no slot). |

A plan is a step list (below) with three more steps: `app`, `set ...` and
`settings <pane>`. Each `shot <name>` puts the picture in
`<dir>/<values>-<name>`. The first `--vary` is the outermost, and the values of
the last one go across the sheet. `--crop window` keeps the window that is in
front at the end of each pass. Put a value with spaces in quotes
(`set theme="Catppuccin Mocha"`). The verb checks each `set` and `--vary`
value before the first picture.

```text
# plan.txt: the cursor preview of Settings
settings Appearance
wait 0.5
shot cursor.png
```

```sh
vm -s 1 shots plan.txt --vary appearance=dark,light --vary cursor-shape=,block,bar,underline \
  --vary font-size=20,36 --crop window --out shots
```

`appearance` changes the look of macOS. The window of Macterm follows the
background of the terminal theme (`window-theme`), so with the default theme
the window stays dark in light mode. For a light window, set a light theme too
(`--vary appearance=light --vary light-theme=...`, or `set theme=...`).

How it finds things:

- `settings` presses Command-comma and waits until the app has one window
  more (`CGWindowListCopyWindowInfo`, which needs no permission) than its
  terminal windows (`macterm window list`); the front window is then Settings.
  It clicks the first row of the sidebar (General), then presses Down or Up,
  from the last pane in the log to the target. The app logs each pane that
  opens (`SettingsPaneTimer`), so the verb stops at the right pane also where
  Intelligence is not in the list. When the click logs no pane (General was
  open already, or the click missed), Down and then Up prove General. A key
  that opens no pane is an error. The row is a fixed point in the window: the
  accessibility tree needs a permission that the VM does not give to ssh, and
  the log proves each pane.
- `app` waits for `macterm status`, and `keycheck` reads its server line.
- `set` writes the settings file of the app (`settings.debug.yaml` for the
  Debug app, by its bundle id) in one step (a new file and a rename), so the
  watcher of the app never reads half a file. The schema checks each value,
  also its range and its pattern. A list value becomes one value.

## Traps

- **Shift is dropped.** Tart's VNC server maps each keysym to a key code and
  takes modifiers from the keys that are down, so `vncdo type "A~&"` types
  `a`&7`. Send Shift explicitly (`vnc.py`).
- **Home, End, Page Up and Page Down are dropped too.** `vm up` maps the
  right-side Control, Shift, Option and Command keys of the guest to them
  (`hidutil`), and `vnc.py` sends those. The guest forgets the map when it
  restarts: run `vm -s <n> up` again.
- **Command is the `alt` key name.** `super`, `lsuper`, `rsuper`, `meta`,
  `lmeta` and `hyper` do nothing; `keyDown("alt")` + `n` opened a Terminal
  window.
- **`screencapture` over ssh fails** ("could not create image from display"):
  sshd has no Screen Recording grant. Take screenshots over VNC. A recording
  runs from Terminal.app (`scripts/record-demos/vm/lib.sh`).
- **ssh right after boot can say "No route to host"** until the guest's
  network is up. Retry after `nc -z <ip> 22` succeeds.
- **No `tart exec`:** the vanilla image has no Tart guest agent.
- **The VM has no sound** (`--no-audio`), because it would play through the
  speakers of the Mac. To check VoiceOver, read its caption panel in a
  screenshot: the panel shows the text that VoiceOver speaks. If there is no
  panel, turn it on in VoiceOver Utility → Visuals.
- Coordinates for `vncdo move` are framebuffer pixels (2x the 1440x900
  points). `vm click` and the `move` and `click` steps take points and
  double them.
- **The state folder is fixed.** Every copy of `vm` must see the same locks,
  because the clone names (`macterm-run-<n>`) are global. `MACTERM_VM_HOME`
  moves only what `setup.sh` makes, for a test of `setup.sh`.

## Not done yet

- Install the Debug signing identity (`Configs/Local.xcconfig`) and grant
  Macterm Debug its permissions in the guest, then keep that as the base.
- Check whether Apple Intelligence (Explain Output, Insights summaries) runs
  in the guest.
