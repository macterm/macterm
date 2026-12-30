import AppKit
import Carbon
import Foundation
import os

/// The recording of a keybind in Settings → Keymaps. While one runs, the key
/// responders let every key through to it (`HotkeyCaptureView`).
@MainActor @Observable
final class HotkeyCaptureState {
    static let shared = HotkeyCaptureState()
    /// The binding whose row records.
    var recording: HotkeyBinding?
    var isCapturing: Bool { recording != nil }
}

enum HotkeyAction: String, CaseIterable, Identifiable {
    case newTab = "new_tab"
    case closePane = "close_pane"
    case closeTab = "close_tab"
    case splitRight = "split_right"
    case splitDown = "split_down"
    case splitAuto = "split_auto"
    case toggleSidebar = "toggle_sidebar"
    case toggleProjectMemory = "toggle_project_memory"
    case editCards = "edit_cards"
    case toggleToolbar = "toggle_toolbar"
    case recentTab = "recent_tab"
    case nextProject = "next_project"
    case previousProject = "previous_project"
    case nextGlobalTab = "next_global_tab"
    case previousGlobalTab = "previous_global_tab"
    case nextTabInProject = "next_tab_in_project"
    case previousTabInProject = "previous_tab_in_project"
    case focusPaneLeft = "focus_pane_left"
    case focusPaneDown = "focus_pane_down"
    case focusPaneUp = "focus_pane_up"
    case focusPaneRight = "focus_pane_right"
    case nextPane = "next_pane"
    case previousPane = "previous_pane"
    case resizePaneLeft = "resize_pane_left"
    case resizePaneDown = "resize_pane_down"
    case resizePaneUp = "resize_pane_up"
    case resizePaneRight = "resize_pane_right"
    case moveTabUp = "move_tab_up"
    case moveTabDown = "move_tab_down"
    case movePaneLeft = "move_pane_left"
    case movePaneDown = "move_pane_down"
    case movePaneUp = "move_pane_up"
    case movePaneRight = "move_pane_right"
    case newWindow = "new_window"
    case closeWindow = "close_window"
    case openProject = "open_project"
    case zoomPane = "zoom_pane"
    case settings
    case openSettingsFile = "open_settings_file"
    case toggleCommandPalette = "toggle_command_palette"
    case reloadGhosttyConfig = "reload_ghostty_config"
    /// The raw value is the name from before the rename. Stored keybinds and Shortcuts use it.
    case openGhosttyConfig = "open_macterm_config"
    case whatsNew = "whats_new"
    case toggleQuickTerminal = "toggle_quick_terminal"
    case renameTab = "rename_tab"
    case renameProject = "rename_project"
    case removeProject = "remove_project"
    case changeProjectDirectory = "change_project_directory"
    case copySessionID = "copy_session_id"
    case capturePane = "capture_pane"
    case copyMode = "copy_mode"
    case readOnlyMode = "read_only_mode"
    case resetZoom = "reset_zoom"
    case restartSession = "restart_session"
    case explainOutput = "explain_output"
    case previewMarkdownFile = "preview_markdown_file"
    case applyLayout = "apply_layout"
    case saveLayout = "save_layout"
    case separateAllPanes = "separate_all_panes"
    case separateCurrentPane = "separate_current_pane"
    case pinTab = "pin_tab"
    case unpinTab = "unpin_tab"
    case newScratchTab = "new_scratch_tab"
    case newPinnedTab = "new_pinned_tab"
    case autofillPassword = "autofill_password"
    case passwordManager = "password_manager"
    case files
    case newProjectInside = "new_project_inside"
    case moveToProject = "move_to_project"
    case moveProjectToProject = "move_project_to_project"
    case moveProjectUp = "move_project_up"
    case moveProjectDown = "move_project_down"
    case moveOutOfProject = "move_out_of_project"
    case capturePaletteScreenshot = "capture_palette_screenshot"

    var id: String { rawValue }

    /// User-facing name. Sourced from `AppCommand` so the palette and
    /// Settings don't drift apart.
    var title: String { appCommand.title }

    /// Every bindable action in the order the command palette lists its
    /// commands (`AppCommand.allCases`), so Settings → Keymaps sections run
    /// in the palette's order — Palettes first — rather than in this enum's.
    static var inCommandOrder: [HotkeyAction] {
        AppCommand.allCases.compactMap(\.hotkeyAction)
    }

