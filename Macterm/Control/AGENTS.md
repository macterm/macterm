# The app's side of the CLI

This file loads when you work in `Macterm/Control/`. The root `AGENTS.md` has the build, the architecture and the conventions.

## The CLI and the app actions

The `macterm` CLI is the Zig binary of `server/` (`server/AGENTS.md`, "The macterm CLI"). The app ships it as `Contents/Resources/bin/macterm`, and every pane gets it in `PATH`, together with `MACTERM_SESSION`. The CLI talks to the server. The server relays the app actions to the app. The full grammar is in `80-cli.md` (in the docs of `macterm/website`).

The app has no socket of its own. v1's `control.sock` is gone: a script that sent v1's JSON with `nc -U` sends the server's method with `macterm api call`.

**A Debug action is a case of `MactermProtocol.DebugAction`**, which the generator writes from the methods with `debug_only`. `AppActions.answer` sends each one to `debugAnswer`: an exhaustive switch in a Debug build, and `unknown_method` in a Release build. Never put `#if DEBUG` in the switch of `answer`.

**The app actions** (`AppActions`) answer the methods that the server relays to the app (`window.*`, `widget.*`, `palette.list`, `tutor.render`, `layout.*`; `server/src/app_relay.zig`). `ModelConnection.serveAppActions` sends `app.serve` on each new connection. Each action takes the protocol's arguments and throws `AppActions.Failure` (`code`, `message`, `hint`): the CLI prints the message and the hint. The files are by concern: `AppActions+Windows.swift` (windows, widgets, palettes, the tutorial, layout files), `AppActions+Make.swift` (`project.new`, `tab.new`, `pane.new`, `grid`, `window.select`, `pane.reveal`), `AppActions+Askpass.swift` (`ssh.askpass`, `Macterm/Remote/AGENTS.md`), `AppActions+Targets.swift` (the selectors) and `AppActions+Debug.swift` (the Debug actions, compiled only in a Debug build). `project.new`, `tab.new`, `pane.new` and `grid` answer only the new ids: the CLI reads the rows from the model. `pane.surface` has no v1 verb: the server asks it before it types into a session or inspects one, and `AppActions` answers from the preferred surface of the pane of the session (read-only, sizes, scale) and `GhosttyApp.optionAsAlt`. `pane.pinch` (debug, design/012 §4) exists only under `#if DEBUG`: it calls `PaneZoomController.pinch(by:at:)` and `settle()`, or `reset()`, on the pane's view, and answers the zoom. `pane.capture` and `pane.hit` (debug too) run `PaneProbe` on the pane's view. `pane.password`, `pane.copy_mode`, `pane.read_only`, `pane.resize` and `project.memory` also exist only under `#if DEBUG`. They act on the local pane of the session, or on the project. `pane.copy_mode` with the action `key` has no v1 verb: it gives one chord to the view's `sendKey`, which runs the copy-mode gate of a key press, and refuses while the mode is off. `pane.type` (Debug too) gives the text to the view's `sendText`, as the keyboard does. The CLI's `pane key` and `pane run` go to the session and no surface sees them, so the e2e suite drives copy mode and the password monitor with these two (design/011 §8). `host.connect`, `host.server` and `host.disconnect` (Debug too) act on the host's ssh connection and server. Three more Debug actions serve the check of where a popover points under a sub-row scroll, with no trackpad and no Accessibility grant:

- `pane.scroll` makes a precise (pixel) scroll event of whole points that it never posts (`GhosttyTerminalNSView.preciseScrollEvent`) and gives it to the view's own `scrollWheel(with:)`. It answers the rows of the last scrollbar report and the sub-row remainder (`ScrollAccumulator`), in points. With no `pixels`, it only reads.
- `pane.explain` starts or closes Explain Output, and adds the rectangle that the popover points at (`ExplainPopover.anchor`) and the selection's first row as libghostty reports it (`selectionFirstRow`).
- `pane.quicklook` puts libghostty's pointer on the selection's first cell, runs the path of Look Up (`quickLookTarget`), puts the pointer back, and answers the word, the point that the popover points at and the same row.

Each rectangle is in points from the top left of the view (`topLeftRect`).

`window.select` and `pane.reveal` change what a window shows (`project select`, `tab select`, `pane focus`): the model has no selection for each window, so the app does them. They take the ids that the CLI found in the model. Their names are not v1's, because the model's `tab.select` and `pane.focus` have those names. `pane.reveal` gives the wire id of the pane that got the focus.

`close.judge` has no v1 verb either. The CLI asks it before `pane close`, `tab close` and `project remove`, and `pane inspect` prints its answer as `needsConfirmQuit`. It runs `AppState.judgeClose` on the panes that the GUI's close of the same target ends (a project with the projects inside it, a tab, a pane) and answers if the GUI would ask.

`project.view` has no v1 verb either. It gives the CLI what v1's pane row and `--tab` read from the app: the tab's `sidebarTitle`, and the pane's `displayTitle`, `foregroundProcessName`, run state, mirror and `isLeader`. It walks the clients one time for the whole project (`AppState.sessionAttachments`).

Rules:

- **The selectors** (`AppActions+Targets.swift`). `pane.new`, `grid`, `tab.new`, `layout.*` and `project.new --parent` get the user's words, because the app has the titles of the tabs: a project by alias (`pinned`, `scratch`, `quick`), UUID, index from 1 in tree order, name, or path of names (`Work>api` or `Work > api`, `SidebarTree.projects(atPath:in:)`); a tab by UUID, index or sidebar title; a pane by session, UUID or index. A session selector with no project resolves in the project that holds the session (`MACTERM_SESSION` arrives in the same way), so a pane in the background still reaches itself while the user looks at another project. `server/src/cli/panes.zig` has the same rules for the model.
- **No dialog for a client with no person.** `widget.remove` and `layout.apply` answer `busy` where the GUI would ask, and `force` does it.
- **`tab.new` and `pane.new` with `focus` false** select nothing.
  - Creation skips the selection at the mutation of the model. It never selects and then restores. The history of tabs and panes and the selections of windows stay untouched. A split with no focus keeps the zoom. An empty project adopts its first tab with no history, because there is no selection to keep.
  - `AppState.createTab` and `splitPane` incubate only children that no window renders (this includes panes that zoom hides). Visible splits then start at their real size.
  - Every warm goes through `warmPane`: project selection, the restore of pinned tabs and the creation by the CLI. The `incubatePane` that you can inject supplies the surface. One exit closure reads `pane.projectID` at the time of the exit, so that moving a tab cannot strand it.
  - A background split starts only the new pane. The other panes of a project that no window showed yet start when the project is selected.
  - The view slot is not observed, so the warm stays synchronous with the structural redraw. A window that is ordered out still mounts new children (E2E pins this). Children that zoom hides do need incubation.
  - The start is asynchronous. It is not a promise that the shell prompt is ready when the CLI returns.
