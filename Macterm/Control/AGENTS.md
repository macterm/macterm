# The app's side of the CLI

This file loads when you work in `Macterm/Control/`. The root `AGENTS.md` has the build, the architecture and the conventions.

## The CLI and `control.sock`

The `macterm` CLI is the Zig binary of `server/` (`server/AGENTS.md`, "The macterm CLI"). The app ships it as `Contents/Resources/bin/macterm`, and every pane gets it in `PATH`, together with `MACTERM_SOCKET` and `MACTERM_SESSION`. The CLI talks to the server. The server relays the app actions to the app. The full grammar is in `80-cli.md` (in the docs of `macterm/website`).

The app also keeps v1's `<App Support>/control.sock` (`ControlSocketServer`). The CLI does not use it. `macterm askpass` and scripts that speak v1's JSON with `nc -U` do. `ControlCommandFreezeTests` has the list of the verbs that it answers. The model verbs of the CLI are model methods of the server, not verbs of `control.sock`.

**`control.sock` is frozen** (design/011). Do not add a command to it. A new verb goes into the server protocol as an app action that the server relays to the app. `ControlCommandFreezeTests` pins the list of commands.

**A Debug action is a case of `MactermProtocol.DebugAction`**, which the generator writes from the methods with `debug_only`. `AppActions.answer` sends each one to `debugAnswer`: an exhaustive switch in a Debug build, and `unknown_method` in a Release build. Never put `#if DEBUG` in the switch of `answer`.

**The app actions** (`AppActions`) answer the methods that the server relays to the app (`window.*`, `widget.*`, `palette.list`, `tutor.render`, `layout.*`; `server/src/app_relay.zig`). Each one runs the v1 verb of the same name through `ControlHandler.handle`, so the two ways in cannot disagree while `control.sock` is there. A v1 error keeps its message, and its `action` becomes the protocol's `hint`. `ModelConnection.serveAppActions` sends `app.serve` on each new connection. `project.new`, `tab.new`, `pane.new` and `grid` run `project.create`, `tab.new`, `pane.split` and `grid`, and answer only the new ids: the CLI reads the rows from the model. `pane.surface` has no v1 verb: the server asks it before it types into a session or inspects one, and `AppActions` answers from the preferred surface of the pane of the session (read-only, sizes, scale) and `GhosttyApp.optionAsAlt`. `pane.pinch` (debug, design/012 §4) exists only under `#if DEBUG`: it calls `PaneZoomController.pinch(by:at:)` and `settle()`, or `reset()`, on the pane's view, and answers the zoom. `pane.capture` and `pane.hit` (debug too) run `PaneProbe` on the pane's view. `pane.password`, `pane.copy_mode`, `pane.read_only`, `pane.resize` and `project.memory` also exist only under `#if DEBUG`. They run v1's Debug verb of the same name on the local pane of the session, or on the project. `pane.copy_mode` with the action `key` has no v1 verb: it gives one chord to the view's `sendKey`, which runs the copy-mode gate of a key press, and refuses while the mode is off. `pane.type` (Debug too) gives the text to the view's `sendText`, as the keyboard does. The CLI's `pane key` and `pane run` go to the session and no surface sees them, so the e2e suite drives copy mode and the password monitor with these two (design/011 §8). `host.connect`, `host.server` and `host.disconnect` (Debug too) run v1's verb of the same name on the host. Three more Debug actions serve the check of where a popover points under a sub-row scroll, with no trackpad and no Accessibility grant:

- `pane.scroll` makes a precise (pixel) scroll event of whole points that it never posts (`GhosttyTerminalNSView.preciseScrollEvent`) and gives it to the view's own `scrollWheel(with:)`. It answers the rows of the last scrollbar report and the sub-row remainder (`ScrollAccumulator`), in points. With no `pixels`, it only reads.
- `pane.explain` runs v1's `pane.explain` and adds the rectangle that the popover points at (`ExplainPopover.anchor`) and the selection's first row as libghostty reports it (`selectionFirstRow`).
- `pane.quicklook` puts libghostty's pointer on the selection's first cell, runs the path of Look Up (`quickLookTarget`), puts the pointer back, and answers the word, the point that the popover points at and the same row.

Each rectangle is in points from the top left of the view (`topLeftRect`).

`window.select` and `pane.reveal` change what a window shows (`project select`, `tab select`, `pane focus`): the model has no selection for each window, so the app does them. They run v1's `project.select`, `tab.select` and `pane.focus` with the ids that the CLI found in the model. Their names are not v1's, because the model's `tab.select` and `pane.focus` have those names. `pane.reveal` gives the wire id of the pane that got the focus.

