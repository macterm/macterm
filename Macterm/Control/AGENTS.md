# The control CLI

This file loads when you work in `Macterm/Control/`. The root `AGENTS.md` has the build, the architecture and the conventions.

## Control CLI (`macterm`)

A bundled CLI controls the app over `<App Support>/control.sock` (target `MactermCLI`, and `PRODUCT_MODULE_NAME` must stay `MactermCLI`). Xcode copies it to `Contents/Resources/bin/macterm`. Every pane gets it in `PATH`, together with `MACTERM_SOCKET` and `MACTERM_SESSION`. The full grammar is in `80-cli.md` (in the docs of `macterm/website`).

**`control.sock` is frozen** (design/011). Do not add a command to it. A new verb goes into the server protocol as an app action that the server relays to the app. `ControlCommandFreezeTests` pins the list of commands.

**A Debug action is a case of `MactermProtocol.DebugAction`**, which the generator writes from the methods with `debug_only`. `AppActions.answer` sends each one to `debugAnswer`: an exhaustive switch in a Debug build, and `unknown_method` in a Release build. Never put `#if DEBUG` in the switch of `answer`.

**The app actions** (`AppActions`) answer the methods that the server relays to the app (`window.*`, `widget.*`, `palette.list`, `tutor.render`, `layout.*`; `server/src/app_relay.zig`). Each one runs the v1 verb of the same name through `ControlHandler.handle`, so the two ways in cannot disagree while `control.sock` is there. A v1 error keeps its message, and its `action` becomes the protocol's `hint`. `ModelConnection.serveAppActions` sends `app.serve` on each new connection. `project.new`, `tab.new`, `pane.new` and `grid` run `project.create`, `tab.new`, `pane.split` and `grid`, and answer only the new ids: the CLI reads the rows from the model. `pane.surface` has no v1 verb: the server asks it before it types into a session or inspects one, and `AppActions` answers from the preferred surface of the pane of the session (read-only, sizes, scale) and `GhosttyApp.optionAsAlt`. `pane.pinch` (debug, design/012 §4) exists only under `#if DEBUG`: it calls `PaneZoomController.pinch(by:at:)` and `settle()`, or `reset()`, on the pane's view, and answers the zoom. `pane.capture` and `pane.hit` (debug too) run `PaneProbe` on the pane's view. `pane.password`, `pane.copy_mode`, `pane.read_only`, `pane.resize` and `project.memory` also exist only under `#if DEBUG`. They run v1's Debug verb of the same name on the local pane of the session, or on the project. `pane.copy_mode` with the action `key` has no v1 verb: it gives one chord to the view's `sendKey`, which runs the copy-mode gate of a key press, and refuses while the mode is off. `pane.type` (Debug too) gives the text to the view's `sendText`, as the keyboard does. The CLI's `pane key` and `pane run` go to the session and no surface sees them, so the e2e suite drives copy mode and the password monitor with these two (design/011 §8). `host.connect`, `host.server` and `host.disconnect` (Debug too) run v1's verb of the same name on the host. Three more Debug actions serve the check of where a popover points under a sub-row scroll, with no trackpad and no Accessibility grant:

- `pane.scroll` makes a precise (pixel) scroll event of whole points that it never posts (`GhosttyTerminalNSView.preciseScrollEvent`) and gives it to the view's own `scrollWheel(with:)`. It answers the rows of the last scrollbar report and the sub-row remainder (`ScrollAccumulator`), in points. With no `pixels`, it only reads.
- `pane.explain` runs v1's `pane.explain` and adds the rectangle that the popover points at (`ExplainPopover.anchor`) and the selection's first row as libghostty reports it (`selectionFirstRow`).
- `pane.quicklook` puts libghostty's pointer on the selection's first cell, runs the path of Look Up (`quickLookTarget`), puts the pointer back, and answers the word, the point that the popover points at and the same row.

Each rectangle is in points from the top left of the view (`topLeftRect`).

`window.select` and `pane.reveal` change what a window shows (`project select`, `tab select`, `pane focus`): the model has no selection for each window, so the app does them. They run v1's `project.select`, `tab.select` and `pane.focus` with the ids that the CLI found in the model. Their names are not v1's, because the model's `tab.select` and `pane.focus` have those names. `pane.reveal` gives the wire id of the pane that got the focus.

`project.view` has no v1 verb either. It gives the CLI what v1's pane row and `--tab` read from the app: the tab's `sidebarTitle`, and the pane's `displayTitle`, `foregroundProcessName`, run state, mirror and `isLeader`. It walks the clients one time for the whole project (`AppState.sessionAttachments`).

The verbs:

- `status`
- `project list/create/select/rename/remove`. `project create --parent` is New Project Inside.
- `tab list/new/select/move/rename/close/remove/merge`. `tab move --to-project` is Move to Project (`AppState.moveNode`). `tab remove` is `tab close`. A tab and a project have the same fields that name their place in the tree: `id`, `parent` and `parentID`.
- `pane list/inspect/dump/split/focus/close/run/key/zoom/resize-split`
- `grid RxC`
- `session list/info/kill`
- `window list/new/focus/close`
- `widget list/new/set/edit/done/remove`
- `layout apply/save`
- `palette list` (the palette files of the extensions, read again each time, with the error of each one). The hidden `palette exec` is the runner of a `run:` action (`CustomPaletteLaunch`).
- `tutor`
- `ssh` (offline, the `+ssh` of ghostty natively through `SSHWrapper`)
- `skills` (offline, the agent skills below)