    /// What Settings → Keymaps' search looks in (`Search`), in this order:
    /// the title, the section it sits in, the chord as shown (`⌘D`, `None`
    /// when unbound), the English title when the title is a translation, and
    /// the chord as written (`cmd+d`) when there is one.
    func searchFields(shortcut: String) -> [String] {
        let shown = HotkeyRegistry.displayString(for: shortcut)
        var fields = [title, appCommand.category.title, shown] + appCommand.searchAliases
        if !HotkeyRegistry.displaySymbols(for: shortcut).isEmpty { fields.append(shortcut) }
        return fields
    }

    /// Global by construction, with no flag to turn off: the quick terminal
    /// exists to be summoned from other apps, and its chord has been a Carbon
    /// hot key since the feature shipped — unflagging it would be a silent
    /// regression of that. Settings shows its checkbox ticked and disabled.
    var isAlwaysGlobal: Bool { self == .toggleQuickTerminal }

    var defaultShortcut: String {
        switch self {
        case .newTab: "cmd+t"
        case .closePane: "cmd+w"
        // Unbound by default: cmd+w already closes the tab pane-by-pane, and
        // a whole-tab close on a stray chord ends every session in it (busy
        // panes still confirm; a pinned tab only unloads).
        case .closeTab: "none"
        // Unbound by default, as Close Tab: a stray chord would end every
        // session of the project (a project with tabs still asks first).
        case .removeProject: "none"
        case .splitRight: "cmd+d"
        case .splitDown: "cmd+shift+d"
        case .splitAuto: "none"
        case .toggleSidebar: "cmd+\\"
        // ⌘I, for the panel that the toolbar's (i) button opens. Neither
        // Macterm nor ghostty binds it by default (ghostty's own inspector
        // is super+alt+i).
        case .toggleProjectMemory: "cmd+i"
        // The chord of Show/Hide Toolbar in Finder, Mail and Xcode. No ghostty
        // default binds it (only ⌘T, ⇧⌘T and ⌃⇧T). A hidden toolbar takes the
        // traffic lights and the window drag with it, so the way back must be
        // one keystroke.
        case .toggleToolbar: "cmd+opt+t"
        case .recentTab: "ctrl+tab"
        case .nextProject: "cmd+]"
        case .previousProject: "cmd+["
        // ctrl+]/ctrl+[ drive the project-scoped pair: cycling stops at the
        // project's own tabs, which is what a project boundary implies. The
        // cross-project pair keeps the chord's old job but ships unbound —
        // both pairs on one chord would register as a conflict in Settings,
        // and the responder's global branch runs first, so it would simply
        // shadow the scoped one. Users who want the old reach rebind it.
        case .nextGlobalTab: "none"
        case .previousGlobalTab: "none"
        case .nextTabInProject: "ctrl+]"
        case .previousTabInProject: "ctrl+["
        case .focusPaneLeft: "cmd+ctrl+h"
        case .focusPaneDown: "cmd+ctrl+j"
        case .focusPaneUp: "cmd+ctrl+k"
        case .focusPaneRight: "cmd+ctrl+l"
        case .nextPane: "none"
        case .previousPane: "none"
        case .resizePaneLeft: "cmd+shift+h"
        case .resizePaneDown: "cmd+shift+j"
        case .resizePaneUp: "cmd+shift+k"
        case .resizePaneRight: "cmd+shift+l"
        // ⌃⇧[/⌃⇧] move the tab through the sidebar's list, next to ⌃[/⌃]
        // that step through it. No ghostty default binds them.
        case .moveTabUp: "ctrl+shift+["
        case .moveTabDown: "ctrl+shift+]"
        // ⌘⌃ + an arrow moves the pane as ⌘⌃ + h/j/k/l moves focus.
        case .movePaneLeft: "cmd+ctrl+left"
        case .movePaneDown: "cmd+ctrl+down"
        case .movePaneUp: "cmd+ctrl+up"
        case .movePaneRight: "cmd+ctrl+right"
        case .newWindow: "cmd+n"
        case .closeWindow: "cmd+shift+w"
        case .openProject: "cmd+o"
        case .zoomPane: "cmd+shift+return"
        case .toggleCommandPalette: "cmd+p"
        // The macOS chord for an app's settings. The app menu's Settings…
        // item renders from this command, so a rebind moves the menu too.
        case .settings: "cmd+,"
        // As Open Ghostty Config below.
        case .openSettingsFile: "none"
        case .reloadGhosttyConfig: "cmd+shift+,"
        // Unbound by default: it opens an editor pane, which is a palette
        // action rather than a reflex, and ⌘, already belongs to Settings.
        case .openGhosttyConfig: "none"
        case .whatsNew: "none"
        case .toggleQuickTerminal: "ctrl+`"
        case .renameTab: "cmd+r"
        case .renameProject: "none"
        case .changeProjectDirectory: "none"
        case .copySessionID: "none"
        case .capturePane: "none"
        // Space is the one key that no ghostty default binds with ⌘⇧, and
        // the chord Alacritty's vi mode uses (with ⌃⇧).
        case .copyMode: "cmd+shift+space"
        // Unbound, as ghostty's `toggle_readonly` is: a stray chord would
        // make a pane drop the keys that follow it.
        case .readOnlyMode: "none"
        // Unbound: ghostty binds ⌘0 to `reset_font_size`.
        case .resetZoom: "none"
        // Unbound: it ends a shell, so no chord may fire it by accident.
        case .restartSession: "none"
        // Not ⌘E: ghostty binds it to `search_selection`, and a chord whose
        // command cannot run is swallowed, so ⌘E would do nothing on a Mac
        // without Apple Intelligence.
        case .explainOutput: "cmd+shift+e"
        // Nothing in Macterm or in ghostty's defaults takes the chord
        // (design/019 §3).
        case .previewMarkdownFile: "cmd+shift+m"
        // Unbound by default: both rewrite or replace the live pane tree, so a
        // stray keystroke on a stock binding would be destructive.
        case .applyLayout: "none"
        case .saveLayout: "none"
        // Unbound by default for the same reason: both restructure the live
        // pane tree (shells survive, but the layout doesn't).
        case .separateAllPanes: "none"
        case .separateCurrentPane: "none"
        // Unbound by default: pinning moves the tab between sidebar sections,
        // which is disorienting from a stray chord.
        case .pinTab: "none"
        case .unpinTab: "none"
        // Next to New Tab's cmd+t. Nothing in Macterm or in ghostty's
        // defaults takes the chord.
        case .newScratchTab: "cmd+shift+t"
        // Unbound by default, as Pin Tab: the plus button of the sidebar
        // and the palette reach it.
        case .newPinnedTab: "none"
        // iTerm2's Password Manager chord. It only acts while the focused
        // pane is at a prompt with a saved password; anywhere else it passes
        // through to the terminal.
        case .autofillPassword: "cmd+opt+f"
        // Unbound by default: ⌥⌘F, the obvious chord, is Autofill Password's.
        case .passwordManager: "none"
        // Unbound by default: the cards change rarely.
        case .editCards: "none"
        case .files: "none"
        // Unbound by default: the project tree changes rarely, and no
        // chord near the project commands is free.
        case .newProjectInside: "none"
        case .moveToProject: "none"
        case .moveProjectToProject: "none"
        case .moveProjectUp: "none"
        case .moveProjectDown: "none"
        case .moveOutOfProject: "none"
        // Unbound by default: only someone making an extension's screenshots
        // needs it, and it acts on the palette as it stands, so it's bound
        // to be pressed with the palette up.
        case .capturePaletteScreenshot: "none"
        }
    }
}

