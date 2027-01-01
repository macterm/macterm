---
name: macterm-workspace
description: Build a Macterm workspace and make it persist, with the macterm CLI. Find or create the project for a directory, open tabs that run commands, split panes and grids, name tabs, then save the layout to its YAML file in ~/.config/macterm/projects and apply it again later. It also explains what keeps running after you quit Macterm or restart the Mac, and it covers windows and remote (ssh) projects. Use when asked to set up, arrange, save or restore a Macterm project, tab or pane layout, to make a dev environment come back with its commands running, or to add a local directory or a remote host as a Macterm project.
---

# Building a Macterm workspace

A project is a directory, or a directory on a remote host. It appears as a section of the sidebar of
Macterm. It holds tabs. Each tab is a tree of split panes. Each pane is a shell that runs in a
persistent session. A window shows one project at a time.

## Ground rules

- **Reaching the CLI.** Inside a Macterm pane, `macterm` is in `PATH`, and `$MACTERM_SESSION` names that
  pane. A pane command with no target acts on the pane that it runs in, except `pane close`, which always needs `--pane` or `--session`. In any other place, run
  `/Applications/Macterm.app/Contents/Resources/bin/macterm`. Macterm must be running.
- **Targeting.** `--session <name>` is the stable address. Session names come from `macterm pane list`.
  They stay the same after the user quits and starts Macterm again. The CLI finds a session in the project
  that holds it. `--pane pane:2` is the second pane of the active tab (add `--tab` for another tab). It
  changes when splits change. An explicit target always wins over the fallback. Inside Macterm, the
  fallback is your own pane. Outside Macterm, it is the focused pane of the user.
- **Text after `--`.** In `pane run`, put the text after `--`. Macterm types it exactly as you wrote it:
  `macterm pane run --session macterm-api-8f327ce4a3f8 -- "ls -la"`. Before `--`, `pane run` reads its own
  flags at any place. It refuses a word that starts with `-` and types nothing.
- **One argument.** `pane run` joins its arguments with spaces after your shell removes their quotes.
  Pass the command line as one quoted string. The quotes inside it then stay.
- **The user's shell.** Macterm types the text into the login shell of the user. This can be nushell or
  fish. Put redirects, pipes, `&&`, variables and globs in `/bin/sh -c '…'`. Or write a script file and
  type `/bin/sh /path/to/script.sh`.
- **No terminal yet.** A pane in a tab that was never on the screen has no terminal. `pane run`, `key`,
  `dump` and `inspect` answer `no_surface`, and its `--run` command did not start. `macterm tab select`
  shows the tab. It also changes what the user sees.
- **`read_only` means ask.** The user can make a pane read-only. Then `pane run` and `pane key` answer
  `read_only` and type nothing. `macterm pane inspect` shows `read-only`. Do not try to turn it off. Ask
  the user.
- **A remote pane needs its host's connection.** `pane run`, `pane key`, `pane dump` and `pane inspect`
  reach a pane on a host only while Macterm's ssh connection to that host is up. Otherwise they answer
  `is not connected` and do nothing. Ask the user to open Macterm, which connects the host.
- **Wait for a sentinel, not for a fixed time.** Make the command create a file when it ends, or print a
  marker that you assemble at run time: `printf done-%s 4f1c` prints `done-4f1c`. The echoed command line
  never contains it. Use a new random token each time. Give each wait loop a deadline.
- **Look before you close.** Closing a pane, a tab or a project ends the programs that run in it, and by
  default Macterm does not refuse. First read `macterm pane inspect` for each pane: the foreground process
  is the shell itself when nothing runs. If a program runs there that you did not start, ask the user.
- **`busy` means ask.** Closing a pane, a tab or a project answers `busy` while a program runs there, if
  the user set Ask before closing to When a program runs or Always in Macterm's Settings (General → Closing). `layout apply` answers `busy` each
  time that it would close a pane. Nothing changed at that point. Ask the user before you try again with
  `--force`. That flag closes them anyway and ends the programs that run in them.
