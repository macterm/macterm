import AppKit
import GhosttyKit

// The main `handleKeyEvent` used to be a 140-line cascade of if-statements in
// MactermApp.swift. These responders own focused slices of that logic and get
// ordered by the KeyRouter so disposition is explicit instead of implicit.

/// Toggles the unified command palette on its chord (`toggleCommandPalette`,
/// ⌘P by default). When the palette is visible, a chord whose command opens
/// a palette screen switches to that screen, and every other binding does
/// nothing. Keys that are not bindings pass through to SwiftUI's own key
/// handlers (arrow navigation, escape, typing).
@MainActor
final class PaletteResponder: KeyResponder {
    private let appState: AppState
    private let projectStore: ProjectStore

    init(appState: AppState, projectStore: ProjectStore) {
        self.appState = appState
        self.projectStore = projectStore
    }

    func handle(_ event: NSEvent) -> KeyDisposition {
        // Settings → Keymaps is recording a chord: it is the chord being
        // bound, not one to act on — the same guard `MainAppResponder` keeps.
        if HotkeyCaptureState.shared.isCapturing { return .passThrough }
        if HotkeyRegistry.matches(event, action: .toggleCommandPalette) {
            appState.isCommandPaletteVisible.toggle()
            return .handled
        }
        // Capture Palette acts on the palette as it stands, so its
        // chord is answered here, with the palette up, too.
        if appState.isCommandPaletteVisible, HotkeyRegistry.matches(event, action: .capturePaletteScreenshot) {
            PaletteScreenshot.capture(appState: appState)
            return .handled
        }
        // While the palette is up, it keeps the keyboard. A chord whose
        // command opens a palette screen (Files, Rename Tab, Move Tab to
        // Project, …) runs that command. Every other binding (⌘T, ⌘W, a
        // split) is consumed and does nothing: a pass-through would reach
        // the menu item with the same key equivalent, which would change
        // the tabs behind the palette. When two bindings share a chord, the
        // first in `HotkeyAction.allCases` owns it, as in `MainAppResponder`.
        if appState.isCommandPaletteVisible, paletteWindowIsKey,
           let action = HotkeyAction.allCases.first(where: { HotkeyRegistry.matches(event, action: $0) })
        {
            // While a screen shows Retry, ⌘R is Retry, also when a binding
            // uses ⌘R. Rename Tab, its default owner, has no menu item,
            // so the pass-through reaches `CommandPalette`.
            if appState.paletteShowsRetry, Self.isRetryChord(event) { return .passThrough }
            let ctx = AppCommandContext(appState: appState, projectStore: projectStore)
            let command = action.appCommand
            guard (command.paletteScope(in: ctx) ?? command.inputScope(in: ctx)) != nil else { return .handled }
            if let run = command.action(in: ctx) {
                run()
            } else if let notice = command.unavailableNotice(in: ctx) {
                appState.presentToast(notice)
            }
            return .handled
        }
        // A custom palette's chord: the same two outcomes as a built-in
        // screen's, with `PaletteHotkeys` as the table — after the actions'
        // chords, so a chord bound to both resolves as `MainAppResponder`
        // resolves it when the palette is down.
        if appState.isCommandPaletteVisible,
           let paletteID = PaletteHotkeys.shared.matchingPaletteID(for: event)
        {
            appState.openCustomPalette(id: paletteID)
            return .handled
        }
        // While the palette is visible, SwiftUI owns arrow / escape / etc.
        return .passThrough
    }

    /// Whether the key window is the window that shows the palette. Another
    /// window (Settings, the quick terminal's panel) keeps its keys while a
    /// palette is up behind it. With no key window (tests, launch), the
    /// palette's window is the one that takes keys.
    private var paletteWindowIsKey: Bool {
        guard let keyWindow = NSApp.keyWindow else { return true }
        return appState.appDelegate?.isTerminalWindow(keyWindow) ?? true
    }

    /// The palette's own Retry key, ⌘R (`CommandPalette`), fixed and not a
    /// binding. It is the palette's key only while a screen shows a failed
    /// listing: at all other times it is Rename Tab's default chord.
    /// It matches as a binding matches (`HotkeyShortcut.matches`), so a
    /// keyboard layout or Caps Lock gives the same answer for both.
    private static let retryShortcut = HotkeyRegistry.parseShortcut("cmd+r")

