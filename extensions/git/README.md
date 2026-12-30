# Git

Browse the branches and the worktrees of the project. The extension has two palettes:

- **Git Branches**: Switch to a branch, or show its log or its diff against HEAD, in a split. The branch with the latest commit is first. Each row shows the age of the latest commit of the branch (5m, 3h, 2d). The branch that is checked out shows "Current".
- **Git Worktrees**: Open a new tab in another worktree of the repository. Each row shows the branch over the path. ⌥↩ opens the worktree in a split. The list does not show the worktree that the project is in, or a worktree whose directory is gone.

Each palette is muted outside a git repository.

The extension also has three cards. Status and Branches are for the project screen only, because Project Insights already shows the Git state. Worktrees is on the project screen and in Project Insights. Status refreshes every 15 seconds, and the other cards every 60 seconds. A folder that is not a Git repository shows "No git repository".

- **Status**: the branch, the number of commits ahead (↑) and behind (↓) of its upstream branch, and the number of changed files. It can be small or medium. Click a line to run `git status` in a split. A branch with no upstream branch shows "No upstream".
- **Branches**: the rows of Git Branches. Click a row to open its actions in the palette.
- **Worktrees**: the rows of Git Worktrees. Click a row to open a tab in the worktree. ⌥-click opens it in a split. A repository with no other worktree shows "Nothing to show".

Needs `git`.

## Screenshots

### Branches

![Branches](screenshots/branches.png)

### Project Screen

![Project Screen](screenshots/project-screen.png)

### Branch

![Branch](screenshots/branch.png)

### Worktrees

![Worktrees](screenshots/worktrees.png)