- **Results.** Exit 0 is success. Exit 1 means that Macterm refused the command (stderr says why). Exit 2
  means that no Macterm is reachable. Exit 64 means that the command line is malformed. stdout has output
  only on success. Every command except `macterm ssh` accepts `--json`.

## 1. Find the project, or create it once

`project create` is not idempotent. Each call adds another project, also for the same directory. Look
before you create:

```sh
macterm project list --json
```

Each project has an `id`, a `name`, a `path` and a `parent`. A project can hold other projects. The `parent`
is the project path of the project that holds it (`Work > api`), or empty at the top level. If a project already has your
directory, select it. If not, create it one time:

```sh
macterm project select api
macterm project create ~/dev/api --name api --select
```

`--select` makes the new project the active project. The active project is the project that the user
looks at. `--parent Work` puts the new project in the project `Work`, as its last project. In later
commands, name projects by `name`, project path or `id` (`--project api`, `--project "Work>api"`: quote a
path, because a shell reads `>`). If two projects have the same name, the answer is `ambiguous`, so pass
the `id`. `macterm project remove <id>` removes a duplicate. It does not touch any file, but it kills the
sessions of that project and of every project inside it.

## 2. Open tabs, split panes

`tab new` opens a tab in the active project, unless you pass `--project`. The new tab becomes the active
tab of that project, so the view of the user switches to it. `--run` types a command into its new
shell:

```sh
macterm tab new --project api --run "npm run dev" --json
```

In the reply, `tabs[0]` has the `index` and the `id` of the new tab. Split that tab by naming it.
Inside a pane, a split with no target splits the pane that you are in:

```sh
macterm pane split --project api --tab 2 --direction down --run "npm test -- --watch" --json
macterm tab rename --project api 2 server
```

- `--direction` is `right`, `left`, `down`, `up` or `auto` (along the longer side). The new pane starts
  in the directory of its source pane. A new tab starts in the project root. In the reply, `panes[0]`
  is the new pane, with its `session`.
- `macterm grid 2x2 --project api --tab 3 --run "tail -f log/dev.log"` splits the focused pane of a tab
  (or the pane that `--session` or `--pane` names) into an even grid of rows × columns. The grid has
  at most 16 cells. `--run` goes to every new pane. The source pane keeps its shell.
- `macterm pane resize-split --session macterm-api-8f327ce4a3f8 --axis horizontal --ratio 0.6` moves
  the divider of the nearest side-by-side split around that pane (`--axis vertical` for a stacked
  split).
- `macterm tab rename --project api 2 --reset` restores the automatic title, which is the name of the
  running program.
- `macterm tab move --project api 3 1` makes tab 3 the first tab.
- `macterm tab move --project api 3 --to-project web` moves tab 3 to the end of the tabs of `web`. Its
  panes and their sessions go with it. Add a slot (`3 1 --to-project web`) to make it the first tab of
  `web`. In `macterm tab list --json`, the `parent` and the `parentID` of a tab name its project.
- `macterm tab remove --project api 3` is the same as `macterm tab close --project api 3`.
- `macterm open docs/plan.md` opens a text file of this Mac beside the focused pane, or the pane that
  you are in. The user's setting decides what shows a Markdown file: a Markdown pane, or the user's
  editor. Each other text file opens in the editor. It takes the `--direction`, `--no-focus` and target
  options of `pane split`. When a Markdown pane of that tab shows the file already, that pane gets the
  focus.

Add `--no-focus` to `tab new` or `pane split` to start the new terminal with no change to the
selection, the focus history or the zoom. If the app is too old for `--no-focus`, the command fails
(exit 1) before it creates anything. It does not switch the focus in silence. The shell starts also in
a hidden tab or project. Wait for its shell prompt before you use `pane run`. Without that flag, a tab
in another project that nobody viewed can have no terminal yet. Its `--run` command waits, and
`pane run` answers `no_surface` until someone views the tab.

## 3. Save the layout, apply it later

```sh
macterm layout save --project api
```

