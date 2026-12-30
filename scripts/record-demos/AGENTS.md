# Demo recordings

This file loads when you work in `scripts/record-demos/`. The root `AGENTS.md` has the build, the architecture and the conventions.

## Demo recordings

`scripts/record-demos/record-demos.sh` records twelve demos. The landing page plays ten of them. It drives the **installed** app with synthetic keystrokes. For demos 8, 9 and 12, it also drives the pointer. Whatever runs it therefore needs Accessibility and Screen Recording. It also needs ffmpeg, and podman for demos 5 and 10 (it starts the podman machine itself).

Masters land in `$MACTERM_DEMOS_OUT` (default `~/Desktop/macterm-demos`). Only `record-demos.sh web` writes outside the masters, and it writes into a checkout of `macterm/website` (`MACTERM_WEBSITE_DIR`, default `../website` next to this repository). It encodes the finished clips again to 1400×792 with CRF 26, and a poster of the frame at 0.2 s, in `assets/demo/` of the website. The website build copies them to `public/assets`, so they are served as `/assets/demo/…`. Commit them in the website repository.

The `web` step does not write demos 2 (sidebar and tabs) and 5 (remote project). The page shows the What's New clips of nested projects and remote projects in their place. It plays each clip of `Macterm/WhatsNew/clips/`, from copies in `assets/demo/whats-new/` of the website. The `web` step does not make these copies. After a new take of a What's New clip, copy it with the commands in the README of the website ("Landing page").

The script has these rules. We learned each one with the real app:

- **You place the window. The script refuses to record until the rect matches** (1600×870 at 1330,411, captured with a margin of 40 pt). This place keeps the frame clear of two things. One is the desktop widgets in the columns at the top left. The other is the desktop icons in the corner at the top right. Every clip then lines up. `quick-prefs` places the panel of the quick terminal at the same frame. The frame of the panel is computed again from the prefs at each show, so a move with AX never stays. If you move the window, you must run `quick-prefs` again and start the app again.
- **Wait for a shell prompt. Never wait for a delay**. Every command that the script types polls `pane dump` until the pane shows a prompt. A remote pane starts blank, because the shell printed its prompt before zmx had a client. The wait therefore nudges it with Ctrl-L until a prompt appears. Never nudge a pane that is at a password prompt. The Ctrl-L becomes part of the password.
- **The tab switcher needs a HELD modifier**. The overlay lives exactly as long as the modifier of the recent-tab chord is down (`commitTabCycle` fires on the flags-changed event when the modifier drops). System Events cannot hold a modifier across statements. `hold.js` posts the key events at the level of CGEvent from osascript. The script reads the chord from `macterm.hotkey.recent_tab` at run time. It does not assume it.
- **The script records the quick terminal with the window parked off screen, not closed**. The panel does not activate the app. With no window at all, Macterm cannot be the frontmost app. Every keystroke that is meant for the panel then lands in whatever app is in front. `qt_ready` refuses to type unless the panel is up *and* Macterm is frontmost. Finder renames files with stray keystrokes.
- **`guard_repo` restores only the files that a demo opens** (`AGENTS.md`), in the checkout of the macterm *project* (`shown_repo`). This is the checkout in which its panes open files. It does not have to be the checkout that the script runs from. Helix saves automatically on loss of focus, so a keystroke that lands in an editor pane is written to disk. A blanket list reverts unrelated work as a side effect.
- **Cleanup matches by path, never by name**. Demo 3 opens the `docs` folder of the website checkout (`MACTERM_WEBSITE_DIR`, default `~/dev/macterm-website`). It removes only the project and the layout file that point there. If it removed "the project with the name website", it nearly took a project of the developer.
- **Programs that interrupt themselves get an instruction not to**. opencode (demos 2 and 6) runs with `OPENCODE_DISABLE_AUTOUPDATE=1`. Without it, an update dialog lands over the TUI in the middle of a take.
- **Demos 5 and 10 build their own host.**
  - It is a podman container with sshd, vim and zmx (`scripts/record-demos/remote/Containerfile`: the Linux release of upstream zmx 0.8.1, checked by SHA-256). It is published on 127.0.0.1:2222. A marked `Host demo-box` block is put at the start of `~/.ssh/config` (`HostName localhost`, which is what the password prompt of ssh names).
  - It takes a key and a password. The block decides which one the pane uses. The own checks of the recorder always force the key (`rssh`).
  - It refuses to record unless the alias answers with the own marker of the image. A collision of names can therefore never point a recording at a real machine. The teardown removes the project, the container and the config block.
  - **It stops what it starts.** When the script starts the podman machine (its krunkit process), it writes a marker in the work folder. The EXIT trap (`podman_stop_if_started`) then removes the container and stops the machine, on every exit. A machine that ran before the script stays up. `remote-up` keeps the host for the person who runs it, and `remote-down` stops it.
