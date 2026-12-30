import Foundation
import Observation

/// The keybinds of the user: the chord of each `HotkeyAction` and of each
/// extension's palette, and the bindings that are global or go to a program.
/// They are the group `keys` of `settings.yaml` (design 022), beside
/// `passthrough-programs`, which is a preference of `Preferences.InFile`.
///
/// A binding has one name in all of them: `HotkeyBinding.id`. The parsed
/// chords are kept here, because a key press asks for about 20 of them.
@MainActor @Observable
final class Keybinds {
    /// The chord of each action, and of each palette that has one.
    private(set) var chords: [String: String] = [:]
    /// The bindings with Pass to TUI, in the order of the file. A name of a
    /// newer Macterm or of an extension that is not here stays in it.
    private(set) var passthrough: [String] = []
    private(set) var global: [String] = []

    private var shortcuts: [String: HotkeyShortcut] = [:]
    @ObservationIgnored private(set) var passthroughActions: [HotkeyAction] = []
    @ObservationIgnored private(set) var globalActions: [HotkeyAction] = []

    /// Runs after each change, from Settings and from an edit of the file.
    @ObservationIgnored var didChange: () -> Void = { HotkeyRegistry.keybindsDidChange() }

    @ObservationIgnored private let file: PreferenceFile
    @ObservationIgnored private let defaults: UserDefaults

    init(file: PreferenceFile, defaults: UserDefaults) {
        self.file = file
        self.defaults = defaults
        read()
    }

    // MARK: - Reading

    func chord(_ name: String) -> String {
        chords[name] ?? HotkeyAction(rawValue: name)?.defaultShortcut ?? "none"
    }

    func shortcut(_ name: String) -> HotkeyShortcut? {
        shortcuts[name]
    }

    /// Takes what the file says now.
    func reload() {
        read()
        didChange()
    }

    private func read() {
        let palettes = file.store.contents.written.map(\.name).filter { $0.hasPrefix(SettingsKey.palettePrefix) }
            + OldKeybinds.paletteChords(in: defaults).keys
            // One that is not written yet.
            + self.chords.keys.filter { $0.hasPrefix(SettingsKey.palettePrefix) }
        var chords: [String: String] = [:]
        for name in HotkeyAction.allCases.map(\.rawValue) + palettes {
            guard let key = SettingsKey.named(SettingsKey.bindingsGroup, name) else { continue }
            if file.usesOldValue(key), let old = defaults.string(forKey: OldKeybinds.chordName(name)) {
                chords[name] = old
            } else if case let .text(chord) = file.current(key) {
                chords[name] = chord
            }
        }
        self.chords = chords
        passthrough = names(Self.passthroughKey, old: OldKeybinds.passthroughSuffix)
        global = names(Self.globalKey, old: OldKeybinds.globalSuffix)
        derive()
    }

    private func names(_ key: SettingsKey, old suffix: String) -> [String] {
        if file.usesOldValue(key) {
            let old = OldKeybinds.flagged(suffix, in: defaults)
            if !old.isEmpty { return old }
        }
        if case let .list(names) = file.current(key) { return names }
        return []
    }

    private func derive() {
        shortcuts = chords.compactMapValues(HotkeyRegistry.parseShortcut)
        passthroughActions = HotkeyAction.allCases.filter { passthrough.contains($0.rawValue) }
        globalActions = HotkeyAction.allCases.filter { $0.isAlwaysGlobal || global.contains($0.rawValue) }
    }

    // MARK: - Writing

    func setChord(_ chord: String, for name: String) {
        guard let key = SettingsKey.named(SettingsKey.bindingsGroup, name) else { return }
        let chord = OldKeybinds.inFile(chord)
        chords[name] = chord
        file.set(.text(chord), for: key)
        derive()
        didChange()
    }

    func setPassthrough(_ enabled: Bool, for name: String) {
        passthrough = Self.toggled(name, enabled, in: passthrough)
        file.set(.list(passthrough), for: Self.passthroughKey)
        derive()
        didChange()
    }