This writes the live workspace to `~/.config/macterm/projects/api.yaml`. The file has the name of the
project, but Macterm matches it to the project by `path:`. It never uses the file name:

```yaml
name: api
path: ~/dev/api
tabs:
  - name: server
    split:
      direction: vertical
      ratio: 0.5
      first: { run: "npm run dev" }
      second: { run: "npm test -- --watch" }
  - cwd: web
```

- A tab is one pane (`cwd`, `run` and `shell`, all optional, and `{}` is a plain shell) or a `split`.
  A `split` has a `direction` (`horizontal` is side by side, `vertical` is stacked), a `ratio` from 0
  to 1 (the default is 0.5), and the children `first` and `second`. Each child is a pane or another
  split. `name` gives the tab a title.
- `cwd` is relative to the project root. Macterm types `run` into the shell of the pane when the pane
  starts, so the shell is still there after the command exits. `shell` replaces the login shell for
  that pane.
- Save records the current foreground command of each pane as its `run:`. Save while the commands that
  you want are running. You can edit the file afterwards, but the next `layout save` writes it again.
- Its first line names the schema:
  `https://macterm.thdxg.dev/schemas/project.schema.json`.

```sh
macterm layout apply --project api
```

This changes the live tabs to match the file. Macterm keeps the panes that match. It creates the
missing panes. It closes the panes that the file does not declare. A pane with a `run:` matches a live
pane that runs that command in that directory. A plain shell reuses any idle shell, in any place, so its
`cwd` applies only to a pane that Macterm creates. If the result would close a pane, the answer is
`busy` and nothing changes. Tell the user what would close. Run the command again with `--force` only
if the user agrees. A file that only adds tabs or panes applies at once.

## 4. What persists

- **Quitting Macterm** disconnects the session of every pane. When Macterm starts again, it
  connects each pane to its session again, with its scrollback and running programs. A session ends
  only when you close its pane, tab or project.
- **A restart of the Mac** ends the local sessions. Those panes come back as new shells in their last
  directory, with no commands. The sessions of remote projects run on the host, so they keep running.
- **The layout file** is applied only by an explicit `layout apply`, or by Apply Layout in the app.
  When you select a project or start Macterm again, Macterm restores the last live state. It never
  reads the file.
- **Addresses:** session names never change. Pane ids are new at every start. The `pane:N` numbers
  change each time that the splits of a tab change.
- **Pinned tabs** belong to no project. They are above the projects in the sidebar. They run their
  commands again each time that their sessions are gone, also after a restart of the Mac. You pin a
  tab in the app. In the CLI, `--project pinned` addresses the pinned tabs when one exists. They are
  declared in `~/.config/macterm/pinned.yaml`, which Macterm keeps up to date. An edit there applies
  at the next start. `layout save` and `layout apply` do not touch them.

## Windows

```sh
macterm window list
macterm window new
macterm project select api --window 2
macterm window close --window 2
```

`window new` opens another window on the current project. `project select` and `tab select` accept
`--window`, to act on a window other than the focused window. A tab that is open in two windows is live
in one window and mirrored in the other. The last window hides and does not close.

## Remote projects

The path of a project can be a directory on another machine, `[user@]host:dir`. Use a `Host` alias from
`~/.ssh/config` as the host. Port, user and keys come from that file. They never come from Macterm.

```sh
macterm project create devbox:~/dev/api --name api-devbox
```

`project create` connects to the host first and adds nothing when the folder is not there
(`not_found`) or when the host does not answer (`internal`).

Every pane of that project runs a session of Macterm's server on the host over ssh. You sign in
interactively in the pane. At the first connection, Macterm installs its server on the host after
you agree. A host where you do not agree, or that Macterm does not support, gets plain ssh shells
that end with the connection. Sessions of Macterm's server keep running when you
quit Macterm, when the connection drops and when you restart the Mac. Commands that you type into a
remote pane run on the host. The sentinel files that they create are on the host too.

## Keeping this skill current

This file came from `macterm skills macterm-workspace`. If Macterm rejects a command shown here, the CLI changed
after you installed the skill. Install the skill again from the output of that command.
