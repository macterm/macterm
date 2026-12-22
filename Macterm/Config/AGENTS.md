# The ghostty config pipeline

This file loads when you work in `Macterm/Config/`. The root `AGENTS.md` has the build, the architecture and the conventions.

## Ghostty config pipeline

In automatic mode, Macterm delegates the user layer to `ghostty_config_load_default_files`. Settings can append custom files. `GhosttyApp.loadConfig` loads `macterm-defaults.conf`, then the user files and their `config-file` includes, then `macterm-overrides.conf` (the last one wins). The overrides load after the includes, so an include cannot win over them. It regenerates both private files (`MactermConfig.regenerate()`) before every load, because the overrides depend on the content of the user. `GhosttyConfigSource` is the seam for raw text, for keys that the C API cannot expose. Its text has the user's files, then their `config-file` includes, in libghostty's load order (`GhosttyConfigSource.mergedText`).

**A remote pane whose connection is lost takes a second config** (`GhosttyApp.config(disabledCursor:)`): the same layers, then `macterm-disabled-cursor.conf` (`MactermConfig.disabledCursorBody`: a faint cursor that does not blink, with the smooth cursor and its trail off). `loadConfig` builds both from the same files at the same moment, and a reload or a soft reload gives each surface its own (`GhosttyTerminalNSView.isCursorDisabled`). Only the app's config reports diagnostics.

**The other side of a `theme = light:X,dark:Y` pair is read from a third config** (`GhosttyApp.splitThemeColors`, for the App Icon preview): the same layers, then `macterm-theme-side.conf` (`ThemeResolver.sideLayer`, a plain `theme = <side>`). libghostty merges the user's color keys over that side as it does for the side in use. A diagnostic that the same config with no side layer does not have gives no colors (`GhosttyApp.readThemeSideColors`). The two sides come from libghostty: `ghostty_config_get(cfg, "theme")` gives the merged value of every file and include (`GhosttyConfigKey.theme`, a fork patch). Macterm never reads the `theme` line from the files itself. If the light side gives no colors, the preview shows one icon. Before the first surface reports its colors, the chrome takes the side in use from the same read.

**Macterm's terminal settings win over the ghostty config** (`TerminalSettings`, Settings → Appearance → Terminal): `theme` (a Light theme and a Dark theme, always written as a `light:X,dark:Y` pair), `font-family`, `font-size`, `window-padding-x` and `window-padding-y`. These lines of the ghostty config do nothing.

- They are lines of the overrides (`MactermConfig.overridesBody`). There is no state where they are not set: each has Macterm's default (`TerminalSettings.defaults`) until the user changes it. They are not in `MactermConfig.defaults` or in the template of `config.ghostty`.
- The other color keys of the user (`background`, `palette`, …) still apply over the theme, as libghostty loads a theme first and every other key over it.
- The font lines reset `font-family` and its bold and italic keys before Macterm's family, so the user's lines and fallback lines do nothing (`TerminalSettings.fontFamilyLines`). An empty family is libghostty's built-in font. libghostty's fallback search still finds a character that the font does not have in the fonts of macOS.
- The Font menu (`TerminalFontPopUp`) lists the monospaced families of the Mac (`TerminalFontCatalog`), each row in its own font. A move of the highlight changes nothing. A font that CoreText does not mark as monospaced is not listed. A stored `JetBrains Mono` is the built-in font (`TerminalSettings.normalized(fontFamily:)`).
- The padding is 0 to 40 points (`TerminalSettings.paddingRange`), two sliders (`TerminalPaddingSlider`). A stored or copied value above 40 is 40. The setting changes when the drag ends. Ghostty applies the padding only to a new surface, so an open pane keeps its padding.
- The first launch of an install copies the theme, the first font family, the font size and the padding of the user's ghostty config into them, one time, before the first load (`Preferences.copyTerminalSettingsOnce`, `TerminalSettings.copied`). The font family, the font size and the padding come from the raw text of the user's files and their `config-file` includes (`GhosttyConfigSource.mergedText`). A family that the Font menu does not list is copied too. Only a setting that still has Macterm's default takes the copied value (`TerminalSettings.filling`). A hermetic run does not copy.
- **A theme preview lives in memory** (`GhosttyApp.previewTheme`). The theme menus are native pop-up buttons (`TerminalThemePopUp`).
  - The highlighted theme goes to the app and to each surface, as the last layer of the app's config (`GhosttyApp.config(withLastLayer:)`).
  - No preference and no Macterm file changes before a choice.
  - When the highlight leaves the items, or the menu closes with no choice, the app's config comes back. A choice saves, and its reload ends the preview.
  - A move waits 80 ms before it applies.
  - The Dock icon follows the choice only (`GhosttyApp.isPreviewingTheme`).
- The menus list the themes of the user's ghostty themes folder and of the bundle (`TerminalThemeCatalog`). For a name in both, the user's file wins, as in libghostty. A name with a comma is not listed. A theme is light or dark by the `background` line of its file.

**Macterm's close setting wins over the ghostty config** (`Preferences.confirmCloseSurface`, Settings → General → Closing → Ask before closing): `confirm-close-surface`, with ghostty's three values (Never is `false`, When a program runs is `true`, Always is `always`). A line for it in the ghostty config does nothing.