struct HotkeyShortcut: Identifiable, Equatable {
    let id: String
    let keyCode: UInt16 // Hardware keyCode for Carbon global hotkey registration.
    let keyToken: String // Logical key token used for local NSEvent matching.
    let modifiers: NSEvent.ModifierFlags

    /// Match by logical character, not hardware keyCode.
    func matches(_ event: NSEvent) -> Bool {
        guard let token = HotkeyRegistry.eventToken(event),
              token == keyToken
        else { return false }
        return event.modifierFlags.intersection(HotkeyRegistry.comparableModifierMask) == modifiers
    }

    /// The key as `RegisterEventHotKey` wants it: the hardware code. A global
    /// hot key is matched by position rather than by the character it types,
    /// which is what the `keyCodes` table (US-ANSI) already assumes.
    var carbonKeyCode: UInt32 { UInt32(keyCode) }

    /// Cocoa modifier flags translated to Carbon's bitmask. Carbon's hot-key
    /// API predates Cocoa and uses its own constants.
    var carbonModifiers: UInt32 {
        var mods: UInt32 = 0
        if modifiers.contains(.command) { mods |= UInt32(cmdKey) }
        if modifiers.contains(.option) { mods |= UInt32(optionKey) }
        if modifiers.contains(.control) { mods |= UInt32(controlKey) }
        if modifiers.contains(.shift) { mods |= UInt32(shiftKey) }
        return mods
    }
}