- **Desktop demos check that the frame is empty** (`region_clear`, over the window list of `windows.swift`). They record the cursor (`CAPTURE_CURSOR=1`, moved by `mouse.js` on an eased arc, because a pointer that jumps looks fake). An EXIT trap restores the state of Finder that they change, however the run ends.
- **Demo 8 drops a dummy `~/Desktop/starfield` on the Dock tile.**
  - `dockdrop` aims for the x of the tile while the Dock that hides automatically is still below the screen. It wiggles on the edge until the Dock slides up. Then it reads the tile again under magnification.
  - A desktop with Stacks or a sort order ignores the position of the folder. The take therefore switches both off in `DesktopViewSettings` of Finder. Finder restarts to read them.
- **Demo 9 records the widgets of the desktop as they are**. Nothing is created or moved for the take. The frame is the full height below the menu bar, with the desktop icons hidden (`CreateDesktop`). The btop widget is reset to a shell, edited from its right-click menu, and dragged out and back. btop needs at least 80×24 cells. At a font of 16 pt, a widget that runs it needs 4×4 grid cells or more.
- **Demo 11 copies the Git extension of this checkout into the real extensions folder.**
  - The installed app reads `~/.config/macterm/extensions/` again at every open of the palette. There is no throwaway config to point it at.
  - The take copies `extensions/git` to `macterm-demo-git`, with a marker in the first line of its `extension.yaml`. It refuses to touch a folder with that name that has no marker. It refuses to record next to another palette with the name Git Branches (when you type `git br`, the selection must land on its row). The EXIT trap removes the folder only when it carries the marker.
  - The take shows the real extension, so the video cannot drift from what users install. It searches two branches of the project (the two shortest names) and runs **Log** in a split. It never runs **Switch to it**, because that changes the branch of the project.
  - The palette has no CLI view, so its steps take beats. The script waits for the Log split through `pane dump`.
