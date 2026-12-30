# Unit tests

This file loads when you work in `MactermTests/`. The root `AGENTS.md` has the build, the architecture and the conventions.

## Unit (`MactermTests/`)

There is one `XxxTests.swift` for each production type. It mirrors the source path. The tests use `@testable import Macterm` and `@MainActor`.

- Swift Testing suites run in parallel. Anything that touches shared state (preferences, stores) is injected. Tests that need `AppState` or `V1TabsStore` inject a file in a temp directory.
- Helpers are in `Support/`: the DSL `TreeBuilder` (`H(pane("a"), V(pane("b"), pane("c")))`), `TreeRenderer` and `LayoutFixture`.
- A test that needs a defaults suite gets it from `IsolatedDefaults`. Do not put a `UUID` in a suite name.
- The app's data folder (`FileStorage.appSupportDirectory`) is a temporary folder of the run, not the folder of the Debug app. Two runs at the same time each have their own (`Preferences.testRunSlot`).
- The coverage targets the model, persistence, palette and hotkey logic, and pure helpers. Nothing unit-tests SwiftUI views and the bindings of libghostty.
  - Another exception: `GhosttyTerminalNSViewDebugProbesTests` reads a selection from a manual surface (`GhosttyTerminalNSView.makeManualSurfaceForTesting`, Debug only), with no pty and no session. The test feeds the text.
  - Another exception: `PanePreviewTests` reads the frames that a manual surface draws after a resize and a wake, because what the renderer draws is a fact of libghostty.
  - Another exception: `BackgroundTabLayoutTests` moves the scroll views of manual surfaces out of a window that it does not show, because the window that a view is in and the size that its surface takes are facts of AppKit and libghostty.
  - Another exception: `GhosttyTerminalNSViewPaddingTests` sets the padding in `Preferences.shared` (and puts it back) with a live manual surface, because the grid that a surface keeps at a reload is a fact of libghostty. It also reads the drawn frame of a view that is smaller than its paddings.
  - Another exception: `GhosttyTerminalNSViewEditMenuTests` validates the Edit menu's Copy and Paste on a manual surface, with a pasteboard of its own (`GhosttyTerminalNSView.pasteboard`), so it never reads or writes the user's pasteboard.
  - Another exception: `GhosttyCallbacksTests` runs a keybind action on a manual surface, because whether its callback comes in the same call is a fact of libghostty.
  - Another exception: `GhosttyTerminalNSViewLinkClickTests` clicks a path on a manual surface in a window that it does not show, because which text is a link is a fact of libghostty.
  - Another exception: `EditMenuKeysTests` sets the keys of Copy and Paste on a menu of its own, as SwiftUI's Edit menu holds them, and opens no menu. Its terminal view has no surface.
  - Another exception: `SidebarKeyResponderTests` hosts the real `SidebarContent` in a window that it does not show, because which view has the keys is a fact of AppKit. It clicks rows and sends keys through `NSApp.sendEvent` to a `KeyRouter` of its own.
  - Another exception: `SidebarRenameTests` hosts the real `SidebarContent` in a window off the screen with alpha 0, because when a field loses the focus is a fact of SwiftUI and AppKit.
  - Another exception: `CardEditChromeTests` clicks the remove button of the real project screen in a window that it does not show, because its place and its click target are facts of the laid-out view.
  - Another exception: `PaneAreasTests` hosts the real `WindowContentView` in a window off the screen, because the size that the content of a window gets is a fact of the laid-out view. It draws no tab.
  - Another exception: `MainWindowTests` hosts the real `MainWindow` in a window off the screen, because the column of the sidebar in the first frames is a fact of SwiftUI and AppKit. The window has alpha 0, except in the tests that read the frames that show: they read the alpha. The tests of the keys order their window front as key and say that the window is key, because the test host is not the active app.
  - Another exception: `KeybindButtonTests` clicks the real `KeybindButton` in a window that it does not show, because which view takes a click on the clear badge is a fact of the laid-out view.
  - Another exception: `SettingsPaneTests` hosts the real Keymaps pane in a window off the screen with alpha 0, because which rows a form builds is a fact of SwiftUI. `SettingsPaneSpeedBench` opens every pane, and runs only by hand (`MACTERM_SETTINGS_BENCH`).
  - Another exception: `PaneMosaicTests` draws a mosaic and a card of the tab switcher in a hosting view, and clicks the card in an off-screen window, because the pixels, their alpha and the hit area are facts of SwiftUI.
  - Another exception: `StillCardTests` draws the parts of a card in a window that it does not show, because its pixels, its clicks and its accessibility elements are facts of SwiftUI.
  - Another exception: `RollingNumberTests` draws the numbers of the cards in a window off the screen with alpha 0, and compares the pictures after a change, because whether a number rolls is a fact of SwiftUI. `ExtensionCardsTests` does the same for a run after a return.
  - Another exception: `ProjectCardMenuTests` asks the real project screen for its context menus, in a window that it does not show, because which menu a click gets and its rows are facts of SwiftUI and AppKit.
  - Another exception: `SystemCardsTests` draws the system cards in a window that it does not show, and measures in the pixels the gaps around their charts, where each Medium chart starts, where each Small chart ends, where each Large chart starts, and where the text of each Small and Medium card starts, because the insets of a `GroupBox` are facts of AppKit.
  - Another exception: `MarkdownViewTests` uses the real `MarkdownView` in a window that it does not show, because the scroll place and the find bar are facts of AppKit. The tests of the pointer and of a press show a window off the screen, because AppKit drops the mouse events of a hidden window. One of them hosts `SplitTreeView`. The tests of a sidebar toggle show a window off the screen with a toolbar and an `NSSplitViewController`, and send it wheel events, because the late width of the text view is a fact of the window's layout.
  - Another exception: `PanePillTests` moves the pointer over a pill on the real `MarkdownTextView` in a window that it shows, because the text sets its cursor only in a window on screen.
  - Another exception: `PanePillRowTests` drags the scroll bar of the real `TerminalPane`, with a manual surface, in a window that it does not show, because the place of the pills and the range of the scroll bar are facts of the laid-out view.
  - Another exception: `MarkdownPaneTests` hosts `SplitTreeView` in a window that it does not show, because only a body shows that a leaf with a Markdown file makes no terminal view.
  - Another exception: `AppCommandMenuTests` reads the real menu bar of the test host, because the key of an item is what SwiftUI writes to the `NSMenuItem` at an update of the menu.
  - Another exception: `SearchTickOverlayTests` puts the real overlay in a window that it does not show, because a view with no window never asks for a draw. `SurfaceScrollViewSearchTests` runs the real search of a manual surface.
  - Another exception: `AlertColumnsTests` lays out real `NSAlert`s and never shows or runs one, because the width of an alert and the frames of its buttons are facts of AppKit.
  - Another exception: `PasswordBubbleTests` hosts the real `PasswordBubbleView` in a window that it does not show, because which keys press a button is a fact of SwiftUI. It does not test that the pane keeps the keys while the bubble opens: that needs the keyboard navigation setting of macOS.
  - Another exception: `HotkeyCaptureViewTests` runs `HotkeyCaptureView` behind two fields in a window that it does not show, because the keys and the clicks that end a recording come from an event monitor.
  - Another exception: `AlertKeysTests` shows the window of an alert, with no alpha and off the screen, because an event names its window. It gives the events to the handler of the event monitor (`AlertKeys.filter`) and presses no button.
  - Another exception: `PendingDialogAlertTests` shows a notice on a window off the screen with alpha 0, because the keys that close it are a fact of the shown alert.
  - Another exception: `UntrustedURLAlertTests` shows the window of an alert, with no alpha and off the screen, because the view that gets the first keys of a shown alert, and the scroll that follows, are facts of AppKit. It opens no modal loop.
  - Another exception: `TabSegmentLayoutTests` lays out `FadingText`s in a hosting view with no window, because the width that SwiftUI gives a text is a fact of SwiftUI.
  - One exception: `CommandPaletteTests` runs `CommandPalettePanel` in a window that it does not show, because the selection of the field is a fact of the AppKit field editor, and the row that has the highlight is a fact of the drawn list. It types, presses keys and clicks with synthetic events, and reads the pixels of the list.
