# The ghostty config pipeline

This file loads when you work in `Macterm/Config/`. The root `AGENTS.md` has the build, the architecture and the conventions.

## Ghostty config pipeline

**Macterm reads no config file of Ghostty** (design 022, option B). The settings of `settings.yaml` are the only ones that a user can change. Never call `ghostty_config_load_default_files` (it also writes a template file) or `ghostty_config_load_recursive_files`: `MactermConfigTests` looks for them.

`GhosttyApp.loadConfig` loads two files that Macterm writes before every load (`MactermConfig.regenerate`): `macterm-defaults.conf`, the keys with one fixed value, then `macterm-overrides.conf`, the settings and the keys that Macterm must lock. A hermetic run can load a file of the harness between the two (`MactermConfig.harnessConfigPath`), so that an e2e test can change a fixed key.

**A remote pane whose connection is lost takes a second config** (`GhosttyApp.config(disabledCursor:)`): the same layers, then `macterm-disabled-cursor.conf` (`MactermConfig.disabledCursorBody`: a faint cursor that does not blink, with the smooth cursor and its trail off). `loadConfig` builds both from the same files at the same moment, and a reload or a soft reload gives each surface its own (`GhosttyTerminalNSView.isCursorDisabled`). Only the app's config logs diagnostics.

**The other side of a `theme = light:X,dark:Y` pair is read from a third config** (`GhosttyApp.splitThemeColors`, for the App Icon preview and the look of the window): the same layers, then `macterm-theme-side.conf` (`ThemeResolver.sideLayer`, a pair of two equal sides). A diagnostic that the same config with no side layer does not have gives no colors (`GhosttyApp.readThemeSideColors`). The two sides come from libghostty: `ghostty_config_get(cfg, "theme")` gives them (`GhosttyConfigKey.theme`, a fork patch). If the light side gives no colors, the preview shows one icon. Before the first surface reports its colors, the chrome takes the side in use from the same read.

**The look settings** (`TerminalSettings`, Settings → Appearance → Terminal): `theme` (a Light theme and a Dark theme, always written as a `light:X,dark:Y` pair), `font-family`, `font-size`, `window-padding-x` and `window-padding-y`.

- They are lines of the overrides (`MactermConfig.overridesBody`). There is no state where they are not set: each has Macterm's default (`TerminalSettings.defaults`) until the user changes it.
- **libghostty gets each theme as the path of a copy with the color lines only** (`TerminalThemeFiles`, `themes/` in the data folder). A theme file can set any key of ghostty, also `command`. For a name, libghostty looks first in the themes folder of Ghostty. A color of the user is a line of a theme file: there is no other place for one.
- The font lines reset `font-family` and its bold and italic keys before Macterm's family (`TerminalSettings.fontFamilyLines`). An empty family is libghostty's built-in font. libghostty's fallback search still finds a character that the font does not have in the fonts of macOS.
- The Font menu (`TerminalFontPopUp`) lists the monospaced families of the Mac (`TerminalFontCatalog`), each row in its own font. A move of the highlight changes nothing. A font that CoreText does not mark as monospaced is not listed. A stored `JetBrains Mono` is the built-in font (`TerminalSettings.normalized(fontFamily:)`).
- The padding is 0 to 40 points (`TerminalSettings.paddingRange`), two sliders (`TerminalPaddingSlider`). A stored value above 40 is 40. The setting changes when the drag ends, and open panes take it then.
- **A theme preview lives in memory** (`GhosttyApp.previewTheme`). The theme menus are native pop-up buttons (`TerminalThemePopUp`).
  - The highlighted theme goes to the app and to each surface, as the last layer of the app's config (`GhosttyApp.config(withLastLayer:)`).
  - No preference and no Macterm file changes before a choice.
  - When the highlight leaves the items, or the menu closes with no choice, the app's config comes back. A choice saves, and its reload ends the preview.
  - A move waits 80 ms before it applies.
  - The Dock icon follows the choice only (`GhosttyApp.isPreviewingTheme`).
- **A theme that a GhosttyKit pin renames gets a row in `TerminalSettings.renamedThemes`**, if the new name has the same colors. A saved name and the move then take the new name, unless the user has a theme file with the old name. At a pin change, compare the names in `Macterm/Resources/ghostty/themes`.
- The menus list the themes of `~/.config/macterm/themes/` and of the bundle (`TerminalThemeCatalog`). For a name in both, the user's file wins. A name with a comma is not listed. A theme is light or dark by the `background` line of its file. Each item shows a swatch of the theme (`TerminalThemeSwatch`), the item's image: a 16 pt tile in the background color with a letter in the text color (`TerminalThemeCatalog.Colors`). The tile lines up with the lowercase letters of the name, in the menu and in the closed button. A color that the file does not set is ghostty's default. A file with a color that Macterm does not read (an X11 name) has no swatch. With an image on any item, AppKit measures each item at each open.

