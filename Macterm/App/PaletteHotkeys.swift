import AppKit
import Foundation
import os

/// Chords for custom palettes (`CustomPaletteStore`), beside the
/// `HotkeyAction` table. A palette defined in a file cannot be a case of
/// that enum — App Intents restate its cases, Carbon registration indexes
/// them — so its binding lives here, keyed by the palette's id, in the same
/// shortcut grammar (`HotkeyRegistry.parseShortcut`) under
/// `palette:<id>` in `Keybinds`, with the same two flags, so a palette's chord takes Pass to TUI and
/// Global exactly as an action's does — `HotkeyBinding.palette` is how the
/// registration and the passthrough gate see it. Unbound by default.
///
/// Three places ask the same question — "is this keyDown a custom
/// palette's chord?" — and must agree: `MainAppResponder` (open the palette
/// on it), `PaletteResponder` (switch to it while the palette is up) and
/// `GhosttyTerminalNSView.isAppShortcut` (keep it from libghostty).
/// `matchingPaletteID` is that one answer.
@MainActor @Observable
final class PaletteHotkeys {
    static let shared = PaletteHotkeys()

    /// Where the chords and flags are. A test gives its own, because other
    /// suites change the shared ones at the same time.
    private let keybinds: Keybinds
    /// Reconciles the Carbon registrations after a change of the palettes. A
    /// test gives a closure that does nothing, so it registers no real hot key.
    private let syncGlobalHotkeys: @MainActor () -> Void

    init(
        keybinds: Keybinds = Preferences.shared.keybinds,
        syncGlobalHotkeys: @escaping @MainActor () -> Void = { GlobalHotkeys.shared.sync() }
    ) {
        self.keybinds = keybinds
        self.syncGlobalHotkeys = syncGlobalHotkeys
    }

    /// Every palette file's id, bound or not — set by the store on each
    /// load, so a file added after launch is matchable at once.
    var paletteIDs: [String] = [] {
        didSet {
            guard paletteIDs != oldValue else { return }
            // A file added or removed changes which palettes can hold a
            // global chord.
            syncGlobalHotkeys()
        }
    }

    /// Carbon identifies a hot key by a `UInt32`; a palette gets one from
    /// here, stable for the life of the process (the ids are never
    /// persisted), above every action's (`GlobalHotkeys.hotKeyID`).
    nonisolated static let carbonIDBase: UInt32 = 1000
    @ObservationIgnored private var carbonIDs: [String: UInt32] = [:]

    func carbonID(paletteID: String) -> UInt32 {
        if let id = carbonIDs[paletteID] { return id }
        let id = Self.carbonIDBase + UInt32(carbonIDs.count)
        carbonIDs[paletteID] = id
        return id
    }

    func paletteID(forCarbonID id: UInt32) -> String? {
        carbonIDs.first { $0.value == id }?.key
    }

    func passesThrough(paletteID: String) -> Bool {
        keybinds.passthrough.contains(Self.rowID(paletteID: paletteID))
    }

    func setPassesThrough(_ enabled: Bool, paletteID: String) {
        keybinds.setPassthrough(enabled, for: Self.rowID(paletteID: paletteID))
    }

    func isGlobal(paletteID: String) -> Bool {
        keybinds.global.contains(Self.rowID(paletteID: paletteID))
    }

    func setGlobal(_ enabled: Bool, paletteID: String) {
        keybinds.setGlobal(enabled, for: Self.rowID(paletteID: paletteID))
    }

    /// The palettes on disk flagged to pass through, in file order.
    func passthroughPaletteIDs() -> [String] {
        paletteIDs.filter { passesThrough(paletteID: $0) }
    }

    /// The palettes on disk flagged global, in file order.
    func globalPaletteIDs() -> [String] {
        paletteIDs.filter { isGlobal(paletteID: $0) }
    }

    /// The parsed chord of a palette on disk, nil when unbound or unknown.
    func shortcut(paletteID: String) -> HotkeyShortcut? {
        paletteIDs.contains(paletteID) ? keybinds.shortcut(Self.rowID(paletteID: paletteID)) : nil
    }

    /// The palette's name in `Keybinds` and in `settings.yaml`, and its row in
    /// Settings → Keymaps. No `HotkeyAction.id` is the same.
    nonisolated static func rowID(paletteID: String) -> String {
        SettingsKey.palettePrefix + paletteID
    }

    func selectedShortcutString(paletteID: String) -> String {
        keybinds.chord(Self.rowID(paletteID: paletteID))
    }

    func setShortcutString(_ shortcut: String, paletteID: String) {
        keybinds.setChord(shortcut, for: Self.rowID(paletteID: paletteID))
    }

    /// Clear a palette's chord — when the row is cleared in Settings.
    func clearShortcut(paletteID: String) {
        setShortcutString("disabled", paletteID: paletteID)
    }

    /// The palette whose chord `event` is, bound or not enabled alike — the
    /// caller decides what a turned-off palette's chord says. Ties go to the
    /// first file by name, as `HotkeyAction.allCases` order does for actions.
    func matchingPaletteID(for event: NSEvent) -> String? {
        paletteIDs.first { keybinds.shortcut(Self.rowID(paletteID: $0))?.matches(event) == true }
    }

    /// Every custom palette's current chord by its Keymaps row id, for the
    /// conflict check beside the action bindings.
    func shortcutStringsByRowID() -> [String: String] {
        Dictionary(uniqueKeysWithValues: paletteIDs.map { (Self.rowID(paletteID: $0), selectedShortcutString(paletteID: $0)) })
    }
}
