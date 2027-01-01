# GitHub

Show the pull requests and the issues of the project's GitHub repository. The extension has two palettes:

- **GitHub Pull Requests**: Shows up to 50 open pull requests, then the 30 newest closed ones. Each row shows the number and the title. Under them are the author and the state (Open, Draft, Merged or Closed). An open pull request also shows the result of its checks.

  Select a pull request to check it out, or to show its diff or its checks in a split. You can also open it in the browser. ⌥↩ on a pull request opens it in the browser.
- **GitHub Issues**: Shows up to 100 open issues, then the 30 newest closed ones, with the author and the state.

  Select an issue to show it in a split, or to open it in the browser. ⌥↩ on an issue opens it in the browser.

On the screen of one pull request or issue, ⌥↩ on Open in Browser copies the link.

The search looks at the number, the title, the author and the state of the rows that the screen shows. After a short pause in typing, it also asks GitHub's search for the text, and adds the issues and pull requests that GitHub finds, also older ones. Type a number, with or without `#`, to find that item.

Each palette is muted outside a git repository. It is also muted in a remote project, because the commands run on this Mac and the folder of a remote project is on its host.

The extension also has two cards for the project screen. They show only in a local project whose folder is a GitHub repository:

- **Pull Requests**: Up to 20 open pull requests, with the author (and Draft) and the age. The dot shows the result of the checks: green when they pass, yellow while they run, red when one fails. A pull request with no checks has no dot.
- **Issues**: Up to 50 open issues, with the author and the age.

A small card shows the exact number of open pull requests or open issues in place of the list. Click the number to open the list in the palette.

Click a row to open its screen in the palette. Back goes to the first screen of the palette, which lists the same items and the closed ones. ⌥-click opens it in the browser. The cards refresh every 60 seconds. A list with nothing open shows "Nothing to show". A folder that is not a git repository shows "No git repository". A git repository with no GitHub remote shows "Not a GitHub repository".

Each row shows the GitHub icon of its state. The icons are [Octicons](https://github.com/primer/octicons), under the MIT license in `icons/LICENSE`.

Needs `gh`, the GitHub CLI, and a login. Run `gh auth login` in a terminal one time. When you are not logged in, the palette and the cards say so.

## Screenshots

The palette screenshots show the real pull requests and issues of macterm/macterm. The VM that took them has no git, so a small stand-in `git` told `gh` the repository.

### GitHub Pull Requests

![GitHub Pull Requests](screenshots/github-pull-requests.png)

### Project Screen

The Pull Requests and Issues cards on the project screen, with a made-up repository.

![Project Screen](screenshots/project-screen.png)

### GitHub Pull Requests, Search and Light Theme

The search "demo in the VM" finds closed and merged pull requests.

![GitHub Pull Requests, a search](screenshots/github-pull-requests-search.png)

With a light terminal theme:

![GitHub Pull Requests, light theme](screenshots/github-pull-requests-light.png)

### Pull Request

The actions of pull request #1151.

![Pull Request](screenshots/pull-request.png)

### GitHub Issues

The search "insights" finds an issue closed as not planned and issues closed as completed.

![GitHub Issues](screenshots/github-issues.png)