    static func isRetryChord(_ event: NSEvent) -> Bool {
        retryShortcut?.matches(event) ?? false
    }
}

/// Handles all hotkeys while the quick terminal is visible. Registered before
/// the main-app responder so split/close/focus route to the quick terminal
/// instead of the main window when the panel is up.
@MainActor
final class QuickTerminalResponder: KeyResponder {
    private static let focusActions: [(HotkeyAction, PaneFocusDirection)] = [
        (.focusPaneLeft, .left),
        (.focusPaneDown, .down),
        (.focusPaneUp, .up),
        (.focusPaneRight, .right),
    ]

    private static let resizeActions: [(HotkeyAction, PaneFocusDirection)] = [
        (.resizePaneLeft, .left),
        (.resizePaneDown, .down),
        (.resizePaneUp, .up),
        (.resizePaneRight, .right),
    ]

    private static let moveActions: [(HotkeyAction, PaneFocusDirection)] = [
        (.movePaneLeft, .left),
        (.movePaneDown, .down),
        (.movePaneUp, .up),
        (.movePaneRight, .right),
    ]

    func handle(_ event: NSEvent) -> KeyDisposition {
        let qt = QuickTerminalService.shared
        guard qt.isVisible else { return .passThrough }
        let state = qt.splitState

        // Passthrough gate, ahead of every branch: a binding the user flagged
        // yields to the program running in the focused pane (see
        // KeybindPassthrough). Returning `.passThrough` is only half the job —
        // `isAppShortcut` would otherwise swallow the chord once the event
        // reaches the surface's `keyDown`, so it consults the same policy.
        if KeybindPassthrough.yields(event: event, pane: state.tab?.focusedPane) {
            return .passThrough
        }

        // Quick-terminal toggle keystroke arrived while Macterm itself is
        // active. The same shortcut is also registered as a Carbon global
        // hot key (see QuickTerminalService.registerHotKey) for when other
        // apps are frontmost.
        if HotkeyRegistry.matches(event, action: .toggleQuickTerminal) {
            NotificationCenter.default.post(name: .toggleQuickTerminal, object: nil)
            return .handled
        }

        if HotkeyRegistry.matches(event, action: .splitRight) {
            guard let paneID = state.focusedPaneID else { return .passThrough }
            state.split(paneID: paneID, direction: .horizontal)
            return .handled
        }
        if HotkeyRegistry.matches(event, action: .splitDown) {
            guard let paneID = state.focusedPaneID else { return .passThrough }
            state.split(paneID: paneID, direction: .vertical)
            return .handled
        }
        if HotkeyRegistry.matches(event, action: .splitAuto) {
            guard let paneID = state.focusedPaneID else { return .passThrough }
            state.autoSplit(paneID: paneID)
            return .handled
        }
        if HotkeyRegistry.matches(event, action: .closePane) {
            guard let paneID = state.focusedPaneID else { return .passThrough }
            state.requestClosePane(paneID)
            return .handled
        }
        if HotkeyRegistry.matches(event, action: .zoomPane) {
            guard let paneID = state.focusedPaneID else { return .passThrough }
            state.toggleZoom(paneID)
            return .handled
        }
        // The pane modes act on the panel's focused pane, as in
        // `AppCommandActions`. A chord that falls through reaches the
        // main-app responder, which toggles the mode of the main window's
        // pane, so these swallow it also when the panel's pane has no view.
        if HotkeyRegistry.matches(event, action: .copyMode) {
            state.tab?.focusedPane.flatMap { SurfaceRegistry.shared.view(of: $0) }?.copyMode.toggle()
            return .handled
        }
        if HotkeyRegistry.matches(event, action: .readOnlyMode) {
            if let view = state.tab?.focusedPane.flatMap({ SurfaceRegistry.shared.view(of: $0) }), view.surface != nil {
                view.sendBindingAction("toggle_readonly")
            }
            return .handled
        }
        if HotkeyRegistry.matches(event, action: .resetZoom) {
            state.tab?.focusedPane.flatMap { SurfaceRegistry.shared.zoomedContent(of: $0) }?.resetZoom()
            return .handled
        }
        if let (_, dir) = Self.focusActions.first(where: { HotkeyRegistry.matches(event, action: $0.0) }) {
            guard let focusedID = state.focusedPaneID else { return .passThrough }
            if let bestID = state.splitRoot?.nearestPane(from: focusedID, direction: dir) {
                state.focusPane(bestID)
            }
            return .handled
        }
        if let (_, dir) = Self.resizeActions.first(where: { HotkeyRegistry.matches(event, action: $0.0) }) {
            state.resize(dir)
            return .handled
        }
        if let (_, dir) = Self.moveActions.first(where: { HotkeyRegistry.matches(event, action: $0.0) }) {
            state.moveFocusedPane(dir)
            return .handled
        }

        return .passThrough
    }
}

