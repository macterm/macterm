import SwiftUI

/// SwiftUI button for an `AppCommand` in the menu bar. Reuses
/// `AppCommand.action(in:)` so the menu and palette can never drift apart.
/// Disables itself when the command doesn't apply in the current context
/// (e.g. "Next Tab" with no active project).
@MainActor
struct AppCommandMenuItem: View {
    let command: AppCommand
    let appState: AppState
    let projectStore: ProjectStore
    /// Optional title override. Defaults to `command.title`, but the menu
    /// bar can name an item for its menu (e.g. "New Project…" with an
    /// ellipsis). A literal at the call site is localizable.
    var titleOverride: LocalizedStringResource?
    /// Whether the item carries the command's keybind. A second item of the
    /// same command does not, so that one chord has one menu item.
    var carriesKeybind = true

    /// The binding of this moment. A rebind bumps the version, so the body
    /// runs again and SwiftUI keeps the new key at its next update of the
    /// item (issue 1143).
    private var shortcut: KeyboardShortcut? {
        _ = Preferences.shared.hotkeyVersion
        guard carriesKeybind, let action = command.hotkeyAction else { return nil }
        return menuShortcut(for: action)
    }

    var body: some View {
        let ctx = AppCommandContext(appState: appState, projectStore: projectStore)
        let action = command.action(in: ctx)
        let title = titleOverride.map { String(localized: $0) } ?? command.title(in: ctx)
        Button(title) {
            action?()
        }
        .disabled(action == nil)
        .keyboardShortcut(shortcut)
        // Record the rendered title so `HotkeyMenuSync` can find this item's
        // NSMenuItem later. Registering the same string that titles the Button
        // is what keeps the two from drifting — a `titleOverride` added at a
        // call site can't silently orphan the sync. Keyed on the title, so an
        // item whose title follows state (Hide Toolbar / Show Toolbar)
        // registers each title that it shows.
        .task(id: title) {
            if carriesKeybind, let hotkeyAction = command.hotkeyAction {
                HotkeyMenuSync.register(title: title, action: hotkeyAction)
            }
        }
    }
}

/// View → Toggle Project Insights, there only while the key window's project
/// offers it (`ProjectMemory.offersToggle`). A view of its own, because a
/// `.commands` tree is not built again from observable state, but a view's
/// body is.
struct ProjectInsightsMenuItem: View {
    let appState: AppState
    let projectStore: ProjectStore

    var body: some View {
        if ProjectMemory.offersToggle(for: appState.activeProjectID.flatMap { appState.model.project($0) }) {
            AppCommandMenuItem(
                command: .toggleProjectMemory,
                appState: appState,
                projectStore: projectStore,
                titleOverride: "Toggle Project Insights"
            )
        }
    }
}

/// The current keybind of `action` on a `Button` in a SwiftUI `.contextMenu`
/// (issue 1083). A closed `.contextMenu` answers no chord, so `KeyRouter`
/// stays the one owner of the keybind. `ProjectCardMenuTests` checks it.
///
/// SwiftUI keeps the menu of the last draw. The modifier reads
/// `Preferences.hotkeyVersion`, so a rebind draws the item again.
struct ContextMenuKeybind: ViewModifier {
    let action: HotkeyAction

    func body(content: Content) -> some View {
        content.keyboardShortcut(shortcut)
    }

    private var shortcut: KeyboardShortcut? {
        _ = Preferences.shared.hotkeyVersion
        return menuShortcut(for: action)
    }
}

/// The current binding of `action` as a SwiftUI `KeyboardShortcut`, from
/// the same parse that `HotkeyMenuSync` writes to a menu item, so the two
/// give one key. nil, no key in the menu, when the action has no binding,
/// or a binding that a menu cannot show.
@MainActor
private func menuShortcut(for action: HotkeyAction) -> KeyboardShortcut? {
    guard let parsed = HotkeyRegistry.parseShortcut(HotkeyRegistry.selectedShortcutString(for: action)),
          let key = HotkeyMenuSync.keyEquivalentString(for: parsed.keyToken).flatMap(\.first)
    else { return nil }
    var modifiers: EventModifiers = []
    if parsed.modifiers.contains(.command) { modifiers.insert(.command) }
    if parsed.modifiers.contains(.control) { modifiers.insert(.control) }
    if parsed.modifiers.contains(.shift) { modifiers.insert(.shift) }
    if parsed.modifiers.contains(.option) { modifiers.insert(.option) }
    return KeyboardShortcut(KeyEquivalent(key), modifiers: modifiers)
}
