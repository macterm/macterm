# Claude Code

Start a Claude Code session, or resume one of the sessions of a project. The three most recent sessions are first. All other sessions are one level down. Each session has the name that you set with `/rename`. If you did not set a name, it has the title that Claude Code made. Each row shows when you last used the session, and its git branch.

Press ⌥↩ (or ⌥-click) to open a session in a split. Without it, a session opens in a new tab.

The extension also has a **Sessions** card for the project screen and Project Insights. It shows the 8 latest sessions of the project, with the git branch and the time since you last used each one. Click a row to resume the session in a new tab. ⌥-click resumes it in a split. The card refreshes every 60 seconds. A project with no session shows "Nothing to show". While Claude Code is not installed, the card shows "Claude Code is not installed", and the palette is muted.

Needs `claude` and `jq`.

## Screenshots

### Claude Code

![Claude Code](screenshots/claude-code.png)

### Project Screen

![Project Screen](screenshots/project-screen.png)

### All Sessions

![All Sessions](screenshots/all-sessions.png)