- It is a line of the overrides (`MactermConfig.overridesBody`), as the terminal settings are. There is no state where it is not set. The default is `false`, which never asks. It is not in `MactermConfig.defaults` or in the template of `config.ghostty`.
- Every close and quit guard reads the loaded config (`GhosttyApp.confirmCloseSurface`), which the overrides set, not the preference, because libghostty applies the same key to the surface's own reading. A close, a quit, a session restart and the CLI follow it, for local and remote panes (`ConfirmCloseSurface`, see `Macterm/App/AGENTS.md`).
- A scripted run sets it in memory (`BenchmarkControl.confirmCloseSurface`), because it shares the defaults domain of the Debug app.
- The first launch of an install with the setting copies the value of the user's ghostty config into it, one time, before the first load (`Preferences.copyConfirmCloseSurfaceOnce`, `ConfirmCloseSurface.copied`). It reads the raw text of the user's files and their `config-file` includes, as the font size. With no value, the setting keeps its default. A hermetic run does not copy.

**`~/.config/macterm/config.ghostty` is a custom config file of the user that Macterm seeds and lists for them** (`MactermConfigFile`). Ghostty.app never reads it, so a key in it applies to Macterm alone.

- Macterm seeds it at the first launch that finds it missing (`MactermConfig.init`), as a template: every line of `MactermConfig.defaults` commented out, each under its note. A commented line sets nothing. `MactermConfigFileTests` pins that no line of the template is bare. An uncommented default would override the Ghostty config in silence.
- At the same time, one time per install (`Preferences.addMactermConfigFileOnce`, flag `macterm.ghostty.addedMactermConfigFile`), Macterm appends it to the custom config files of Settings → General → Ghostty Config, so it loads last. **It is a row like any other from then on.** The user can move it or remove it. Macterm never puts it back on its own. There is no special layer, no special row and no special path in the loader.
- The defaults layer stays the home of each default. The file lists the defaults. It never holds them. A user who deletes the file, or who installed before a default was added, loses nothing.
- Macterm never writes the file again. An absent file means "no input". A present file belongs to the user. Open Ghostty Config (`AppCommand.openGhosttyConfig`, the command palette and the View menu) seeds it again before it opens the file in the terminal editor, the way a text file from Finder opens. If the file is not in the list, a toast says where to add it.
- The listed path is `MactermConfigFile.listedPath`: `~`-abbreviated under the home directory, absolute elsewhere, because `~` expands through the user record and not through `$HOME`.
- Hermetic runs (`MactermConfig.isHermetic`: tests, `MACTERM_BENCHMARK=1`) neither seed nor list it, as they load no user config. A scripted run can name one config file as its user layer (`MACTERM_BENCHMARK_CONFIG`, `BenchmarkControl.configPath`), and the bench command `reload-config` reads it again.

**Ghostty keys that Macterm applies to its own behavior** have no Settings UI.

- `macos-shortcuts` (App Intents).
- `tab-inherit-working-directory` and `split-inherit-working-directory`. `false` means the project directory. In a project-based terminal, this is the "default working directory" of ghostty. `AppState.newTabInheritsWorkingDirectory` is the read that you can inject.
- `macos-hidden`.
- `window-theme`, and the `set_window_theme` action, which overrides it until `set_window_theme:config` (`WindowTheme`, the rule of Ghostty.app). They give one light or dark scheme (`GhosttyApp.windowScheme`): the chrome (`MactermTheme.colorScheme`) and the scheme of each surface, which picks the side of a `theme = light:X,dark:Y` split. `auto` follows the terminal background, as before. `system` and `ghostty` follow macOS. The override is in memory only and survives a config reload. The window title (the project name and the path) is drawn over the terminal, so it takes the scheme of the window's terminal background, not this one (`WindowAppearance.titleAppearanceName`). Ghostty.app's transparent titlebar does the same for the whole terminal window. Where AppKit paints its own titlebar background (fullscreen), the title keeps the window's scheme.
- `focus-follows-mouse`. Macterm reads it live on each pointer move. It moves focus only away from another pane.
- `desktop-notifications`, for the notifications that a pane's session sends (`Pane.postDesktopNotification`). libghostty applies it to the notifications of its own surface only.
- `notify-on-command-finish`, `notify-on-command-finish-action` and `notify-on-command-finish-after` (`CommandFinishNotification`, the rules of Ghostty.app). Macterm reads them at the end of each command, for local and remote panes. The `bell` action makes the sound of a bell (`bell-features`). It marks no tab, because a finished command already marks its pane Done.
- `macos-option-as-alt`, for `pane key` (`MacosOptionAsAlt`). The session encodes the chord, so the app gives the session the value that libghostty uses (`pane.surface`). Unset is ghostty's default for the keyboard layout: `true` for the U.S. layouts, else `false`.
- `font-family` (Settings → Appearance → Terminal → Font) is for terminal panes only. Monospaced UI text (panels, sheets, Settings, keybinds) uses the system monospaced font: `.monospaced()` or `design: .monospaced` in SwiftUI, `NSFont.monospacedSystemFont` in AppKit. Macterm never reads `font-family` for its own UI. `.monospacedDigit()` sets only the digits of the system font.