**The close setting** (`Preferences.confirmCloseSurface`, Settings → General → Closing → Ask before closing): `confirm-close-surface`, with ghostty's three values (Never is `false`, When a program runs is `true`, Always is `always`).

- It is a line of the overrides (`MactermConfig.overridesBody`), as the terminal settings are. There is no state where it is not set. The default is `false`, which never asks.
- Every close and quit guard reads the loaded config (`GhosttyApp.confirmCloseSurface`), which the overrides set, not the preference, because libghostty applies the same key to the surface's own reading. A close, a quit, a session restart and the CLI follow it, for local and remote panes (`ConfirmCloseSurface`, see `Macterm/App/AGENTS.md`).
- A scripted run sets it in memory (`BenchmarkControl.confirmCloseSurface`), because it shares the defaults domain of the Debug app.

**The cursor, Option key, bell, split dim, folder, mouse, line height, ligature and color settings** (`TerminalBehavior`, issues 1431 and 1434): `cursor-style`, `cursor-style-blink`, the `cursor` flag of `shell-integration-features`, `macos-option-as-alt`, `bell-features`, `unfocused-split-opacity`, `tab-inherit-working-directory`, `split-inherit-working-directory`, `copy-on-select`, `mouse-scroll-multiplier`, `adjust-cell-height`, the `calt` and `liga` of `font-feature`, `focus-follows-mouse` and `window-colorspace`.

- They are lines of the overrides (`TerminalBehavior.overrideLines`), as the terminal settings are. Each default is the behavior of Macterm before the settings, so an update changes no terminal.
- **Shape** (Settings → Appearance → Cursor): Default, Block, Bar or Underline. Default writes an empty `cursor-style` (ghostty's block) and turns the `cursor` flag of shell integration on, so bash, zsh, fish and elvish show a bar at the prompt. Another shape writes `cursor-style` and turns the flag off (`TerminalBehavior.shellCursorFlag`), so the prompt shows the shape too. A program can set its own shape (`DECSCUSR`), and so can a shell (nushell's `cursor_shape`, a vi mode).
- **Blink** (the same section): Default writes an empty `cursor-style-blink`: the cursor blinks, and a program can change it with `DECSCUSR` and DEC mode 12. On and Off write `true` and `false`: `DECSCUSR` still changes it, DEC mode 12 does not. libghostty gives the blink to shell integration (`cursor:blink` or `cursor:steady` in GHOSTTY_SHELL_FEATURES), so the bar at the prompt follows it.
- GHOSTTY_SHELL_FEATURES goes to the session's shell when the session starts. A shell that is open keeps the shape and the blink of its prompt until it starts again.
- The smooth cursor glides the sprite of each shape, and only a block morphs. In the off phase of a blink, the cursor draws no glide.
- **Option as Alt** (Settings → General → Keyboard): Both, Left, Right or Off (`true`, `left`, `right`, `false`). The default is Both, the value of the old defaults line. `pane key` reads the loaded value (`MacosOptionAsAlt`): the session encodes the chord, so the app gives the session the value that libghostty uses (`pane.surface`).
- **Bell** (Settings → General → Bell): Show in the Dock is `attention` (on), Play a sound is `system` (off). Each other flag has ghostty's default.
- **Dim unfocused splits** (Settings → Appearance → Terminal): on is `unfocused-split-opacity = 0.7`, ghostty's default; off is `1`.
- **New tab folder** and **New split folder** (Settings → General → New Tabs and Splits): Project folder is `false`, Folder of the current pane is `true`. The defaults are the project folder for a tab and the pane's folder for a split. Macterm reads the loaded keys (`GhosttyApp.tabInheritsWorkingDirectory`); `AppState.newTabInheritsWorkingDirectory` is the read that you can inject.
- **Copy on select** (Settings → General → Mouse and Trackpad): on is `clipboard`, off is `none`. The default is on: Macterm writes both clipboards of libghostty to the general pasteboard (`GhosttyCallbacks.writeClipboard`), so ghostty's `primary` copied each selection before the setting.
- **Focus follows mouse** (the same section): Macterm reads the loaded key on each pointer move. It moves focus only away from another pane.
- **Trackpad speed** and **Mouse wheel speed** (the same section): the `precision:` and `discrete:` parts of `mouse-scroll-multiplier`, ghostty's 1 and 3 by default, each 0.1 to 10. The scroller drag reads them from the settings (`GhosttyApp.mouseScrollMultiplier`), because libghostty gives no value for the key.
- **Line height** (Settings → Appearance → Terminal): a percent of the font's height, written as `adjust-cell-height`. 100% writes an empty value.
- **Font ligatures** (the same section): on writes `font-feature = calt`, off writes `-calt`, the programming ligatures of ghostty's docs.
- **Display P3 colors** (the same section): `window-colorspace`, the space in which the renderer reads the colors of the theme and of programs. OSC 11 colors are read in that space (`GhosttyApp.programColorSpace`), from the setting, because libghostty gives no value for the key. The renderer draws every frame in Display P3, so sampled pixels are read in the space of the frame (`RendererFrameColorSpace`). A change of the setting makes the adaptive chrome take each pane's color again from the next frames (`AdaptiveTerminalChrome.colorSpaceDidChange`).