/// App-level hotkeys for the main window: split, close, focus, resize, tab
/// cycling, project navigation, new tab, new project, Cmd+digit tab
/// selection, etc. Runs after the palette and quick-terminal responders.
@MainActor
final class MainAppResponder: KeyResponder {
    private let appState: AppState
    private let projectStore: ProjectStore
    weak var mainWindow: NSWindow?
    private var tabIndexChord = TabIndexChord()

    init(appState: AppState, projectStore: ProjectStore) {
        self.appState = appState
        self.projectStore = projectStore
    }

    func handle(_ event: NSEvent) -> KeyDisposition {
        // Hotkey picker in Settings captures keystrokes — pass through so the
        // user's next keypress reaches the picker instead of triggering actions.
        if HotkeyCaptureState.shared.isCapturing { return .passThrough }

        // Everything below acts on the main terminal window's project.
        // When a different window is key — Settings, an alert sheet — none of
        // it may fire: Cmd+W would close a terminal tab behind the window the
        // user is actually looking at. Close shortcuts retarget to the key
        // window (the macOS convention: Cmd+W closes the key window). Pass-
        // through alone can't provide that — the system File > Close item is
        // replaced by our "Close Pane" (CommandGroup(replacing: .saveItem)),
        // so the menu bar would re-route Cmd+W right back to the tab. The
        // quick-terminal panel is exempt: QuickTerminalResponder has already
        // claimed its slice, and the app-wide keys that fall through (project
        // nav, new tab, …) intentionally keep working while the panel is up.
        //
        // This branch requires a KNOWN `mainWindow`: it only means "a DIFFERENT
        // window is key" when we know which one is the terminal window. At
        // launch `mainWindow` can still be briefly nil (its `didBecomeMain`
        // lands after responders install when the app is launched by direct
        // exec rather than LaunchServices), and a nil pointer is `!==` every
        // real window —
        // so without the `let main` guard, the terminal window itself would be
        // treated as "different", making Cmd+W close the window and Cmd+D
        // pass through until the first `didBecomeMain`. When `mainWindow` is
        // unknown, fall through to normal handling (the terminal window is the
        // only window that can be key that early).
        // "A different window" means a NON-TERMINAL window (Settings, an alert
        // sheet) — not "not the one cached window". With several terminal
        // windows open (#345) every one of them must take these keys, acting
        // on whichever is focused; gating on `mainWindow` identity would leave
        // every window but the first with a dead keymap. `isTerminalWindow` is
        // an exact registry rather than the `isTerminalWindowCandidate`
        // heuristic, which also matches Settings.
        //
        // The `mainWindow` guard survives for its original reason: before the
        // first window registers, `isTerminalWindow` answers false for every
        // window, and without it the terminal window itself would be treated
        // as "different" — making Cmd+W close the window and Cmd+D pass
        // through until registration lands.
        if mainWindow != nil, let keyWindow = NSApp.keyWindow,
           !(appState.appDelegate?.isTerminalWindow(keyWindow) ?? false),
           !(keyWindow is QuickTerminalPanel)
        {
            if HotkeyRegistry.matches(event, action: .closePane)
                || HotkeyRegistry.matches(event, action: .closeWindow)
            {
                keyWindow.performClose(nil)
                return .handled
            }
            return .passThrough
        }

        // The command palette owns the keyboard of its window
        // (`PaletteResponder`). This check comes after the different-window
        // branch above, so that ⌘W in Settings closes Settings while a
        // palette is open behind it.
        if appState.isCommandPaletteVisible { return .passThrough }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // Passthrough gate, ahead of every action branch: a binding the user
        // flagged yields to the program running in the focused pane (see
        // KeybindPassthrough). Placed AFTER the different-window branch above —
        // when another window is key the terminal isn't receiving keys at all,
        // so that branch's Cmd+W retarget must keep working regardless of what
        // the terminal's focused pane is running.
        if let projectID = appState.activeProjectID,
           KeybindPassthrough.yields(event: event, pane: appState.focusedPane(for: projectID))
        {
            return .passThrough
        }

        // Every configurable binding runs the `AppCommand` that owns it,
        // through `AppCommand.action(in:)` — the single source of truth shared
        // with the palette, the menu bar, the Dock menu and App Intents — so a
        // guard tightened there cannot be missed here. A nil action (no active
        // project, nothing to separate, no applicable layout file, …) falls
        // through as `.passThrough`, exactly as the palette hides the row.
        //
        // `HotkeyAction.allCases` order breaks ties when a user binds two
        // actions to one chord: the global tab pair precedes the in-project
        // pair, so the global one wins, as it always has. The quick-terminal
        // toggle is here too (the same chord is a Carbon global hot key for
        // when Macterm isn't active; this covers the in-app case).
        //
        // Two bindings were once answered here by hand and deliberately are
        // not any more. New Window: a "re-front the single window" fallback
        // from before multi-window answered `.handled` and so swallowed the
        // chord before the File menu's item — the only thing that opened a
        // window — ever saw it. Close Window: `mainWindow?.orderOut(nil)` HID
        // the first window whatever window the user was in, and a hidden
        // window stays registered and persisted, which is how quitting with
        // one window on screen brought two back. Both now run under the one
        // open/close policy in `AppCommandActions`.
        if let action = HotkeyAction.allCases.first(where: { HotkeyRegistry.matches(event, action: $0) }) {
            let ctx = AppCommandContext(appState: appState, projectStore: projectStore)
            guard let run = action.appCommand.action(in: ctx) else {
                // Unavailable for a reason worth saying (Files in a remote
                // project): say it rather than hand the chord on.
                guard let notice = action.appCommand.unavailableNotice(in: ctx) else { return .passThrough }
                appState.presentToast(notice)
                return .handled
            }
            run()
            return .handled
        }

        // A custom palette's chord (`PaletteHotkeys`), after the actions'
        // so a chord bound to both still runs the action, as two actions on
        // one chord resolve by order.
        if let paletteID = PaletteHotkeys.shared.matchingPaletteID(for: event) {
            appState.openCustomPalette(id: paletteID)
            return .handled
        }

        // Cmd+digit tab selection. Must check after the configurable hotkeys
        // so user bindings take precedence over digits.
        //
        // Digits accumulate into a multi-digit number while Command stays
        // down (see TabIndexChord), so a project with more than nine tabs
        // is fully reachable. Every digit 1-9 is still swallowed even when it
        // addresses nothing, matching the old single-digit binding; a `0` that
        // isn't a valid continuation passes through, since on its own it is
        // ghostty's reset-font-size chord, not ours.
        if flags == .command {
            let key = (event.charactersIgnoringModifiers ?? "").lowercased()
            if key.count == 1, let digit = Int(key), (0 ... 9).contains(digit),
               let projectID = appState.activeProjectID
            {
                // Auto-repeat must not accumulate: holding Cmd+1 down is one
                // request for tab 1, not a walk through 1, 11, 111.
                guard !event.isARepeat else { return .handled }
                let tabCount = appState.selectableTabCount(projectID: projectID)
                if let number = tabIndexChord.press(digit: digit, tabCount: tabCount) {
                    appState.selectTabByIndex(number - 1, projectID: projectID)
                    return .handled
                }
                return digit == 0 ? .passThrough : .handled
            }
        }

        return .passThrough
    }