**When the default of Macterm departs from the default of ghostty, the departure is a line in `macterm-defaults.conf`**. The place is the `MactermConfig.defaults` table: the line, and the note that the template of `config.ghostty` prints above its commented copy. `defaultsBody` is derived from it. `MactermConfigTests` pins it: `tab-inherit-working-directory = false`, `macos-secure-input-indication = false`, `background-opacity-cells = true`, `notify-on-command-finish = unfocused`, `notify-on-command-finish-action = no-bell,notify`, `scrollback-limit-bytes = unlimited` and `clipboard-paste-protection = false`. `desktop-notifications = true` is ghostty's default too, and is listed so that the template shows the notification keys together. Write `no-bell,notify`: the flags start from ghostty's defaults, so `notify` alone keeps the bell. The limit is for the surface only: the session keeps its own 10,000 lines (`max_scrollback_lines` in `server/src/session.zig`), and a pane gets its history from them after a restart of the app. It is never a fallback in `Preferences`. The user can then override it in the same way as any other key.

**Wheel scrolling belongs to libghostty on every path**. `GhosttyTerminalNSView.scrollWheel` forwards events exactly as Ghostty.app does (2× precise deltas, momentum phase). `SurfaceScrollView` only draws the scroller. It turns scroller drags into `scroll_to_row` and, under smooth scrolling, into the sub-row remainder (see `Macterm/Views/Terminal/AGENTS.md`). We removed the row accumulator in the style of iTerm2 from #102, with its Scroll speed slider. `mouse-scroll-multiplier` therefore means the same thing here as in Ghostty. Do not bring back a wheel path on the side of Macterm.

Overrides that Macterm must lock. The `smooth-scroll`, `smooth-cursor`, `cursor-morph` and `cursor-trail` lines from `MactermConfig.Animations` come in addition (see `Macterm/Views/Terminal/AGENTS.md`).

- `background-default-transparent = true`. This is a fork patch. The renderer skips the default background, so that `WindowAppearance` composites the translucency itself.
- `background-opacity = <Preferences.windowOpacity>`. This is the real value, so that the `background-opacity-cells` of the user works.
- `background-blur = 0`. Macterm calls the CGS blur SPI.
- The lines of `TerminalSettings` (see above).
- `confirm-close-surface = <Preferences.confirmCloseSurface>` (see above).
- `env = GHOSTTY_BIN_DIR=<bundle>/Contents/Resources/ssh-bridge`. This folder holds our `ghostty` shim that relays `+ssh` to `macterm ssh`. Keep it out of any folder in the PATH of the pane.
- `shell-integration-features`, emitted again with the flags of the user plus `no-path` (`ShellIntegrationFeatures.overrideValue`, #75). You cannot write the key bare. The flags come from the text of the user's files and their `config-file` includes (`GhosttyConfigSource.mergedText`).

The state of the UI of Macterm lives in `Preferences`. It never touches this pipeline.

**Macterm does not read `macos-icon` or `macos-custom-icon`**. The Dock shows the adaptive icon or the bundled icon for every value, `custom` too, with no message (`IconRenderer/AGENTS.md`). The values other than `custom` name artwork of the Ghostty brand that we do not ship.

**`macos-hidden`**. `never` and `always` of ghostty map to `.regular` and `.accessory` through `MacosHidden`. This is a pure function with tests. The raw values are the own tag names of ghostty, so a rename of a case breaks the wire.

- `AppDelegate.applyActivationPolicy` applies it after `GhosttyApp.shared` at launch, and again on `.mactermConfigDidChange`. It skips AppKit when the policy already agrees. This is what makes the observer safe, although the observer fires too often.
- Read it as an **enum** through `GhosttyConfigKey`. libghostty writes an enum as a bare C string, not as a `ghostty_string_s`.
- Accessory mode is deliberately narrower than that of Ghostty.app, which builds no window. Macterm still builds one, because `MainWindow.onAppear` installs the responders and attaches the control handler.
- Every explicit request for a window (`window new`, `window focus`, `revealProject`) calls `MacosHidden.activateForWindowRequest`. It forces the activation with `ignoringOtherApps: true`. We measured that cooperative activation **refuses**, in silence, a plain `activate()` and an activate from another process.
- An accessory app has no menu bar. Settings, Quit, About and Check for Updates therefore lose their only route. Keybinds are not affected (`KeyRouter` handles them, not the menu bar).

**Process locale (#370)**. `ghostty_init` calls `setlocale(LC_ALL, "")`. Under any locale with a comma as the decimal separator, the rendering of toolbar glyphs in SwiftUI asserts inside CoreUI on macOS 27. The result is SIGTRAP, with nothing on stderr. `ProcessLocale.pinNumericToC()` runs right after `ghostty_init`. It touches only `LC_NUMERIC`. To reproduce, unset `LANG` (a launch from the Dock). `OS_ACTIVITY_DT_MODE=enable ACTIVITY_LOG_STDERR=1` shows the text of the assertion.
