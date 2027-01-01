import AppKit

/// What the user types while the sidebar has the keys (issue 1561). Text
/// is for a terminal, never for the rows: type-select would show another
/// project, and the Return at the end of a command would rename the row.
///
/// The pane of the selected tab takes the keys, and the text goes to it. A
/// tab that the user just clicked can show its pane some frames later, so
/// the keys wait for it. Without a pane (a project screen), the text goes
/// nowhere. So do the keys after it, until the user acts on the rows again
/// (`SidebarOutlineView.typedNowhereOn`).
@MainActor
final class SidebarTyping {
    private struct Hold {
        weak var window: NSWindow?
        weak var outline: SidebarOutlineView?
        let sidebar: SidebarPresentationState
        let selection: Set<SidebarItem>
        var events: [NSEvent]
    }

    private static let checkInterval: TimeInterval = 0.01

    private let appState: AppState
    /// How long the keys wait for the pane, counted in checks, as
    /// `RenameKeyHold` does.
    private let wait: TimeInterval
    private var hold: Hold?

    init(appState: AppState, wait: TimeInterval = 2) {
        self.appState = appState
        self.wait = wait
    }

    /// Whether `event` types text: a character, or a dead key, which has none
    /// yet. Return, Tab, Escape, Delete, the arrows and a chord with Command
    /// or Control do not.
    static func isText(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control]) else { return false }
        guard let first = event.characters?.unicodeScalars.first else { return true }
        // AppKit gives an arrow or a function key a private character.
        return first.properties.generalCategory != .control && !(0xF700 ... 0xF8FF).contains(first.value)
    }

    /// Keeps `event` when it follows text that waits for its pane. A chord
    /// with Command does not wait, except Cmd-Delete: after text it erases
    /// the line, and must not remove the row.
    func keep(_ event: NSEvent) -> Bool {
        guard let hold, hold.window === event.window,
              !event.modifierFlags.contains(.command)
              || SidebarKey.of(keyCode: event.keyCode, modifiers: event.modifierFlags) == .commandDelete
        else { return false }
        self.hold?.events.append(event)
        return true
    }

    /// Takes the text `event` of `outline`. With `.passThrough`, the pane
    /// has the keys and AppKit gives it the event.
    func type(_ event: NSEvent, on outline: SidebarOutlineView, in window: NSWindow, of windowState: WindowState) -> KeyDisposition {
        let selection = windowState.sidebar.selection
        if outline.typedNowhereOn == selection { return .handled }
        guard canShowPane(selection, in: windowState) else {
            outline.typedNowhereOn = selection
            return .handled
        }
        if let surface = surface(for: selection, in: window, of: windowState) {
            surface.content.focus(in: window)
            return window.firstResponder === outline ? .handled : .passThrough
        }
        hold = Hold(window: window, outline: outline, sidebar: windowState.sidebar, selection: selection, events: [event])
        waitForPane(of: windowState)
        return .handled
    }

    private func waitForPane(of windowState: WindowState) {
        let checks = Int(wait / Self.checkInterval)
        Task { [weak self, weak windowState] in
            for _ in 0 ..< checks {
                try? await Task.sleep(for: .seconds(Self.checkInterval))
                guard let self, let windowState, let hold = self.hold, let window = hold.window,
                      hold.sidebar.selection == hold.selection
                else { break }
                if let surface = self.surface(for: hold.selection, in: window, of: windowState) {
                    self.hold = nil
                    surface.content.focus(in: window)
                    self.send(hold.events, to: window, unless: hold.outline)
                    return
                }
                // The user gave the keys to another view.
                guard window.firstResponder === hold.outline || SidebarKeyFocus.hasNoKeyView(window) else { break }
            }
            guard let self, let hold = self.hold else { return }
            self.hold = nil
            hold.outline?.typedNowhereOn = hold.selection
        }
    }

    private func send(_ events: [NSEvent], to window: NSWindow, unless outline: SidebarOutlineView?) {
        guard let view = window.firstResponder as? NSView, view !== outline else { return }
        view.inputContext?.takeOver()
        for event in events where window.firstResponder === view {
            window.sendEvent(event)
        }
    }

    /// Whether `selection` shows a pane, now or some frames later. The
    /// window follows a click a turn later, so a project row shows no pane
    /// also while the window still shows the tab before it.
    private func canShowPane(_ selection: Set<SidebarItem>, in window: WindowState) -> Bool {
        guard selection.count == 1, let row = selection.first else { return shownTab(in: window) != nil }
        if case .tab = row { return true }
        return false
    }

    /// The surface in `window` of the tab that `selection` shows. A set of
    /// rows changes nothing in what the window shows.
    private func surface(for selection: Set<SidebarItem>, in window: NSWindow, of windowState: WindowState) -> PaneSurface? {
        let tab = if selection.count == 1, case let .tab(_, tabID)? = selection.first {
            appState.model.tab(tabID)
        } else {
            shownTab(in: windowState)
        }
        guard let tab, let paneID = tab.focusedPaneID, let pane = tab.splitRoot.findPane(id: paneID) else { return nil }
        return SurfaceRegistry.shared.surfaces(of: pane).first { $0.contentView?.window === window }
    }

    private func shownTab(in window: WindowState) -> TerminalTab? {
        window.activeProjectID.flatMap { appState.selectedTab(for: $0, in: window) }
    }
}