- **Demo 12 scrolls copy mode up a long traceback, and explains its cause.**
  - The server is `scripts/record-demos/orbit/`. It runs from `/tmp/orbit` (a mark file, removed by the EXIT trap), so no line wraps and no home folder is in the frame. Its `#!/usr/bin/python3` keeps the frames the same on every take. It starts again on a clean path, because `./server.py` puts `/./` in every frame.
  - The real cause (`KeyError: 'ORBIT_DATABASE_URL'`) is the first of three chained tracebacks, more than a screen above the last line. When the model got the whole first traceback, it named the unset variable. With the error line alone, it blamed `os.py`. A JSON error was rejected: the model blamed unquoted keys for a trailing comma that it could not see.
  - The counts come from the screen. Copy mode starts its head on the prompt row, and `⌃u` moves it `rows / 2` rows (`Selection.zig` of the fork). This holds only while no line wraps, so the take hides the sidebar and refuses a pane narrower than the longest line.
  - The right-click goes on the last selected row. A right-click inside a selection keeps it (ghostty's `context-menu`), and the popover of a menu click opens below the click point, so it does not cover the selection. The menu item comes from Accessibility, with an offset from the pointer as the fallback.
  - The take checks that the installed app has Explain Output (`strings`), that Apple Intelligence can run (`model.swift`), and that copy mode uses the Vim keys and ⌘⇧Space. The answer varies between takes, so read it before you keep one. The release build has no `pane explain`, so the take waits a fixed 8 s for the answer. Three Escapes end it: the popover, Visual Line, then copy mode.
- **Demo 10 is `ssh demo-box` from a local shell.**
  - The script types the password with `pane key`. `pane run` pastes, and ssh reads the markers for a bracketed paste as password.
  - The ssh-terminfo wrapper of Macterm would open a second password prompt, off screen. The recorder therefore installs the entry over the key, and it lists the host in `~/Library/Caches/macterm/ssh-terminfo` for the take.
  - Autofill wants Touch ID one time for each unlock. `pw_rehearse` spends it off camera on the prompt of a local script. Someone must be at the keyboard.
  - Macterm keeps its list of saved passwords in memory. A retake therefore first opens Settings → Password Manager (`vault_reload`), which reads the keychain again. The script removes the keychain entries of the demo afterwards.

## Takes in the VM (`vm/`)

`scripts/record-demos/vm/` records the clips of the What's New sheet in a clone of `macterm-base` (design 012 of the pm folder). A demo is one script that sources `vm/lib.sh`, which has the order of a take. `vm/00-stub.sh` runs with `vm/stub-recorder.sh` in place of `screencapture`.

- **A take claims a slot only when the other slot stays free** (`vm fresh --spare`, from `take_begin`), so a user agent always finds one. `TAKE_SPARE=` (empty) removes the flag, for a take that the dispatcher starts while the user agent holds the other slot. `vm fresh --spare` makes the claim first and then looks at the other slot, so two claims at the same time cannot both pass. A refused claim exits with 3.
- **`vm down` comes at once** after the copy of the `.mov` (`take_end`), and an EXIT trap does it on every other exit. When `vm fresh` did not end, the trap finds the slot by the owner of the claim (`VM_OWNER`).
- **A take has 45 minutes** (`TAKE_LIMIT`). When a demo script sources `lib.sh`, the script starts again under `timeout -f`. At the limit the script exits with 124, and the trap stops the clone after the command that runs at that time ends.
- **The recorder runs from Terminal.app**, not over ssh: sshd has no Screen Recording grant. `take_rec_start` writes a `.command` file that records its pid, opens it with Terminal, and waits until the recorder runs and the `.mov` has bytes. Then it brings the app to the front again and waits until it is the frontmost app (`take_wait_front`): keys go to the frontmost app. `take_rec_stop` stops the take when the recorder ended before it, and waits until the recorder is gone. SIGINT does not finish a `screencapture -v` file (no `.mov` appears), so the recorder runs its whole `-V` time: give `take_rec_start` the seconds that the steps need, and the encode trims the end.
- **A clone needs its own set-up before a take** (`take_clean_guest`, `take_close_finder_window`, `take_grant`): close the stray windows of the base, and click Allow for the screen-recording question of Terminal, once for each clone (design 012 §1). `take_grant` stops the take when the recorder gives no file after the click, because that means a different question. It never clicks anything else.
- **While a command runs, the spinner wins over a done mark** (`ProgramBadge.badge`). A demo of the done badge therefore ends the program, and looks at another tab, so that the result is unseen (`desktop/05-program-status.sh`).
- **Wait for a prompt, never for a delay**, here too (`take_wait_prompt`, `pane dump` through the guest's own `macterm`). The guest's shell is zsh, so a prompt ends in `%`, `$` or `#`. A wait that ends with no prompt stops the take; it does not type anyway.
- **`take_fetch` compares the size of the copy with the size in the guest.**
- **The encode is fixed** (`take_encode`, through `vm/zoom.py`): H.264 MP4, 1120 px wide, 30 fps, CRF 28, no audio, `faststart`. A clip over 400 KB stops the encode. Cut the clip shorter, never encode harder. The master is never changed.
- **The clip zooms to where it matters, from a focus timeline.** The demo script calls `take_focus <x> <y> <w> <h>` (points of the guest screen) in its step list, just before the step that the region is for, and `take_focus full` before a step outside the region and at the end. Then a change of the steps moves the focus with them. `take_fetch` puts the timeline beside the master (`<take>.focus.jsonl`), and `take_encode` follows it. With no timeline, the clip shows the crop for its whole length.
- **The time of a focus comes from the start mark, never from a delay.** The recorder's `.command` file writes the guest's time when it starts. `take_mark` changes it to the host's clock (one `ssh` call measures the difference) and adds `TAKE_REC_LAG`, the 0.7 s that `screencapture` needs before it records (issue 0755).
- **The rules of a zoom are in `zoom.py`.** A timeline that breaks one stops the encode. Tune the numbers on the first real clip.
  - A zoom of at most 2x (`ZOOM_MAX`). A view is never narrower than the clip (`OUT_W`), so the clip never upscales the master.
  - An ease of 1.2 to 1.8 s (default 1.4 s).
  - **The ease is on the zoom factor, not on the width** (`ease_at`): the curve is on the log of the width, with x and y affine in the width. A pan uses the same curve.
  - **The curve is a cubic in-out** (`curve`). A move must read as an ease: the first and the last quarter of its time each do less than 8 % of the move, and the speed at the middle is at least 2 times the mean from 40 % to 60 % of the time (`ease_faults` in `test_zoom.py`). A smoothstep breaks both rules.
  - **The clip is 30 fps, not 60** (`FPS`): a clip at 60 fps is over the budget.
  - A hold of at least 1.2 s before the next move. A first `full` is no move.
  - `full` at the end, reached before the clip ends.
  - A view keeps the aspect of the crop and stays inside it.
- **The moving crop is ffmpeg's `zoompan`, not `crop`.** `crop` evaluates its width and height one time only. `zoompan` rounds x and y to the chroma grid, so the graph converts to `yuv444p` before it.
- **`fps` comes before `trim`.** `screencapture` writes a frame only when the screen changes, so the master can have no frame at the start of the trim.
- **A demo with a remote host calls `host_up [key|password]` after `take_begin`** (`vm/host.sh`). The guest has no podman, so the container runs on the Mac. It is the image of `remote/Containerfile`, with no v2 server: the app installs its own build at the first connect, and the demo of a remote host records that. Upstream zmx 0.8.1 is there, so a v1.33.2 app in the guest can make v1 remote panes.
  - The container is published only on the guest's default gateway (`192.168.64.1`, Tart's bridge), and `host_up` refuses an address that is not on a `bridge100` (or higher) interface of the Mac. No other machine reaches it. Each slot has its own container (`macterm-demo-vm-<slot>`) and port (2220 + slot), so a take and a user agent can each have a host.
  - The alias `demo-box` goes first in the guest's `~/.ssh/config`, between marks, with the key in `~/.ssh/demo-box-macterm-take`. The guest's `/etc/hosts` names the address `demo-box`, so the password prompt of ssh names the alias, not an address. The block decides the login of the pane (`key` or `password`). `host_ssh` always forces the key, and gives the host the words as they are.
  - **The take refuses to go on unless the alias answers with the marker of the image** (`/etc/macterm-demo`), so a name collision never points a take at a real machine. A refusal removes the container, the alias and the hosts line.
  - `host_down` removes the container first, then the alias, the key and the hosts line. `take_end` calls it first, so the EXIT trap does it on every exit. A user agent with a slot of its own runs `vm/host.sh -s <slot> up` and `down`.
- `python3 -m unittest discover -s scripts/record-demos/vm` tests `zoom.py`, `common.sh` (through `lib.sh`) and `host.sh` (with a fake `podman`, `vm` and guest) with no VM. Its synthetic recording has a variable frame rate and two boxes at known places, and the test finds them in each frame of the clip. It fails when one frame does more than `STEP_MAX` of a zoom, or when a zoom does not ease in and out. `ConstantRateTests` measures the ease on a master with a constant frame rate, and checks that a smoothstep fails the rules. It needs ffmpeg. `Checks / VM Tool` runs it (the `vm` area of `.github/path-areas`). Check the shell files with `shellcheck -x`.

## Takes on the desktop (`desktop/`)

A demo script sources `desktop/lib.sh` and has only its steps and its focus timeline. The order of a take is in the head of `lib.sh`.

- **Never the live app.**
  - `desk_app` takes a Debug build of the checkout. It refuses an app in `/Applications` or `~/Applications`, after it resolves links.
  - It copies the app into the take folder and gives the copy the fixed bundle id `DESK_DOMAIN`. The copy therefore has its own defaults domain and its own folder of sessions.
  - It opens the copy with `open -n`, with its own `HOME`, data, runtime and zmx folders in the take folder (`/tmp/mdt.*`, short for `sun_path`).
  - It sets no `MACTERM_BENCHMARK`: the bench notifications reach every bench app of the user.
  - `desk_pref` writes a preference of the copy before it opens.
- **The take folder is gone at the end.**
  - `desk_end` (also the EXIT trap) quits the copy. It ends the processes that run from the take folder, and then kills those that stay.
  - It deletes the domain `DESK_DOMAIN`, shows the desktop icons again and removes the folder. An error does not stop it.
  - The master, the clip, the strip and the timeline stay in `DESK_OUT` (default `~/Desktop/macterm-takes/<name>-<time>`).
- **One take at a time** (`DESK_LOCK`). The lock keeps the old value of the desktop icons, so the next take repairs a take that was killed.
- **Every CLI call names the copy's socket** (`desk_cli`), right after the verb.
- **A take with keys only parks the pointer outside the frame** (`mouse.js move <x> <y> <seconds>`; with no seconds, the pointer does not move). A pointer on an edge of the take window shows a resize cursor in the clip.
- **A key goes to the copy only.** `desk_events` checks that the copy is in front and sends the key in one AppleScript. `desk_mouse` refuses a point outside the frame.
- **A global key goes to the app that registered it first.** A chord of the quick terminal can go to the live app. `desk_preflight` names the other Macterm apps that run. A demo must not send a chord that the live app has as a global key.
- **`desk_preflight` refuses to record** (`desk_faults`) when:
  - the app that runs the take has no Accessibility, Screen Recording or Automation (System Events) grant;
  - the take window is not exactly at the frame, or the frame is not on the main display;
  - a window of another app is in the frame, or a notification banner shows;
  - another window is in the focused space of AeroSpace;
  - the copy is not in front.

  A probe that fails is a fault. The take does not record. Notification Center always has a window over the whole screen. A banner is a smaller window of it. An overlap of less than 2 points does not count: AeroSpace keeps a hidden window 1 point on screen. `desk_preflight` hides the desktop icons. Widgets and the Dock stay as they are. `screen.swift` reads the windows, the grants and the main display with no Apple Events.
- **The capture is ffmpeg avfoundation at a constant 60 fps, with the pointer** (`desk_rec_start`).
  - The master has a frame each 1/60 s, so the zoom pass has a source frame for each output frame.
  - The start mark is the time of the first frame, from the progress file of ffmpeg.
  - `desk_rec_stop` refuses a master with another rate, or with fewer frames than the clock time of the take. It also refuses a window or a banner that came during the take.
- **The focus timeline and the zoom pass are the VM take's** (`vm/common.sh`, `vm/zoom.py`).
  - `take_focus` takes points of the screen. The timeline has points of the frame (`TAKE_FOCUS_DX`, `TAKE_FOCUS_DY`).
  - `desk_encode` gives `zoom.py` the scale of the main display (`--scale`). The output rules are the same: 1120 px, 30 fps, 400 KB.
- **`desk_encode` prints the facts of the ui-review entry** (`desk_facts`). They are:
  - the length, and the size against the budget;
  - the frames against the length of the trim;
  - the master's rate and the frames for which the screen gave no new frame;
  - the frame, the commit of the app (with `+` for changes), the strip of six frames and the timeline.
- **`desktop/05-program-status.sh` is demo 5 (program status), with the real Claude Code.** No script prints an OSC. `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` keeps the promo line of Claude Code off its welcome screen. Claude Code runs in permission mode `default` in a folder outside git (`/tmp/macterm-take-fixture`), so it asks once. The spinner and the Running pill, the hand and the approve pill, and the check all come from its own reports. The check shows only in a tab that is not in front, so the take opens a new tab right after the answer. The trust question of the folder is answered by hand one time. The take stops when it sees it, and never answers it on camera. Run it in an empty AeroSpace space.
- **Demo 1 is `desktop/01-nested-projects.sh`.** It sets up three projects with the CLI before it records, and drags `notes` onto the header of `acme` with `desk_mouse drag`. The frame is at x=420, so that the desktop widgets at the left stay out of it. The two points of the drag come from a trial picture (`TRIAL=1` stops after the frame is set). Move them when the sidebar rows move. The pointer waits over the pane, so that no tab preview and no help text shows before the drag.
- **Demo 2 is `desktop/02-remote-host.sh`.** It runs the host container of `remote/Containerfile` on `127.0.0.1:2232`. The Host block of `demo-box` (password login, no key, `UserKnownHostsFile /dev/null`) is in `<take folder>/home/.ssh/config`: the copy starts with that `HOME`, so its palette lists only that file's hosts and its ssh uses only that file (issue 0891). The real `~/.ssh/config` is not read or changed. `pane dump` does not read a remote pane, so the take waits on `pane list` (the shell title and idle), then sends Ctrl-L once.
- **Demo 3 is `desktop/03-markdown-pane.sh`** (the Markdown Pane clip). Its fixture is `desktop/garden/`. A ⌘-click goes through `desk_mouse move` and `click` with `cmd` (`mouse.js`), and the take also holds a real Command key with `desk_events`: without it the path gets no underline. Its own EXIT trap releases the key. The points of the path and of the outline come from a trial picture (`TRIAL=1`).
- **Demo 6 is `desktop/06-tab-previews.sh`** (the Tab previews clip). It has the fixture of demo 3, and `desktop/garden/tools/watch.sh` draws again and again, so that one preview moves. The rows of the sidebar come from a trial picture (`TRIAL=1`, which rests the pointer on the first row). It shows the Markdown tab one time before the take, because a Markdown pane that was never shown has no preview. A preview can be read in the clip, so no command of the fixture may print a user name. The window and the card have the default opacity, so the take puts a plain window (`desktop/backdrop.swift`) behind the take window: no wallpaper shows through.
- **Demo 7 is `desktop/07-pinch-zoom.sh`** (the Pinch to zoom clip). It needs no trackpad: the Debug verb `pane pinch` zooms a pane in small steps. The camera does not zoom. `desktop/garden/tools/map.sh` draws the full-screen picture with small text. A dense picture makes the clip larger than its budget. With `MARKDOWN=1` the take also zooms a Markdown pane (issue 1090).
- **Demo 8 is `desktop/08-project-cards.sh`** (the Project cards clip). It writes `cards.yaml` in the copy's `HOME` with CPU and Network, and moves the two things of a first launch out of the sidebar. The points come from trial pictures: `TRIAL=n` stops after step n with a picture of each step. It takes only a desk with no input for `IDLE` seconds, and stops when another hand moves the pointer. Network has no Large size, so the take resizes CPU. Its chart values are the load of the Mac, so record with no build in progress.
- `python3 -m unittest discover -s scripts/record-demos/desktop` tests the parts that need no screen, with stub screens. `Checks / VM Tool` runs it.
