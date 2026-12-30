# Persistence

This file loads when you work in `Macterm/Persistence/`. The root `AGENTS.md` has the build, the architecture and the conventions.

## Persistence

- **The server keeps the model** in `~/Library/Application Support/<display name>/model.json` (design/010 §2): the projects, their tabs and panes. The app keeps what only a window needs in `gui-state.json` next to it (`GUIStateStore`): the windows, the pinned records and the desktop widgets' records. A file that does not read, or that a newer build wrote, is never written over. The wrapper configs are next to them.
- **v1's files are read once and never written**: `projects.json` (`ProjectStore.readV1`) and `workspaces_v3.json` (`V1TabsStore.load`). The import (`AppState.importV1Files`) converts them at the first launch whose model has no `imported_v1` (design/010 §8). A return to an earlier build finds them as they were. Debug builds use `Macterm Debug/`, and the Debug bundle is `Macterm Debug.app` (`PRODUCT_MODULE_NAME` stays `Macterm`). Write the space wherever you name the bundle by path.
- A `Pane` ID is its session ID, and a `SplitBranch` ID is stored too. The session name is stored exactly as given. The app gives the server each pane's live folder (`pane.set`, `AppState.persistState`), so a pane whose session is gone starts its new shell where the user was.
  - One pane is one session. A v1 tab from a build with `pane mirror` (now removed) can hold two panes on one session: the import keeps the first pane alone (`V1TabsSerializer.withoutRepeatedSessions`), across the whole file: the tabs of projects first, then pinned tabs, the quick terminal and desktop widgets.
  - Only an explicit Apply Layout applies a declared layout (palette, menu, sidebar menu, `layout apply`), as `tab.layout` requests. When you select a project or start Macterm again, Macterm never reads it.
- **A directory is not an identity**. `ProjectStore.create` always appends a new project. `findOrCreate` exists only for callers that must be idempotent (the `open-project` hook of `BenchmarkControl`, and the folder rows of the palette).
- Project declarations are YAML in `~/.config/macterm/projects/`. All build flavors share them. They look at the `$HOME` env first, through `ProjectPath.currentHome`.
  - `name:` is for display only. When Settings → General → Layouts makes a project from the file, each `>` in it becomes a hyphen, and a slash stays (`ProjectStore.allowedName`). `path:` is the identity (scp-style, with `~` when Macterm writes it). `tabs:` is optional.
  - The schema is `assets/project.schema.json`. Keep them in sync.
  - Only an explicit Save Layout and the editor of the user write a file. Only Settings → General → Layouts → Remove deletes it.
  - **A save reads every pane, also one that no window showed** (`AppState.layoutReadings`). Such a pane has no view and no link, so a local one is read from the shell that `session.list` gives, and a remote one from `session.inspect`, which the local server sends to the host. **A save never drops a `run:` of a pane that it cannot read** (`AppState.refuseLossySave`): with such a pane and a `run:` or a `shell:` in the file, the save refuses and the file stays. A command of root is such a pane, because its arguments do not show. A remote pane has no `shell:`.
  - **A remote pane reads only when its host answers** (`LayoutPaneReading.remote`). The command line that its link last reported is not an answer: a lost host can run something else.
  - **An apply reads what runs in the same way** (`AppState.applyLayout`). A pane that it cannot read is not idle: no leaf takes it, so the apply asks before it closes it. A pane with no session is idle.
  - Matching is by the canonical `path:`. The slug of the name of the project breaks a tie when one directory backs several projects (`ProjectSlug.owns`). Macterm surfaces duplicates. It never deletes them.
