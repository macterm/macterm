import Foundation
import GhosttyKit
@testable import Macterm
import Testing

@MainActor
struct TerminalBehaviorTests {
    /// Each default is the behavior that Macterm had before the settings: a
    /// shape and a blink that the user did not set, both Option keys as
    /// Alt, the Dock bounce and badge with no sound, and a dim of 0.7.
    @Test
    func the_defaults_are_macterms_behavior_of_before() {
        #expect(TerminalBehavior.defaults.overrideLines() == [
            #"cursor-style = """#,
            #"cursor-style-blink = """#,
            "macos-option-as-alt = true",
            "bell-features = attention,no-system",
            "unfocused-split-opacity = 0.7",
        ])
        #expect(TerminalBehavior.defaults.shellCursorFlag == "cursor")
    }

    @Test
    func each_choice_writes_ghosttys_value() {
        let behavior = TerminalBehavior(
            cursorShape: .bar, cursorBlink: .off, optionAsAlt: .left, bellAttention: false, bellSound: true, dimsUnfocusedSplits: false
        )
        #expect(behavior.overrideLines() == [
            #"cursor-style = "bar""#,
            #"cursor-style-blink = "false""#,
            "macos-option-as-alt = left",
            "bell-features = no-attention,system",
            "unfocused-split-opacity = 1",
        ])
        #expect(behavior.shellCursorFlag == "no-cursor")
    }

    /// libghostty parses each bell line from its defaults, so the line keeps
    /// the user's flags in front, and the two flags of the settings win.
    @Test
    func the_bell_line_keeps_the_users_other_flags() {
        func bell(_ text: String?) -> String? {
            TerminalBehavior.defaults.overrideLines(userConfigText: text).first { $0.hasPrefix("bell-features") }
        }
        #expect(bell(nil) == "bell-features = attention,no-system")
        #expect(bell("bell-features = audio,system,no-attention\n") == "bell-features = audio,system,no-attention,attention,no-system")
        #expect(bell("bell-features = audio\nbell-features =\n") == "bell-features = attention,no-system")
        #expect(bell("bell-features = true\n") == "bell-features = system,audio,attention,title,border,attention,no-system")
        #expect(bell("bell-features = false\n") == "bell-features = no-system,no-audio,no-attention,no-title,no-border,attention,no-system")
        // libghostty refuses a line with an unknown flag, so the user's line
        // set nothing, and it must not refuse the line of the settings.
        #expect(bell("bell-features = audio,bell\n") == "bell-features = attention,no-system")
    }

    /// The overrides are the last layer, so the user's lines for these keys
    /// do nothing. Each value goes through libghostty with no diagnostic.
    @Test
    func the_lines_win_over_the_users_lines_in_libghostty() throws {
        let user = """
        cursor-style = underline
        cursor-style-blink = false
        macos-option-as-alt = left
        bell-features = system,no-attention
        unfocused-split-opacity = 0.4

        """
        let defaults = try load(user + TerminalBehavior.defaults.overrideLines().joined(separator: "\n"))
        defer { ghostty_config_free(defaults) }
        #expect(ghostty_config_diagnostics_count(defaults) == 0)
        #expect(GhosttyConfigKey.tag("cursor-style").read(from: defaults) == "block")
        #expect(GhosttyConfigKey.tag("macos-option-as-alt").read(from: defaults) == "true")
        #expect(GhosttyConfigKey.double("unfocused-split-opacity").read(from: defaults) == 0.7)
        let bell = try GhosttyApp.BellFeatures(rawValue: #require(GhosttyConfigKey.packed("bell-features").read(from: defaults)))
        #expect(bell.contains(.attention))
        #expect(!bell.contains(.system))

        for shape in CursorShape.allCases where shape != .default {
            for blink in [CursorBlink.on, .off] {
                for option in OptionAsAlt.allCases {
                    let behavior = TerminalBehavior(
                        cursorShape: shape, cursorBlink: blink, optionAsAlt: option,
                        bellAttention: false, bellSound: true, dimsUnfocusedSplits: false
                    )
                    let config = try load(user + behavior.overrideLines().joined(separator: "\n"))
                    defer { ghostty_config_free(config) }
                    #expect(ghostty_config_diagnostics_count(config) == 0)
                    #expect(GhosttyConfigKey.tag("cursor-style").read(from: config) == shape.rawValue)
                    #expect(GhosttyConfigKey.bool("cursor-style-blink").read(from: config) == (blink == .on))
                    #expect(GhosttyConfigKey.tag("macos-option-as-alt").read(from: config) == option.rawValue)
                    #expect(GhosttyConfigKey.double("unfocused-split-opacity").read(from: config) == 1)
                    let bell = try GhosttyApp.BellFeatures(rawValue: #require(GhosttyConfigKey.packed("bell-features").read(from: config)))
                    #expect(bell.contains(.system))
                    #expect(!bell.contains(.attention))
                }
            }
        }
    }

    private func load(_ text: String) throws -> ghostty_config_t {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("macterm-behavior-\(UUID().uuidString).conf")
        try (text + "\n").write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let config = try #require(ghostty_config_new())
        ghostty_config_load_file(config, file.path)
        ghostty_config_finalize(config)
        return config
    }

    // MARK: - The copy from the ghostty config

    @Test
    func a_config_with_none_of_the_keys_copies_the_defaults() {
        #expect(TerminalBehavior.copied(userConfigText: nil) == .defaults)
        #expect(TerminalBehavior.copied(userConfigText: "font-size = 14\n") == .defaults)
    }

    /// Shell integration draws a bar at the prompt over `cursor-style`, so
    /// a block with the `cursor` flag on is the default, and a style with
    /// the flag off is that shape.
    @Test
    func the_shape_keeps_what_the_prompt_and_programs_showed() {
        func shape(_ text: String) -> CursorShape {
            TerminalBehavior.copied(userConfigText: text).cursorShape
        }
        #expect(shape("cursor-style = block\n") == .default)
        #expect(shape("cursor-style = bar\n") == .bar)
        #expect(shape("cursor-style = underline\n") == .underline)
        #expect(shape("cursor-style = block_hollow\n") == .default)
        #expect(shape("shell-integration-features = no-cursor\n") == .block)
        #expect(shape("shell-integration-features = false\ncursor-style = underline\n") == .underline)
        #expect(shape("shell-integration-features = no-cursor\ncursor-style = block_hollow\n") == .block)
    }

    @Test
    func the_other_values_are_copied() {
        let text = """
        cursor-style-blink = false
        macos-option-as-alt = right
        bell-features = no-attention,system
        unfocused-split-opacity = 1

        """
        #expect(TerminalBehavior.copied(userConfigText: text) == TerminalBehavior(
            cursorShape: .default, cursorBlink: .off, optionAsAlt: .right, bellAttention: false, bellSound: true, dimsUnfocusedSplits: false
        ))
        let other = "cursor-style-blink = true\nmacos-option-as-alt = false\nbell-features = true\nunfocused-split-opacity = 0.5\n"
        #expect(TerminalBehavior.copied(userConfigText: other) == TerminalBehavior(
            cursorShape: .default, cursorBlink: .on, optionAsAlt: .off, bellAttention: true, bellSound: true, dimsUnfocusedSplits: true
        ))
    }

    /// An empty value resets a key in ghostty, and a value that ghostty
    /// does not take keeps the default.
    @Test
    func a_reset_or_an_unknown_value_keeps_the_default() {
        let text = """
        macos-option-as-alt = left
        macos-option-as-alt =
        cursor-style-blink = maybe
        bell-features = system
        bell-features =
        unfocused-split-opacity = dim

        """
        #expect(TerminalBehavior.copied(userConfigText: text, layoutID: "com.apple.keylayout.US") == .defaults)
    }

    /// Only a value that ghostty's enum takes is copied. An empty value
    /// reset Macterm's defaults line, so the keyboard layout decided.
    @Test
    func option_as_alt_copies_what_ghostty_took() {
        func option(_ value: String, layout: String? = nil) -> OptionAsAlt {
            TerminalBehavior.copied(userConfigText: "macos-option-as-alt = \(value)\n", layoutID: layout).optionAsAlt
        }
        #expect(option("left") == .left)
        #expect(option("false") == .off)
        #expect(option("0") == .both)
        #expect(option("", layout: "com.apple.keylayout.German") == .off)
        #expect(option("", layout: "com.apple.keylayout.US") == .both)
    }

    /// A bell line with a flag that libghostty refuses set nothing.
    @Test
    func a_refused_bell_line_copies_nothing() {
        #expect(TerminalBehavior.copied(userConfigText: "bell-features = system,bell\n") == .defaults)
    }

    /// A bell line keeps ghostty's default of each flag that it does not name.
    @Test
    func a_bell_line_starts_from_ghosttys_defaults() {
        let copied = TerminalBehavior.copied(userConfigText: "bell-features = system\n")
        #expect(copied.bellAttention)
        #expect(copied.bellSound)
    }

    /// The copy runs one time, and sets every value from the copy.
    @Test
    func the_copy_runs_one_time() throws {
        let preferences = Preferences.shared
        let store = Preferences.defaults
        try #require(preferences.terminalBehavior == .defaults)
        let before = store.stringArray(forKey: Preferences.Keys.copiedTerminalBehaviorFields)
        defer {
            preferences.copyTerminalBehaviorRestoring(.defaults)
            store.set(before, forKey: Preferences.Keys.copiedTerminalBehaviorFields)
        }
        store.removeObject(forKey: Preferences.Keys.copiedTerminalBehaviorFields)
        let copied = TerminalBehavior(
            cursorShape: .underline, cursorBlink: .off, optionAsAlt: .left, bellAttention: false, bellSound: true,
            dimsUnfocusedSplits: false
        )
        #expect(preferences.copyTerminalBehaviorOnce { copied })
        #expect(preferences.terminalBehavior == copied)
        #expect(!preferences.copyTerminalBehaviorOnce { .defaults })
        #expect(preferences.terminalBehavior == copied)
    }

    /// A setting that a later version adds is copied at its first launch,
    /// and the settings that were copied before keep the user's choices.
    @Test
    func a_new_setting_is_copied_alone() {
        let user = TerminalBehavior(
            cursorShape: .bar, cursorBlink: .on, optionAsAlt: .right, bellAttention: true, bellSound: false, dimsUnfocusedSplits: true
        )
        let copied = TerminalBehavior(
            cursorShape: .underline, cursorBlink: .off, optionAsAlt: .left, bellAttention: false, bellSound: true,
            dimsUnfocusedSplits: false
        )
        let done = Set(TerminalBehavior.fields.map(\.name)).subtracting(["dimsUnfocusedSplits"])
        var expected = user
        expected.dimsUnfocusedSplits = false
        #expect(user.filling(from: copied, except: done) == expected)
        #expect(user.filling(from: copied, except: []) == copied)
    }

    /// Each stored value of the struct has a field, so the copy fills it.
    @Test
    func every_setting_has_a_field() {
        let names = Mirror(reflecting: TerminalBehavior.defaults).children.compactMap(\.label)
        #expect(names == TerminalBehavior.fields.map(\.name))
    }

    @Test
    func a_stored_value_that_is_not_known_reads_as_the_default() {
        let defaults = IsolatedDefaults.make()
        defaults.set("triangle", forKey: Preferences.Keys.terminalCursorShape.name)
        defaults.set("sometimes", forKey: Preferences.Keys.terminalOptionAsAlt.name)
        #expect(Preferences.Keys.terminalCursorShape.read(defaults) == .default)
        #expect(Preferences.Keys.terminalOptionAsAlt.read(defaults) == .both)
    }
}

private extension Preferences {
    /// Puts the values back with no config reload, through the copy.
    func copyTerminalBehaviorRestoring(_ behavior: TerminalBehavior) {
        Preferences.defaults.removeObject(forKey: Keys.copiedTerminalBehaviorFields)
        copyTerminalBehaviorOnce { behavior }
    }
}