- **No terminal surface of the test host starts a process** (issues 1317 and 1318). Every surface there has manual IO, with no pty and no process (`GhosttyTerminalNSView.surfacesRunProcesses`). This is true for a tab, a split, the incubator and a test's own view. A test that feeds text to a surface holds the creation first (`GhosttyTerminalNSView.holdSurfaceCreation`), before the view gets a window. Then it calls `GhosttyTerminalNSView.makeManualSurfaceForTesting`, which refuses a view that has a surface already.
- **A test never opens a menu, an alert or another modal loop.** `UntrustedURLAlertTests` and `AlertKeysTests` show the window of an alert with no alpha, and start no modal loop. Ask `NSView.menu(for:)` for the menu, from the view at the click point outward (`ProjectCardMenuTests`). A test that sends a mouse-down to a view that tracks the click puts the mouse-up in the event queue first (`CardEditChromeTests`).
- **The test host has the look of a CI runner on every Mac.** The launch arguments of the test scheme (`project.yml`) set the language, the region, the accent and highlight colors, the scroll bars, the light look, keyboard navigation, and the accessibility settings of the display. They change no setting of the user. `TestHostTests` checks the look.
- These settings of the Mac still reach a test, because no launch argument sets them. A test must pass with each value:
  - The scale of the screen: 1x on a runner, 2x on a Retina Mac. A bitmap at 1x of a window at 2x is not a test of 1x: it blurs the lines. Use a window that has 1x as its `backingScaleFactor`.
  - The color profile and the size of the screen.
  - The time zone.
  - The dark look of macOS where the app reads it past AppKit (`GhosttyApp`, `AppleInterfaceStyle`), when the app sets its own look.
- **A test window with a title bar that can resize calls `keepOffTiling()`** (issue 1415). A tiling window manager (AeroSpace) gives such a window the size of a tile, also off the screen and with no alpha.
- A wait that polls for a condition must sleep. Do not use `Task.yield()` in a loop with a fixed count.
- An `AppState` of a test does not poll (`AppState.pollsPanes`, set in `TestModel.appState` and `TestModel.relaunch`). A test calls the poll's steps itself (`settleAllPanes`, `notePinnedForegroundChangesIfNeeded`).
- **The CLI contract** is in `server/src/cli/golden/` (`CLIContractTests` writes and checks it; `server/src/cli/contract.zig` reads it for the Zig CLI). `MACTERM_UPDATE_GOLDEN=1 mise run test` writes it again after a change on purpose. A change there changes the server build key.