    /// Ends an in-flight Cmd+digit run, so the next digit starts a fresh
    /// number instead of extending the last one. Driven by the flags monitor
    /// on Command release.
    func endTabIndexChord() {
        tabIndexChord.reset()
    }
}

/// Return and Cmd-Delete on the sidebar (`SidebarKey`, issue 0820).
/// Return renames the one selected row. Cmd-Delete removes the selection.
/// The keys act while the sidebar's outline view has the keys of a
/// terminal window. The window takes the keys before AppKit, and this
/// responder runs after `MainAppResponder`, so a keybind of the user on
/// either chord wins. A held key acts once. Text goes to the pane that the
/// window shows, or nowhere (`SidebarTyping`), and the keys
/// after text that went nowhere do nothing. Any other key goes on to the
/// sidebar.
@MainActor
final class SidebarKeyResponder: KeyResponder {
    private let appState: AppState
    private let projectStore: ProjectStore
    private let typing: SidebarTyping

    init(appState: AppState, projectStore: ProjectStore) {
        self.appState = appState
        self.projectStore = projectStore
        typing = SidebarTyping(appState: appState)
    }

    /// The key of the last press that acted. Its repeats stay here, also
    /// when the action moved the keys to a pane: a remove can show a tab
    /// whose terminal takes the keys, and a repeat of Cmd-Delete there
    /// would erase the typed line.
    private var heldKey: UInt16?