    /// A no-op for an always-global action.
    func setGlobal(_ enabled: Bool, for name: String) {
        guard HotkeyAction(rawValue: name)?.isAlwaysGlobal != true else { return }
        global = Self.toggled(name, enabled, in: global)
        file.set(.list(global), for: Self.globalKey)
        derive()
        didChange()
    }

    private static func toggled(_ name: String, _ enabled: Bool, in names: [String]) -> [String] {
        if names.contains(name) == enabled { return names }
        return enabled ? names + [name] : names.filter { $0 != name }
    }

    // MARK: - The keys

    static let passthroughKey = fixedKey("passthrough")
    static let globalKey = fixedKey("global")

    private static func fixedKey(_ name: String) -> SettingsKey {
        guard let key = SettingsKey.named(SettingsKey.bindingsGroup, name) else {
            preconditionFailure("keys.\(name) is not in SettingsKey.all")
        }
        return key
    }
}

/// The keybinds that an older Macterm kept in UserDefaults, for the one-time
/// copy to the file (`PreferenceFile.copyOnce`).
@MainActor
enum OldKeybinds {
    static let passthroughSuffix = ".passthrough"
    static let globalSuffix = ".global"
    private static let prefix = "macterm.hotkey."
    private static let palettePrefix = "macterm.hotkey.palette."

    /// The name in UserDefaults of the chord of a binding.
    static func chordName(_ name: String) -> String {
        guard name.hasPrefix(SettingsKey.palettePrefix) else { return prefix + name }
        return palettePrefix + name.dropFirst(SettingsKey.palettePrefix.count)
    }

    /// The word of the file for no chord is `none`.
    static func inFile(_ chord: String) -> String {
        HotkeyRegistry.isUnbound(chord) ? "none" : chord
    }

    /// The chords of the palettes, also of an extension that is not
    /// installed now. A chord is a text and a flag is not, so a palette can
    /// have a name that ends as a flag does.
    static func paletteChords(in defaults: UserDefaults) -> [String: String] {
        var chords: [String: String] = [:]
        for (name, value) in defaults.dictionaryRepresentation() where name.hasPrefix(palettePrefix) {
            guard let chord = value as? String else { continue }
            chords[SettingsKey.palettePrefix + name.dropFirst(palettePrefix.count)] = chord
        }
        return chords
    }

    /// The bindings with a flag: the actions, then the palettes by name.
    static func flagged(_ suffix: String, in defaults: UserDefaults) -> [String] {
        let actions = HotkeyAction.allCases.filter { !$0.isAlwaysGlobal || suffix != globalSuffix }
            .map(\.rawValue).filter { defaults.bool(forKey: prefix + $0 + suffix) }
        let palettes = defaults.dictionaryRepresentation().filter { name, value in
            name.hasPrefix(palettePrefix) && name.hasSuffix(suffix) && !(value is String) && defaults.bool(forKey: name)
        }
        return actions + palettes.keys.map { SettingsKey.palettePrefix + $0.dropFirst(palettePrefix.count).dropLast(suffix.count) }.sorted()
    }

    /// Each keybind that the copy asks for.
    static func all(in defaults: UserDefaults) -> [OldSetting] {
        let names = HotkeyAction.allCases.map(\.rawValue) + paletteChords(in: defaults).keys.sorted()
        let chords = names.compactMap { name in
            SettingsKey.named(SettingsKey.bindingsGroup, name).map { key in
                OldSetting(key: key) { defaults, _ in
                    guard let chord = defaults.string(forKey: chordName(name)) else { return .none }
                    let value = SettingsValue.text(inFile(chord))
                    return key.checked(value).value == nil ? .notForTheFile : .value(value)
                }
            }
        }
        return chords + [(Keybinds.passthroughKey, passthroughSuffix), (Keybinds.globalKey, globalSuffix)].map { key, suffix in
            OldSetting(key: key) { defaults, _ in
                let names = flagged(suffix, in: defaults)
                if names.isEmpty { return .none }
                return key.checked(.list(names)).value == nil ? .notForTheFile : .value(.list(names))
            }
        }
    }
}