`close.judge` has no v1 verb either. The CLI asks it before `pane close`, `tab close` and `project remove`, and `pane inspect` prints its answer as `needsConfirmQuit`. It runs `AppState.judgeClose` on the panes that the GUI's close of the same target ends (a project with the projects inside it, a tab, a pane) and answers if the GUI would ask.

`project.view` has no v1 verb either. It gives the CLI what v1's pane row and `--tab` read from the app: the tab's `sidebarTitle`, and the pane's `displayTitle`, `foregroundProcessName`, run state, mirror and `isLeader`. It walks the clients one time for the whole project (`AppState.sessionAttachments`).

The verbs of the CLI:

- `status`
- `project list/create/select/rename/remove`. `project create --parent` is New Project Inside.
- `tab list/new/select/move/rename/close/remove/merge` (`tab merge` only on `control.sock`: the Zig CLI does not have it). `tab move --to-project` is Move to Project (`AppState.moveNode`). `tab remove` is `tab close`. A tab and a project have the same fields that name their place in the tree: `id`, `parent` and `parentID`. `parent` is the path of names of the project that holds it (`Work > api`). A project selector can be a path of names (`Work>api` or `Work > api`, `SidebarTree.projects(atPath:in:)`); a shell needs it in quotes.
- `pane list/inspect/dump/split/focus/close/run/key/zoom/resize-split`
- `grid RxC`
- `session list/info/kill`
- `window list/new/focus/close`
- `widget list/new/set/edit/done/remove`
- `layout apply/save`
- `palette list` (the palette files of the extensions, read again each time, with the error of each one). The hidden `palette exec` is the runner of a `run:` action (`CustomPaletteLaunch`).
- `tutor`
- `ssh` (offline, the `+ssh` of ghostty)
- `skills` (offline, a notice that `macterm mcp` replaces the skills)

Rules:

- **Wire protocol of `control.sock`** (`ControlProtocol.swift`). One request is one JSON line that ends with a newline, for each connection: `{v, id, command, args}`, with `noun.verb` commands. The responses are `{ok, data}` or `{ok:false, error:{code, message, action?}}`. The codes are in snake_case (`not_found`, `busy`, `no_surface`, `starting`, `ambiguous`).
  - The `v` of a request is the minimum version of the server that it needs. Ordinary requests stay at v1. `focus` needs v2. The handler rejects newer versions before dispatch.
  - `parent` needs v3 (`ControlProtocol.treeFieldVersion`): an older app ignores it and makes a top-level project.
- **Server** (`ControlSocketServer`). A dedicated thread polls a non-blocking listen fd. The dispatch of each connection hops to `@MainActor`. The server starts in `applicationDidFinishLaunching`. The handler attaches in `installResponders` (early requests get `starting`). The socket has mode 0600 in a directory with mode 0700, for the same user only.
- **Handler** (`ControlHandler`). It translates and delegates only. It resolves selectors (name, UUID, index from 1). It calls the same `AppState`, `ProjectStore` and `SessionClient` methods that the UI uses. `widget.remove` and `layout.apply` return a typed `busy` error, and they do not stage dialogs. A session selector with no `--project` resolves in the project that holds the session (`MACTERM_SESSION` arrives in the same way). A pane in the background can therefore still reach itself while the user looks at another project.
- **`tab new --no-focus` and `pane split --no-focus`** come as the optional `ControlArgs.focus = false` (absent means true).
  - Creation skips the selection at the mutation of the model. It never selects and then restores. The history of tabs and panes and the selections of windows stay untouched. A split with no focus keeps the zoom. An empty project adopts its first tab with no history, because there is no selection to keep.
  - `AppState.createTab` and `splitPane` incubate only children that no window renders (this includes panes that zoom hides). Visible splits then start at their real size.
  - Every warm goes through `warmPane`: project selection, the restore of pinned tabs and the creation by the CLI. The `incubatePane` that you can inject supplies the surface. One exit closure reads `pane.projectID` at the time of the exit, so that moving a tab cannot strand it.
  - A background split starts only the new pane. The other panes of a project that no window showed yet start when the project is selected.
  - The view slot is not observed, so the warm stays synchronous with the structural redraw. A window that is ordered out still mounts new children (E2E pins this). Children that zoom hides do need incubation.
  - The start is asynchronous. It is not a promise that the shell prompt is ready when the CLI returns.
- `pane run` types through the paste path (`sendText`). `--no-submit` withholds the newline, so no submission is reported until a Return. `pane key <chord>` uses the key-encoding path (`sendKey`) and **bypasses `keyDown`**, so the interceptions of `keyDown` do not apply. A bare printable key must carry `.text`, or it encodes to nothing. `pane resize` exists only under `#if DEBUG`.
