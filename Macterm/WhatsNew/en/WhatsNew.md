<p align="center">
  <img src="../icon.png" width="80" alt="" />
</p>

<h1 align="center">What's New in Macterm v2</h1>

<p align="center">
  The new features and changes since version 1.
</p>

## Nested Projects

A project can contain tabs and other projects.

<video src="../clips/01-nested-projects.mp4" autoplay loop></video>

## Markdown Pane

A Markdown file opens beside your terminal.

<video src="../clips/03-markdown-pane.mp4" autoplay loop></video>

## Tab Previews

Rest the pointer on a tab in the sidebar to see what is in it.

<video src="../clips/06-tab-previews.mp4" autoplay loop></video>

## Pinch to Zoom

Pinch on the trackpad to make the picture of a pane larger.

<video src="../clips/07-pinch-zoom.mp4" autoplay loop></video>

## Project Cards

The screen of a project shows cards that you add and arrange.

<video src="../clips/08-project-cards.mp4" autoplay loop></video>

## Remote Projects

A remote host needs no set-up and only one login.

<video src="../clips/02-remote-host.mp4" autoplay loop></video>

## Project Insights

Project Insights shows where you stopped in a project. It uses Apple Intelligence on your Mac, so it is available only on Macs with Apple Intelligence.

<video src="../clips/04-project-insights.mp4" autoplay loop></video>

## Program Status

A tab shows the status of its program.

<video src="../clips/05-program-status.mp4" autoplay loop></video>

## MCP Server

Coding agents can use your tabs and panes through the [MCP server](https://macterm.thdxg.dev/docs/cli#mcp-server) of Macterm.

## More Features

- Set the terminal theme, font and window padding in Settings.
- Press ⌘F in Settings to find a setting.
- Context menus show the keybind of each action.
- New extensions are available for GitHub and Tailscale.
- Pick a color theme for the Dock icon.
- To see a project's branch and changed files, add the Status card of the Git extension to the project screen with Customize.

## Changes

- Your windows and tabs opened again in the same folders.
- Programs that run in your local panes continue after the update. A pane that waits at its prompt starts a new shell.
- The MCP server replaces the Macterm skills for coding agents.
- A command that runs for less than 5 seconds sends no notification when it ends.
- A pane keeps more scrollback, up to 500 MB.
- In scripts, `macterm api call` replaces the control socket.
- Selected text does not go to the clipboard by default. To copy each selection, turn on **Copy on select** in Settings → General.
- The Background SSH switch and the tab status switches in Settings are gone.
