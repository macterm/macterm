# GitHub

Show the pull requests and the issues of the project's GitHub repository. The extension has two palettes:

- **GitHub Pull Requests**: Shows up to 50 open pull requests, then the 30 newest closed ones. Each row shows the number and the title. Under them are the author and the state (Open, Draft, Merged or Closed). An open pull request also shows the result of its checks.

  Select a pull request to check it out, or to show its diff or its checks in a split. You can also open it in the browser. ⌥↩ on a pull request opens it in the browser.
- **GitHub Issues**: Shows up to 100 open issues, then the 30 newest closed ones, with the author and the state.

  Select an issue to show it in a split, or to open it in the browser. ⌥↩ on an issue opens it in the browser.

On the screen of one pull request or issue, ⌥↩ on Open in Browser copies the link.

The search looks at the number, the title, the author and the state of the rows that the screen shows. After a short pause in typing, it also asks GitHub's search for the text, and adds the issues and pull requests that GitHub finds, also older ones. Type a number, with or without `#`, to find that item.

Each palette is muted outside a git repository. It is also muted in a remote project, because the commands run on this Mac and the folder of a remote project is on its host.

Each row shows the GitHub icon of its state. The icons are [Octicons](https://github.com/primer/octicons), under the MIT license in `icons/LICENSE`.

Needs `gh`, the GitHub CLI, and a login. Run `gh auth login` in a terminal one time. When you are not logged in, the palette says so.