**Ghostty keys that Macterm applies to its own behavior.** Each has one value, ghostty's or that of `MactermConfig.defaultsBody`. The code reads the loaded key, so the harness can change it.

- `window-theme`, and the `set_window_theme` action, which overrides it until `set_window_theme:config` (`WindowTheme`, the rule of Ghostty.app). They give the look of the window (`GhosttyApp.windowScheme`, `MactermTheme.colorScheme`) and the scheme of each surface (`GhosttyApp.terminalScheme`), which picks the side of a `theme = light:X,dark:Y` split. `auto` follows the terminal background. For a split with two different sides, libghostty turns `auto` into `system`. The surfaces then follow macOS, and the window follows the background of the side in use, because the Dark theme can be a light theme. `system` and `ghostty`, which the action can set, follow macOS. The override is in memory only and survives a config reload. The window title (the project name and the path) is drawn over the terminal, so it takes the scheme of the window's terminal background, not this one (`WindowAppearance.titleAppearanceName`). Ghostty.app's transparent titlebar does the same for the whole terminal window. Where AppKit paints its own titlebar background (fullscreen), the title keeps the window's scheme.
- `desktop-notifications`, for the notifications that a pane's session sends (`Pane.postDesktopNotification`). libghostty applies it to the notifications of its own surface only.
- `notify-on-command-finish`, `notify-on-command-finish-action` and `notify-on-command-finish-after` (`CommandFinishNotification`, the rules of Ghostty.app). Macterm reads them at the end of each command, for local and remote panes. The `bell` action makes the sound of a bell (`bell-features`). It marks no tab, because a finished command already marks its pane Done.
- `font-family` (Settings → Appearance → Terminal → Font) is for terminal panes only. Monospaced UI text (panels, sheets, Settings, keybinds) uses the system monospaced font: `.monospaced()` or `design: .monospaced` in SwiftUI, `NSFont.monospacedSystemFont` in AppKit. Macterm never reads `font-family` for its own UI. `.monospacedDigit()` sets only the digits of the system font.

**When the fixed value of a key is not the default of ghostty, it is a line of `MactermConfig.defaultsBody`**. `MactermConfigTests` pins the lines. Write `no-bell,notify`: the flags start from ghostty's defaults, so `notify` alone keeps the bell. The scrollback limit is for the surface only: the session keeps its own 10,000 lines (`max_scrollback_lines` in `server/src/session.zig`), and a pane gets its history from them after a restart of the app.

**Wheel scrolling belongs to libghostty on every path**. `GhosttyTerminalNSView.scrollWheel` forwards events exactly as Ghostty.app does (2× precise deltas, momentum phase). `SurfaceScrollView` only draws the scroller. It turns scroller drags into `scroll_to_row` and, under smooth scrolling, into the sub-row remainder (see `Macterm/Views/Terminal/AGENTS.md`). We removed the row accumulator in the style of iTerm2 from #102, with its Scroll speed slider. `mouse-scroll-multiplier` therefore means the same thing here as in Ghostty. The scroll speed settings (`TerminalBehavior`) only write that key. Do not bring back a wheel path on the side of Macterm.

Overrides that Macterm must lock. The `smooth-scroll`, `smooth-cursor`, `cursor-morph` and `cursor-trail` lines from `MactermConfig.Animations` come in addition (see `Macterm/Views/Terminal/AGENTS.md`).