    func handle(_ event: NSEvent) -> KeyDisposition {
        if event.isARepeat, event.keyCode == heldKey { return .handled }
        heldKey = nil
        if typing.keep(event) { return .handled }
        guard let window = event.window, let outline = SidebarKeyFocus.outline(in: window),
              let windowState = appState.windowRegistry.state(for: window)
        else { return .passThrough }
        if SidebarTyping.isText(event) { return typing.type(event, on: outline, in: window, of: windowState) }
        let key = SidebarKey.of(keyCode: event.keyCode, modifiers: event.modifierFlags)
        if (123 ... 126).contains(event.keyCode) {
            // An arrow acts on the rows, also when the selection stays.
            outline.typedNowhereOn = nil
        } else if outline.typedNowhereOn == windowState.sidebar.selection,
                  key == .commandDelete || !event.modifierFlags.contains(.command)
        {
            return .handled
        }
        guard let key else { return .passThrough }
        guard let action = key.action(on: windowState.sidebar.selection) else { return .passThrough }
        heldKey = event.keyCode
        if !event.isARepeat {
            appState.perform(action, in: windowState, store: projectStore)
        }
        return .handled
    }
}

/// ghostty's `toggle_fullscreen` chord (⌃⌘F) in a main window where no
/// terminal has the keys: a project screen, the welcome view, the sidebar, a
/// Markdown pane, the palette (issue 1498). ghostty runs its keybinds only for
/// the terminal that has the keys, and the Enter Full Screen item of AppKit
/// has fn+F only. A terminal with the keys keeps the chord. This responder is
/// the last one, so a keybind of the user on the same chord wins.
@MainActor
final class FullScreenKeyResponder: KeyResponder {
    private let appState: AppState

    init(appState: AppState) {
        self.appState = appState
    }

    func handle(_ event: NSEvent) -> KeyDisposition {
        guard let window = event.window, appState.windowRegistry.state(for: window) != nil,
              !(window.firstResponder is GhosttyTerminalNSView),
              Self.isFullScreenChord(event, in: GhosttyApp.shared.config)
        else { return .passThrough }
        // A held chord is one request.
        if !event.isARepeat { window.toggleFullScreen(nil) }
        return .handled
    }

    /// Whether `event` is the chord that ghostty reports for the action. It
    /// is one chord: ghostty's second default, ⌘↩, stays with the terminal. A
    /// named key (Return, an arrow) never matches.
    static func isFullScreenChord(_ event: NSEvent, in config: ghostty_config_t?) -> Bool {
        guard let config else { return false }
        let action = "toggle_fullscreen"
        let trigger = ghostty_config_menu_trigger(config, action, UInt(action.utf8.count))
        guard let key = GhosttyKeyEquivalent.key(of: trigger) else { return false }
        return HotkeyRegistry.eventToken(event) == key
            && event.modifierFlags.intersection(HotkeyRegistry.comparableModifierMask) == GhosttyKeyEquivalent.modifiers(of: trigger.mods)
    }
}