Rules:

- **Wire protocol** (`ControlProtocol.swift`, compiled into both targets). One request is one JSON line that ends with a newline, for each connection: `{v, id, command, args}`, with `noun.verb` commands. The responses are `{ok, data}` or `{ok:false, error:{code, message, action?}}`. The codes are in snake_case (`not_found`, `busy`, `no_surface`, `starting`, `ambiguous`).
  - The `v` of a request is the minimum version of the server that it needs. Ordinary requests stay at v1. `focus` needs v2. The handler rejects newer versions before dispatch.
  - `parent` and `toProject` need v3 (`ControlProtocol.treeFieldVersion`): an older app ignores them and makes a top-level project or reorders the tab in its own project.
  - Apps of v1 that shipped earlier ignore `v`. The CLI must therefore check newer requests against the version in the response of the server before it sends any mutation. A new version number alone cannot stop an older app from ignoring `--no-focus` in silence.
- **Server** (`ControlSocketServer`). A dedicated thread polls a non-blocking listen fd. The dispatch of each connection hops to `@MainActor`. The server starts in `applicationDidFinishLaunching`. The handler attaches in `installResponders` (early requests get `starting`). The socket has mode 0600 in a directory with mode 0700, for the same user only.
- **Handler** (`ControlHandler`). It translates and delegates only. It resolves selectors (name, UUID, index from 1). It calls the same `AppState`, `ProjectStore` and `SessionClient` methods that the UI uses. Close verbs return a typed `busy` error, and they do not stage dialogs. A session selector with no `--project` resolves in the project that holds the session (`MACTERM_SESSION` arrives in the same way). A pane in the background can therefore still reach itself while the user looks at another project.
- **Client.**
  - Discovery order: `--socket`, then `MACTERM_SOCKET` (a hint, and the client falls through when it is stale), then the paths in App Support for each flavor.
  - stdout has output only on success. The exit code is 0 for ok, 1 for an error of the app, 2 for not reachable.
  - **Targeting trap:** a `--socket` that is not pinned, from a debug harness, can hit the live app of the developer. An untargeted `pane run` then types into their focused pane.
  - `pane run` therefore types as given only what follows `--`. Before `--`, its own flags parse at any place, and plain words are typed. Any other word with a leading dash fails validation, and Macterm sends nothing.
  - Its text is one `.allUnrecognized` array that Macterm splits at the `--` by hand. A second array with `.postTerminator` fails the validation of ArgumentParser in debug builds.
  - `ssh` keeps `.captureForPassthrough`. It mirrors the own argv of ssh. It answers a leading `-h` or `--help` itself (`startsWithHelpFlag`).
- **Agent skills** (`macterm skills`). There are four Agent Skills (`macterm-panes`, `macterm-workspace`, `macterm-subagents`, `macterm-palettes`). They are `SKILL.md` files in the format of agentskills.io. They teach coding agents this CLI.
  - They are compiled into the binary from `Macterm/Control/AgentSkills/` (shared with the CLI target, like `ControlProtocol`). The CLI prints them offline: every skill after a header about the install, or one skill as it is. Agents install them themselves.
  - The Zig CLI embeds the same text as files in `server/src/cli/skills/`. `AgentSkillsTests` checks that the files are the text of `AgentSkills`. Change both together.
  - Agents load one skill at a time, so each skill embeds `AgentSkills.groundRules`.
  - We ran every example against a hermetic instance before it shipped. Keep it that way.
  - `AgentSkillsTests` runs every `macterm …` line in them against the tree of `--experimental-dump-help` of the bundled CLI. If you rename a verb or a flag, a test fails until the skills follow.
- **`tab new --no-focus` and `pane split --no-focus`** send the optional `ControlArgs.focus = false` (absent means true).
  - Creation skips the selection at the mutation of the model. It never selects and then restores. The history of tabs and panes and the selections of windows stay untouched. A split with no focus keeps the zoom. An empty project adopts its first tab with no history, because there is no selection to keep.
  - `AppState.createTab` and `splitPane` incubate only children that no window renders (this includes panes that zoom hides). Visible splits then start at their real size.
  - Every warm goes through `warmPane`: project selection, the restore of pinned tabs and the creation by the CLI. The `incubatePane` that you can inject supplies the surface. One exit closure reads `pane.projectID` at the time of the exit, so that moving a tab cannot strand it.
  - A background split starts only the new pane. The other panes of a project that no window showed yet start when the project is selected.
  - The view slot is not observed, so the warm stays synchronous with the structural redraw. A window that is ordered out still mounts new children (E2E pins this). Children that zoom hides do need incubation.
  - The start is asynchronous. It is not a promise that the shell prompt is ready when the CLI returns.
- `pane run` types through the paste path (`sendText`). `--no-submit` withholds the newline, so no submission is reported until a Return. `pane key <chord>` uses the key-encoding path (`sendKey`) and **bypasses `keyDown`**, so the interceptions of `keyDown` do not apply. A bare printable key must carry `.text`, or it encodes to nothing. `pane resize` exists only under `#if DEBUG`.
