# GitHub

Show the pull requests and the issues of the project's GitHub repository. The extension has two palettes:

- **GitHub Pull Requests**: The open pull requests, then the 30 that closed last. Each row shows the number and the title, and under them the author, the state (Open, Draft, Merged or Closed) and the result of the checks. Select a pull request to check it out, show its diff or show its checks in a split, or to open it in the browser. ⌥↩ on the Open in Browser row copies the link. ⌥↩ on a pull request opens it in the browser.
- **GitHub Issues**: The open issues, then the 30 that closed last, with the author and the state. Select an issue to show it in a split, or to open it in the browser. ⌥↩ on the Open in Browser row copies the link. ⌥↩ on an issue opens it in the browser.

You can search by the number, the title, the author or the state. For example, type `merged` to see only the merged pull requests.

Each palette is muted outside a git repository, and in a remote project: the commands run on this Mac, and a remote project's folder is on its host.

Needs `gh`, the GitHub CLI, and a login. Run `gh auth login` in a terminal one time. When you are not logged in, the palette says so.