enum HotkeyRegistry {
    /// Modifier bits Macterm's shortcut grammar models. Real arrow/function-key
    /// NSEvents also carry `.numericPad`/`.function` in `.deviceIndependentFlagsMask`,
    /// which parsed shortcuts never include — so matching against the full mask
    /// makes every arrow-key binding fail to match its own live event.
    static let comparableModifierMask: NSEvent.ModifierFlags = [.command, .control, .shift, .option]

    private static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5,
        "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
        "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
        "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35,
        "return": 36, "enter": 36,
        "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47,
        "tab": 48, "space": 49, "`": 50,
        "escape": 53,
        "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    /// Reverse mapping: hardware keyCode → base key token.
    /// Used as a fallback when `charactersIgnoringModifiers` yields a shifted
    /// symbol (e.g. `<` from `shift+,`) that is not itself a valid key token.
    /// Populated from one representative per keyCode (lowercase for letters,
    /// unshifted for symbols).
    private static let keyCodeToBaseToken: [UInt16: String] = {
        var result: [UInt16: String] = [:]
        // Letters → lowercase
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            if let code = keyCodes[String(letter)] { result[code] = String(letter) }
        }
        // Digits → digit
        for digit in "0123456789" {
            if let code = keyCodes[String(digit)] { result[code] = String(digit) }
        }
        // Symbols and special keys — pick the unshifted/base form per keyCode.
        let baseEntries: [String: UInt16] = [
            "=": 24, "-": 27, "]": 30, "[": 33,
            "'": 39, ";": 41, "\\": 42, ",": 43, "/": 44, ".": 47,
            "tab": 48, "space": 49, "`": 50,
            "return": 36, "escape": 53,
            "left": 123, "right": 124, "down": 125, "up": 126,
        ]
        for (token, code) in baseEntries {
            result[code] = token
        }
        // Keypad Enter (kVK_ANSI_KeypadEnter = 76) is a distinct hardware key
        // from Return (36) and emits no `charactersIgnoringModifiers` we map,
        // so without this a keypad-Enter press produced no token and could
        // neither be bound nor match a `return` binding. Fold it to `return`.
        result[76] = "return"
        return result
    }()

    /// The unshifted/base key token for a hardware key code (lowercase letter,
    /// digit, or unshifted symbol), or nil for a code we don't map. Exposes the
    /// private reverse map so `GhosttyTerminalNSView.sendKey` can derive a key's
    /// base codepoint from a keycode alone (CLI-driven keys have no NSEvent).
    static func baseToken(forKeyCode keyCode: UInt16) -> String? {
        keyCodeToBaseToken[keyCode]
    }

    /// US-ANSI shifted forms of the symbol/digit keys, mirroring the layout the
    /// `keyCodes` table itself assumes. Letters shift by uppercasing, so they
    /// stay out of the table.
    private static let shiftedSymbols: [String: String] = [
        "1": "!", "2": "@", "3": "#", "4": "$", "5": "%",
        "6": "^", "7": "&", "8": "*", "9": "(", "0": ")",
        "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|",
        ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?",
        "`": "~",
    ]

    /// The literal text a printable key produces, or nil for a key that has no
    /// text form (arrows, tab, escape, return — libghostty encodes those from
    /// the keycode alone). `GhosttyTerminalNSView.sendKey` needs this because a
    /// CLI-driven key has no NSEvent to read `characters` from, and libghostty's
    /// key encoder emits a printable character only from the event's text —
    /// keycode + modifiers alone yield nothing for a bare letter.
    ///
    /// Resolved from the chord's own token, not the active keyboard layout: the
    /// `keyCodes` table is US-ANSI, so `pane key a` must type "a" whatever
    /// layout is installed rather than whatever that hardware key sits under.
    static func printableText(forKeyCode keyCode: UInt16, shift: Bool) -> String? {
        guard let token = baseToken(forKeyCode: keyCode) else { return nil }
        if token == "space" { return " " }
        guard token.count == 1 else { return nil }
        guard shift else { return token }
        if let shifted = shiftedSymbols[token] { return shifted }
        let upper = token.uppercased()
        return upper == token ? token : upper
    }

    /// Every key token the chord grammar accepts. Lets a test sweep the whole
    /// vocabulary for chords that parse but would deliver nothing.
    static var allKeyTokens: [String] {
        Array(keyCodes.keys)
    }

    private static let modifierOnlyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62]

    /// Characters produced by special keys → their named token form.
    private static let specialCharsToToken: [String: String] = [
        "\t": "tab",
        "\r": "return",
        " ": "space",
        "\u{1b}": "escape",
    ]

    /// Normalize an NSEvent's key to a token string.
    ///
    /// Priority:
    /// 1. Special chars (tab, return, space, escape)
    /// 2. Single printable ASCII that is itself a known key token → use as-is
    ///    (handles letters, digits, unshifted symbols — correct for Colemak/AZERTY)
    /// 3. Printable but NOT a known key token (e.g. `<`, `?`, `!` from shifted
    ///    symbols) → fall back to `keyCodeToBaseToken` to recover the base key
    /// 4. Not ASCII under ⌘ (a Cyrillic, Greek, Hebrew… letter) → the layout's
    ///    Command key map (`commandKeyCharacter`), so ⌘ + the key labelled С is ⌘C
    /// 5. Anything else (empty, arrows, not ASCII without ⌘) → by keyCode
    static func eventToken(_ event: NSEvent) -> String? {
        eventToken(
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            keyCode: event.keyCode,
            commandCharacter: commandKeyCharacter(for: event)
        )
    }

    /// `eventToken(_:)` over the event's parts. `commandCharacter` is what
    /// `commandKeyCharacter(for:)` read off the live layout; taking it as a
    /// value lets a test state any layout's answer rather than the host's.
    static func eventToken(charactersIgnoringModifiers chars: String?, keyCode: UInt16, commandCharacter: String?) -> String? {
        guard let chars else { return Self.keyCodeToBaseToken[keyCode] }

        // Special named keys
        if let token = specialCharsToToken[chars] { return token }

        // Single printable ASCII
        if let ascii = printableASCII(chars) {
            let lower = ascii.lowercased()
            // If the char itself is a known key token, use it directly.
            // This is the correct path for letters (layout-independent),
            // digits, and unshifted symbols.
            if keyCodes[lower] != nil { return lower }
            // Printable but not a known token (e.g. "<" from shift+, "?")
            // → fall back to the keyCode → base-token mapping.
            return Self.keyCodeToBaseToken[keyCode]
        }

        // Not ASCII: under ⌘, the layout's Command map names the key.
        if let command = commandCharacter?.lowercased(), keyCodes[command] != nil { return command }

        // Empty or multi-char, or no Command map to ask → try the key by position
        return Self.keyCodeToBaseToken[keyCode]
    }

    /// What a ⌘ chord's key types under the layout's Command key map, for a
    /// key that types no ASCII on its own — nil for every other event.
    ///
    /// A macOS keyboard layout carries a separate key map for chords with ⌘,
    /// and every Cyrillic, Greek, Hebrew and Arabic layout fills it with Latin
    /// QWERTY letters: the key labelled С types `с` alone and `c` with ⌘. The
    /// menu bar reads shortcuts through that map, so it names the key for
    /// Macterm's bindings (`eventToken`) and libghostty's alike —
    /// `GhosttyTerminalNSView.performKeyEquivalent` hands it over as the key's
    /// text, which is what libghostty resolves `super+c` from. The two must
    /// agree: a chord libghostty read as `w` while Macterm read it as something
    /// else would close the pane through ghostty's `close_surface` rather than
    /// Macterm's Close Pane. A key that types ASCII is left to its own
    /// character: the map is only asked where `eventToken`'s answer was
    /// otherwise a guess from the key's US-ANSI position.
    static func commandKeyCharacter(for event: NSEvent) -> String? {
        // `characters(byApplyingModifiers:)` raises for any other event type.
        guard event.type == .keyDown || event.type == .keyUp,
              event.modifierFlags.contains(.command),
              printableASCII(event.charactersIgnoringModifiers) == nil
        else { return nil }
        return printableASCII(event.characters(byApplyingModifiers: .command))
    }

    /// `chars` if it is a single printable ASCII character, else nil.
    private static func printableASCII(_ chars: String?) -> String? {
        guard let chars, chars.count == 1, let scalar = chars.unicodeScalars.first,
              scalar.value >= 0x20, scalar.value < 0x7F
        else { return nil }
        return chars
    }

    /// Fold input aliases to the single canonical token the event-matching
    /// path can actually produce. `"enter"` validates (it's in `keyCodes`) but
    /// `eventToken` only ever emits `"return"` for that key, so an un-normalized
    /// `"enter"` binding would validate in Settings yet never fire. Normalizing
    /// here keeps the set of tokens that parse identical to the set that match.
    private static func canonicalKeyToken(_ token: String) -> String {
        token == "enter" ? "return" : token
    }

    static func parseShortcut(_ raw: String) -> HotkeyShortcut? {
        let cleaned = raw.lowercased().replacingOccurrences(of: " ", with: "")
        if cleaned.isEmpty || cleaned == "none" || cleaned == "disabled" {
            return nil
        }

        let tokens = cleaned.split(separator: "+").map(String.init)
        guard let rawKeyToken = tokens.last else { return nil }
        let keyToken = canonicalKeyToken(rawKeyToken)
        guard let keyCode = keyCodes[keyToken] else {
            return nil
        }

        var modifiers: NSEvent.ModifierFlags = []
        for token in tokens.dropLast() {
            switch token {
            case "cmd",
                 "command",
                 "⌘": modifiers.insert(.command)
            case "ctrl",
                 "control",
                 "⌃": modifiers.insert(.control)
            case "shift",
                 "⇧": modifiers.insert(.shift)
            case "opt",
                 "option",
                 "alt",
                 "⌥": modifiers.insert(.option)
            default: return nil
            }
        }

        return HotkeyShortcut(id: cleaned, keyCode: keyCode, keyToken: keyToken, modifiers: modifiers)
    }

    static func shortcutString(from event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection(comparableModifierMask)
        if modifierOnlyCodes.contains(event.keyCode) { return nil }

        var parts: [String] = []
        if flags.contains(.command) { parts.append("cmd") }
        if flags.contains(.control) { parts.append("ctrl") }
        if flags.contains(.shift) { parts.append("shift") }
        if flags.contains(.option) { parts.append("opt") }
        guard !parts.isEmpty else { return nil }

        guard let keyToken = eventToken(event) else { return nil }
        guard keyCodes[keyToken] != nil else { return nil }
        parts.append(keyToken)
        return parts.joined(separator: "+")
    }

    /// The shortcut as one shown string, or "None" (localized) when it is
    /// unbound. Do not compare the result against a word: ask `isUnbound`.
    static func displayString(for shortcut: String) -> String {
        let symbols = displaySymbols(for: shortcut)
        return symbols.isEmpty ? String(localized: "None", comment: "A keybind that has no key") : symbols.joined()
    }

    /// Whether `shortcut` names no chord (empty, `none` or `disabled`), in
    /// any language — the question a comparison of `displayString` against
    /// "None" asks.
    static func isUnbound(_ shortcut: String) -> Bool {
        displaySymbols(for: shortcut).isEmpty
    }

    /// The shortcut's modifier glyphs and key label as separate elements, in
    /// Apple order — e.g. `["⇧", "⌘", "A"]`, `["⌘", "Tab"]`. Returns `[]` for a
    /// disabled/empty shortcut. Used to render each key as its own cap; the
    /// joined form is `displayString`.
    static func displaySymbols(for shortcut: String) -> [String] {
        let cleaned = shortcut.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleaned.isEmpty || cleaned == "disabled" || cleaned == "none" {
            return []
        }

        let tokens = cleaned.split(separator: "+").map(String.init)
        guard !tokens.isEmpty else { return [] }

        var symbols: [String] = []
        for token in tokens.dropLast() {
            switch token {
            case "cmd",
                 "command": symbols.append("⌘")
            case "ctrl",
                 "control": symbols.append("⌃")
            case "shift": symbols.append("⇧")
            case "opt",
                 "option",
                 "alt": symbols.append("⌥")
            default: break
            }
        }

        let key = tokens.last ?? ""
        let keyLabel: String = switch key {
        case "tab": "Tab"
        case "space": "Space"
        case "return",
             "enter": "↩"
        case "escape": "Esc"
        case "left": "←"
        case "right": "→"
        case "up": "↑"
        case "down": "↓"
        default: key.uppercased()
        }
        symbols.append(keyLabel)
        return symbols
    }

    // MARK: - The keybinds of the user (`Keybinds`)

    @MainActor
    private static var keybinds: Keybinds { Preferences.shared.keybinds }

    @MainActor
    static func selectedShortcutString(for action: HotkeyAction) -> String {
        keybinds.chord(action.rawValue)
    }

    @MainActor
    static func selectedShortcut(for action: HotkeyAction) -> HotkeyShortcut? {
        keybinds.shortcut(action.rawValue)
    }

    @MainActor
    static func setShortcutString(_ shortcut: String, for action: HotkeyAction) {
        keybinds.setChord(shortcut, for: action.rawValue)
    }

    /// What follows each change of a chord or a flag, from Settings or from
    /// an edit of `settings.yaml`.
    @MainActor
    static func keybindsDidChange() {
        // The views that show a binding refresh (the shortcut hints in
        // WelcomeView/EmptyProjectView).
        Preferences.shared.bumpHotkeyVersion()
        // SwiftUI writes the menu bar keys only at the next open of the
        // menu. Set the live NSMenuItems now, so a closed menu does not fire
        // a cleared chord.
        HotkeyMenuSync.sync()
        // The Carbon registration of a global binding follows its chord. It
        // follows both flags too: they contradict each other, because a
        // registration takes the chord before any pane sees it, so a global
        // one is refused while passthrough is on.
        GlobalHotkeys.shared.sync()
    }

    /// Actions the user flagged to pass through to a running program. The
    /// gate runs on EVERY keystroke, ahead of the action branches, so it
    /// scans only these.
    @MainActor
    static func passthroughActions() -> [HotkeyAction] {
        keybinds.passthroughActions
    }

    @MainActor
    static func passesThroughToPrograms(for action: HotkeyAction) -> Bool {
        keybinds.passthrough.contains(action.rawValue)
    }

    @MainActor
    static func setPassesThroughToPrograms(_ enabled: Bool, for action: HotkeyAction) {
        keybinds.setPassthrough(enabled, for: action.rawValue)
    }

    /// Actions whose chord is registered system-wide: the user-flagged ones
    /// plus the always-global quick terminal.
    @MainActor
    static func globalActions() -> [HotkeyAction] {
        keybinds.globalActions
    }

    @MainActor
    static func isGlobal(_ action: HotkeyAction) -> Bool {
        action.isAlwaysGlobal || keybinds.global.contains(action.rawValue)
    }

    /// A no-op for an always-global action.
    @MainActor
    static func setGlobal(_ enabled: Bool, for action: HotkeyAction) {
        guard !action.isAlwaysGlobal else { return }
        keybinds.setGlobal(enabled, for: action.rawValue)
    }

    static func isValidShortcutString(_ shortcut: String) -> Bool {
        let cleaned = shortcut.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cleaned.isEmpty || cleaned == "none" || cleaned == "disabled" {
            return true
        }
        return parseShortcut(cleaned) != nil
    }

    @MainActor
    static func matches(_ event: NSEvent, action: HotkeyAction) -> Bool {
        // No `shortcut.id != "none"` check: parseShortcut already returns nil
        // for none/disabled/empty, so a shortcut with id "none" is unreachable.
        guard let shortcut = selectedShortcut(for: action) else { return false }
        return shortcut.matches(event)
    }

    /// Canonical identity for a parsed shortcut — key token plus sorted
    /// modifier flags — so `cmd+shift+d` and `shift+cmd+d` compare equal.
    /// Returns `nil` for unparseable/disabled shortcuts (which never conflict).
    static func conflictKey(for shortcut: String) -> String? {
        guard let parsed = parseShortcut(shortcut) else { return nil }
        return "\(parsed.modifiers.rawValue):\(parsed.keyToken)"
    }

    /// Given the current shortcut string for each action, returns the set of
    /// action IDs that share a binding with at least one other action.
    /// Disabled/invalid bindings never conflict.
    static func conflictingActionIDs(in shortcuts: [String: String]) -> Set<String> {
        var idsByKey: [String: [String]] = [:]
        for (actionID, shortcut) in shortcuts {
            guard let key = conflictKey(for: shortcut) else { continue }
            idsByKey[key, default: []].append(actionID)
        }
        var conflicting: Set<String> = []
        for (_, ids) in idsByKey where ids.count > 1 {
            conflicting.formUnion(ids)
        }
        return conflicting
    }
}
