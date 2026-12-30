<h1 align="center">
  <img src="./assets/icon.png" width="128" />
  <br />
  Macterm
</h1>

<p align="center">
  A feature-rich macOS terminal built to be pleasant, native, and lightweight.
</p>

<p align="center">
  <a href="https://github.com/macterm/macterm/releases/latest">
    <img src="https://img.shields.io/github/v/release/macterm/macterm?label=version&color=blue" alt="Latest version" />
  </a>
  <a href="https://github.com/macterm/macterm/releases">
    <img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Fmacterm%2Fmacterm%2Fbadges%2Fdownloads.json" alt="Total downloads" />
  </a>
  <a href="https://github.com/macterm/macterm/actions/workflows/checks.yml">
    <img src="https://img.shields.io/github/actions/workflow/status/macterm/macterm/checks.yml?branch=main&label=checks" alt="CI status" />
  </a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+" />
</p>

<p align="center">
  <a href="https://macterm.thdxg.dev"><b>Website</b></a> ·
  <a href="https://macterm.thdxg.dev/docs"><b>Docs</b></a> ·
  <a href="https://github.com/macterm/macterm/releases"><b>Releases</b></a> ·
  <a href="https://www.reddit.com/r/macterm"><b>Reddit</b></a>
</p>

![Macterm's vertical project sidebar beside an editor pane and a shell pane](./assets/hero.png)

<p align="center">
  <a href="https://macterm.thdxg.dev/#features"><b>Watch demos →</b></a>
</p>

## Install

Macterm 2 needs a Mac with Apple silicon and macOS 14 or later. On an Intel Mac, use [Macterm 1.33.2](https://github.com/macterm/macterm/releases/tag/v1.33.2), the last version for Intel. The host of a remote project can still be an Intel Mac.

### Homebrew

```bash
brew install --cask macterm/tap/macterm
```

The cask removes the Gatekeeper quarantine attribute when it installs. The app then starts with no extra prompts.

### From Releases

Download the latest `.dmg` from [Releases](https://github.com/macterm/macterm/releases). Open it and drag Macterm to Applications. The app has no Apple Developer certificate signature, so clear the quarantine flag one time:

```bash
xattr -cr /Applications/Macterm.app
```

After that, Sparkle installs updates. It checks an EdDSA signature on each update. You do not need `xattr` again.

## Features

- **Session persistence**: your shells keep running when you quit, and every pane returns when you start Macterm again.
- **Vertical project sidebar**: projects and their tabs in a native macOS sidebar.
- **Splits and multiplexing**: split panes, drag a pane onto another, and move a pane to its own tab.
- **Remote projects**: open a folder on another machine over SSH. Its shells keep running on that machine.
- **Pinned tabs**: keep a tab above your projects. It starts with Macterm.
- **Command palette**: press <kbd>⌘P</kbd> for every command, with its keybind on the row.
- **Extensions**: add palettes for Git, Docker, Kubernetes, SSH and Claude Code, and cards for the project screen, or write your own in YAML.
- **Save and restore layouts**: the tabs, splits and commands of a project in one YAML file.
- **Control CLI**: scripts and coding agents control Macterm with the `macterm` command.
- **Tab switcher**: hold the recent-tab keybind to pick a tab from live previews.
- **Copy mode**: move through the scrollback and select text with the keys of Vim or Helix.
- **Animations**: scrolling, splits and the cursor glide into place.
- **Quick terminal**: a drop-down terminal over any app, with a global keybind.
- **Desktop widgets**: a terminal on your desktop, in the grid and shape of the macOS widgets.
- **Password autofill**: Macterm saves the passwords that you type at a prompt and fills them in again.
- **Adaptive background**: the window takes the background color of the running program.
- **Your Ghostty settings come along**: at its first start, Macterm copies your theme, colors, font and other settings from your Ghostty config. It tells you what it could not copy.

## Configuration

Your settings are in one file, `~/.config/macterm/settings.yaml`, which Settings writes too. See the [configuration docs](https://macterm.thdxg.dev/docs/configuration) for the settings and the defaults.

## Extensions

An extension streamlines your workflows for Git, Docker, Kubernetes, SSH, coding agents and more. Currently, it adds screens to the command palette, and cards that you add to the project screen with Customize ([example](extensions/git/README.md)). More capabilities are planned on the roadmap.

**To install:** open **Settings → Extensions**, find the extension and click **Install**. Its palettes appear at once in the **Palettes** section of the command palette (<kbd>⌘P</kbd>).

**To create your own:** make a folder in `~/.config/macterm/extensions/` with an `extension.yaml` file and a `palettes/` folder of YAML files. See the [extension docs](https://macterm.thdxg.dev/docs/extensions) for more detail.

**To contribute:** Open a PR to add your extension folder to [`extensions/`](extensions/).

## Cookbook

The community shares workflows and recipes: layouts, keybinds and scripts that people run with Macterm. For example:
- [Use one set of <kbd>⌃hjkl</kbd> keybinds to move between Neovim splits and Macterm panes](https://github.com/macterm/macterm/discussions/217)
- [Drive an interactive program from a script](https://github.com/macterm/macterm/discussions/218)
- [Give a coding agent control of Macterm](https://github.com/macterm/macterm/discussions/219)
- [A Neovim plugin that moves focus between Neovim splits and Macterm panes with the same directional keybinds](https://github.com/macterm/macterm/discussions/459)

Do you have a recipe? [Start a Cookbook topic](https://github.com/macterm/macterm/discussions/new?category=cookbook). Anyone can post a recipe, and anyone can use one.

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md) for setup, build and pull request rules.

> [!NOTE]
> This project has no relation to [MacTerm](https://github.com/kmgrant/macterm), an earlier macOS terminal emulator with the same name.
