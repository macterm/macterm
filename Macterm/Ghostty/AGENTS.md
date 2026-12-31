# The libghostty bridge

This file loads when you work in `Macterm/Ghostty/`. The root `AGENTS.md` has the build, the architecture and the conventions.

- **The header is under `#pragma clang assume_nonnull` since `build-2026-11-06`.** A pointer that the header does not mark `GHOSTTY_NULLABLE` imports into Swift non-optional, and a NULL there is undefined behavior, not nil. A fork field that can be NULL must carry the macro in its patch (`command` of `command_finished`, macterm/ghostty#41). `ghostty_runtime_config_s` has no zero initializer any more: every callback is given in its memberwise init, in `GhosttyApp.makeRuntimeConfig`, which is `nonisolated` on purpose. A closure literal made inside the `@MainActor` init is inferred main-actor-isolated, and libghostty calls the wakeup callback from its own threads: the test host died with SIGTRAP in `dispatch_assert_queue` at the first wakeup. The closures name `GhosttyApp.sharedCallbacks`, a nonisolated static, for the same reason. `GhosttyCallbacks.reportedCommand` reads the one field that a build imported non-null through its offset, as a nullable pointer, so that a NULL is nil under either header.
- A pinned tag is **not immutable**. The fork has uploaded assets again under the same tag. If a build behaves differently from an identical commit, compare the sizes of `GhosttyKit.xcframework/*/Headers/ghostty.h` before you suspect your own change. For the same reason, the DerivedData caches of CI have a key that includes the hash of that header. Do not merge the restore step and the save step in `test.yml`. Do not add a `restore-keys` fallback that does not depend on the framework.
- Setup needs the `GHOSTTY_ACTION_OUTPUT_ACTIVITY` ABI (the output heartbeat of the adaptive chrome and the password monitor). To bisect to a commit from before that requirement, install a GhosttyKit of the same time by hand. Do not run setup.

## Clipboard requests

ghostty's config decides which clipboard request asks the user. Macterm has no rule of its own.

- `GhosttyCallbacks.confirmReadClipboard` shows a dialog (`ClipboardDialog`) for each request that libghostty gives it: an unsafe paste (`clipboard-paste-protection`, which Macterm's default turns off), a read by a program (`clipboard-read`, ghostty's default is `ask`), and a write of the kitty clipboard protocol under `clipboard-write = ask`. An OSC 52 write under `ask` uses the same dialog (`writeClipboard`). The dialog shows the whole text. Return refuses a program, which can ask while the user types.
- libghostty asks on the main thread: from a key, a binding action or a tick. `confirmReadClipboard` depends on it.
- **Each request gets one answer** (`ClipboardRequest`), because libghostty keeps its memory until then. The answer is No when a dialog is already up, and when the pane closes (`GhosttyTerminalNSView.destroySurface`, before the surface is freed).
- A Yes gives libghostty the contents that the dialog showed (`ClipboardContents`, a copy), not the clipboard of that moment.
- ⌘V and **Paste** in the context menu are both ghostty's `paste_from_clipboard`. A file drop, `GhosttyTerminalNSView.sendText` and a saved password are typed text and never ask, as in Ghostty.

## Bundled ghostty resources

The bundle mirrors Ghostty.app. `Contents/Resources/ghostty/{themes,shell-integration}` is there, with the compiled terminfo at the **sibling** `Contents/Resources/terminfo/`.

- `GhosttyApp.resolveResources()` sets `GHOSTTY_RESOURCES_DIR` from our own candidates. It ignores any value that it inherits.
- **Never set `TERMINFO` ourselves**. libghostty overwrites it with `dirname(GHOSTTY_RESOURCES_DIR)/terminfo`. The terminfo must therefore be a sibling of `ghostty/` (#39 and #40).
- The tree uses the hashed layout of macOS (`terminfo/78/xterm-ghostty`).
- `BundledResourcesTests` asserts all of this. It skips before setup has run.

## Adaptive terminal background

`AdaptiveTerminalBackground` infers the background of a TUI from the BGRA8 IOSurface of libghostty. It fails closed if the format changes. It can also take OSC 11 directly.

- The window frame takes the tint (root `AGENTS.md`). App UI in the frame keeps its system colors.
- **Macterm presents a report over the inference. It never writes the report into the inference** (`AdaptiveTerminalChrome.reportedCandidate`). So a reset lands on a color that the inference keeps current. In a pane that no one sees nothing keeps it current, so a reset there also drops a sampled color that matches the report or that can be old (`AdaptiveTerminalChrome.terminalBackgroundDidReset`).
- **A report or a reset shows at once in each host, also in one that no one sees** (a covered or minimized window, a widget under a window, a tab behind; `AdaptiveTerminalChrome.presentReport`). It needs no frame. Only an inferred color needs one. Each window that is on the screen has its own samples (`WindowSampler`), the front one or not. A window that comes back to the screen is sampled again (`windowDidShow`). Output that no one saw makes the sampled color of its pane old (`stalePanes`), and the pane takes the color of its next frames. Nothing polls.
- **A report is the background that a program set, until the program resets it** (`GhosttyTerminalNSView.reportedBackgroundColor`). libghostty marks a reset (OSC 111, a kitty OSC 21 reset) in its report (`reset`, fork patch 0039), and the pane then has no report (`GhosttyTerminalNSView.surfaceDidResetBackgroundColor`). Never read a reset from the numbers of a report. A set with OSC 21 gives a report, as OSC 11 does. A reload of the config drops no report, because libghostty keeps a color that a program set.
- The report carries the alpha at which the renderer paints cells (`reportedPaintAlpha`: the window opacity under `background-opacity-cells`, if not opaque). It is never a bare 1.
- The alpha floor derives from the window opacity (`minimumPaintedAlpha`). Painted cells arrive premultiplied at `background-opacity`.
- A translucent color that the cells of the program carry gets no fill for the pane. The window tint is **cut out from under its whole pane**. Its margin is **filled again in its own color**. `TintCutout` does this, with a `TerminalPaintRegion` for each pane.
  - The paint, which Macterm walks along the edges by alpha through `paintedUnitBounds`, stays bare.
  - The `window-padding` around it, which nothing painted, gets the color of the pane at the window opacity, on a sibling layer. In a split, the window keeps the configured theme. When Macterm cut out only the paint, it framed every TUI in that theme.
- **A reported color that no cell carries (OSC 11 alone) gets a fill at the window opacity in a split**, and the tint goes from under the whole pane (`AdaptiveTerminalChrome.presentation`). The renderer does not draw the default background, so without the fill nothing shows the color. A lone pane of a window gives its color to the window tint instead. The two show the same strength. A desktop widget takes the color of a lone pane too, so its margin and its round corners show it (`WindowAppearance.syncDesktopWidget`). The quick terminal takes no color, so a lone pane there has the fill.
- The tint therefore lives in a view that you can mask. It never lives in `NSWindow.backgroundColor` or `NSGlassEffectView.tintColor`. The tint does not depend on the key status. A sampled pixel is read in the color space of its frame (`RendererFrameColorSpace`): the renderer draws every frame in Display P3, also with the Display P3 colors setting off (issue 1454). A theme color and an OSC 11 color are read in the space of that setting (`GhosttyApp.programColorSpace`). A change of the setting gives no output, so each pane with a sampled color forgets it and confirms the color of the frames after the change (`AdaptiveTerminalChrome.colorSpaceDidChange`). A pane that the chrome does not sample (a tab behind) confirms it from the frames that a preview asks for (`AdaptiveTerminalChrome.previewWillCapture`, UI review 1459), so the hover card and the tab switcher draw the new color around the picture.
- `AdaptiveTerminalInferenceGate` freezes the inference while `ghostty_surface_has_selection` is true. It protects a confirmed color from repaints that have no output heartbeat within 1.5 s. This is for adoption only, never for clearing.
- The winning color must also span 0.80 of the sampled grid **on each axis** (`minimumBackgroundExtent`). This keeps a slide or an image from tinting the window again.
- **A hole follows the size and the place of its pane in the same frame** (`AdaptiveTerminalChrome.layoutPaintRegions`, from the layout of the view that has the tint). A hole that waits for the next sample shows the bare material beside a pane that shrinks.
- **A hole closes with the first frame that lost paint against the last sample** (`AdaptiveTerminalChrome.frameDidShow`). The samples confirm the end of a program 0.4 s later, and until then the hole showed the bare material, near white in a light look. The pane keeps the color until the samples decide. Only a frame of a pane with a hole costs this check (64 pixels).
- **A region follows the visibility of the pane, not its frame** (`AdaptiveTerminalChrome.paintRegion`). A pane that zoom hides keeps its frame, its color and its sampled paint at opacity 0. Its hole showed the bare material inside the zoomed pane. `hiddenInLayout` drops the region at once. It restores the region only after the split animation faded the pane back in (`layoutVisibilityDidChange`).
- The quick terminal is outside the tint of the whole window.