- `background-default-transparent = true`. This is a fork patch. The renderer skips the default background, so that `WindowAppearance` composites the translucency itself.
- `background-opacity = <Preferences.windowOpacity>`. This is the real value, so that `background-opacity-cells` works.
- `background-blur = 0`. Macterm calls the CGS blur SPI.
- The lines of `TerminalSettings` (see above).
- `confirm-close-surface = <Preferences.confirmCloseSurface>` (see above).
- The lines of `TerminalBehavior` (see above).
- `env = GHOSTTY_BIN_DIR=<bundle>/Contents/Resources/ssh-bridge`. This folder holds our `ghostty` shim that relays `+ssh` to `macterm ssh`. Keep it out of any folder in the PATH of the pane.
- `shell-integration-features = no-path,<flag>`, with `cursor` or `no-cursor` (`TerminalBehavior.shellCursorFlag`). The `path` flag puts our shim on the PATH, where it would look like the real `ghostty`.

The state of the UI of Macterm lives in `Preferences`. It never touches this pipeline.

**Process locale (#370)**. `ghostty_init` calls `setlocale(LC_ALL, "")`. Under any locale with a comma as the decimal separator, the rendering of toolbar glyphs in SwiftUI asserts inside CoreUI on macOS 27. The result is SIGTRAP, with nothing on stderr. `ProcessLocale.pinNumericToC()` runs right after `ghostty_init`. It touches only `LC_NUMERIC`. To reproduce, unset `LANG` (a launch from the Dock). `OS_ACTIVITY_DT_MODE=enable ACTIVITY_LOG_STDERR=1` shows the text of the assertion.

## The one-time move of the Ghostty config

Macterm 2 moves the Ghostty config of the user into `settings.yaml` one time (design 022, issue 1432). `GhosttyMoveRun.runOnce` is the whole move. `GhosttyApp` calls it before the first config load, not in a hermetic run.

- **The files of the user are only read.** `GhosttyConfigSource.files` gives each file and its `config-file` includes in libghostty's load order, and `GhosttyMoveLine.parse` splits a file into lines with the rules of libghostty.
- `GhosttyMove` maps the lines to the keys of `settings.yaml`. `GhosttyMoveKeys` has each key of the pinned libghostty with what Macterm does with it, and `GhosttyMoveTests` checks that the library knows each one. For a new GhosttyKit pin, compare the table with `Config.zig`: until then, the list shows a new key as a key with no setting.
- **A key that `settings.yaml` has is never changed**, with two exceptions that keep the look (`GhosttyMove.replaced`). At an update from version 1, an animation whose line says `true` is on, also when the copied toggle is off. And the color lines of the Ghostty config showed over the theme of Settings, so the new theme with these colors takes its place, and the sheet names it (`GhosttyMoveRecord.colorThemes`). The move writes all of its keys in one write (`Preferences.take`).
- **Only a settings file that this Mac's Macterm made gets the missing keys.** `PreferenceFile` marks that (`SettingsFileLocation.origin`), beside the last good copy. A file that was there first (dotfiles of another Mac) gets nothing. An install from before the mark counts as made here, because nothing tells the two apart.
- The color lines and the themes in use go to `~/.config/macterm/themes/` (`GhosttyMoveThemes`), with the color lines only. A name that is taken gets a number, unless the file has the same text.
- **Light mode keeps the background that 1.33.2 showed.** With a `theme = light:X,dark:Y` line, a start in light mode showed the background of the theme file and not the `background` line of the user. `GhosttyMoveThemes.lightWindowBackground` has the rule and its reason. It is for a user who comes from version 1 only.
- `GhosttyMoveRecord` (`ghostty-move.json` in the data folder, only for the user to read) has the outcome and the list of what could not come over. The record gets the whole plan before the first write, and a move that does not end does the same plan at the next launch. After two starts that do not end, Macterm uses its defaults and says so.
- **A value that can hold a secret is not in the list and not in the log** (`GhosttyMoveItem`): `env`, commands and input, a key that Macterm does not know, and a line that libghostty refuses.
- `GhosttyMoveSheet` shows the outcome one time (`AppState.presentGhosttyMoveIfNeeded`), only when something was copied or could not come over. Settings → General → Settings File → Show List opens it again.
- The old UserDefaults keys and `~/.config/macterm/config.ghostty` stay for one release, for a user who goes back. The move reads the config files that the old Ghostty Config section listed (`Preferences.ghosttyConfigSelection`).