- `save` records `run:` as the command in front. It records `shell:` only for a shell that is not the default. `apply` (`LayoutReconciler`) matches by the same `(run, cwd)`. Files that do not parse surface `LayoutFileError`. An empty `tabs:` is a bare declaration.
- **A `run:` line must run the same again, or Macterm does not write it** (`RunLine`, issue 1460).
  - `session.inspect` gives the line that the shell ran (the session's OSC 133 marks) and the arguments of each process of the job (`server/src/job.zig`). The line keeps quotes and pipes. It counts only when its words are those arguments, because output in a pane can write the marks. A word that the shell expands counts only when Macterm expands it to the same arguments: `~` and `$HOME` with the `home` of the session, and a file pattern with `glob` in the folder of a local pane. A backtick, `$(`, another variable, braces and `**` match nothing. A line with what the job cannot show (a redirect to a file, a variable before the command, a list of commands) gives no line at all.
  - With no line that matches, one command whose input and output are the terminal gets its arguments, quoted. A pipe, a redirect or a list of commands then has no line.
  - A title that a program sets counts only with its whole line (`npm run dev`), never with one word.
  - A save leaves out a command with no line and names each one with its tab (`LeftOutCommand`). It refuses when the file has a `run:` or a `shell:`.
  - A session of an older build gives no line and no job. A local pane then reads its leader. A remote pane has no line.
  - Pinned tabs and desktop widgets read the arguments only (`ProcessInspector.runningCommand`). A command with no line keeps their old `run:`.
- **A leaf with `markdown:` is a pane that shows the file** (design/019 §2).
  - The path resolves as `cwd:` does (`LayoutBuilder.resolveMarkdown`). The leaf has no `cwd`, `run` or `shell` (`LayoutPane.markdownProblem`).
  - `save` writes the file of such a pane. `apply` keeps an open pane that shows the same file on the same host, and never gives it to a shell leaf.
  - `apply` does not ask before it closes such a pane, because no process ends (`Plan.isDestructive`).
  - The server takes only an absolute path. `apply` and the reader of `pinned.yaml` refuse a file with no absolute path on the host (`LayoutFileError.markdownPath`).
  - An older build reads such a leaf as a shell.
- `LayoutFile` has no form on disk. Do not add helpers to load or serialize it.
- **`~/.config/macterm/cards.yaml` is the arrangement of the cards** (`CardLayoutStore`, schema `assets/cards.schema.json`: keep them in sync, `CardLayoutStoreTests` checks the keys). `screen:` has `card`, `size`, `column` and `row`. `insights:` has `card`, in order. `seen:` is a list of card ids. No file and an empty file read as absent: the arrangement is then derived (`Macterm/Palette/AGENTS.md`). A `column` that is not 0 to 5, or a `row` that is not 0 to 999, makes the file not valid (`CardLayoutFile.ScreenEntry.lastRow`), so the lattice never overflows. A file that does not read is never written over. At its start, the app moves a `panels.yaml` of the time before cards to `cards.yaml` one time (`CardLayoutStore.moveOldFile`): `panel:` becomes `card:`. With `cards.yaml` there, both files stay as they are.
- **`~/.config/macterm/settings.yaml` is the settings file** (`SettingsFileStore`, design 022, schema `assets/settings.schema.json`). No part of the app reads its settings from it yet, and nothing makes the store: no file is written on a user's Mac.
  - `SettingsKey.all` is the one list of the keys, with the kind, the limits and the default of each. `SettingsKeyTests` compares it with the schema. A new key goes in both.
  - The file has a key only when its value was not the default at the time of a change. A key that is in the file stays in it.
  - **A write changes only the lines of its key** (`SettingsFileEditor`). It reads the file again first. Never write the file with Yams: Yams drops the comments. A comment inside an old value goes above the key. The editor parses its own result and refuses a change that would change anything else (`SettingsFileError.notEditable`).
  - A write with no value removes the key (`SettingsFileStore.set`), for a setting whose "not set" is not a value: the bold and italic fonts.
  - **Macterm never writes over a file that it cannot read**: not a bad file, and not a file with a newer `version:` or one that does not read. The last good values stay, also at the next launch (`SettingsFileLocation.lastGood`).
  - A write goes to the target of a symlink (`ResolvedPath`). An atomic write to the path of a link replaces the link.
  - An unknown key, a wrong value and a value out of range are problems (`SettingsFileContents.problems`). They never change the file.
  - The watcher watches folders (`SettingsFileWatcher`), because an editor and `git checkout` replace the file. A file that is gone gives the defaults after one second.
  - Font and theme names go in the config of libghostty, so `SettingsKey` refuses a quote, a line break and a control character in them. No key can run a program.
  - The Debug app has `settings.debug.yaml`, copied from `settings.yaml` one time. A test run and a scripted run never get the folder of the user (`SettingsFileLocation`).
- **The tab of the quick terminal is the one tab of a hidden project** (`alias: quick`, design/010 §11), so the server keeps it as any tab.
  - `AppState` adopts `QuickTerminalService.shared.splitState` one time (`adoptQuickTerminal`, which you can inject at init for tests). The state is a view of that project, and `ensureTab` makes the project and its tab when they are not there. The panes connect only when the panel is shown for the first time, so until then they have zero clients.
  - Results: a quit kills nothing and confirms nothing while the session server is bundled. A close of a pane in the panel ends its session.
- The confirmation of an apply and each layout error show in the terminal window that asked, never in Settings (`PendingDialogAlert`, `AppState.dialogWindowID`).
