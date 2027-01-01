import Foundation
@testable import Macterm
import Testing

@MainActor
struct SettingsFileContentsTests {
    private func key(_ group: String, _ name: String) throws -> SettingsKey {
        try #require(SettingsKey.named(group, name))
    }

    private func error(_ text: String) -> SettingsFileError? {
        #expect(throws: SettingsFileError.self) { try SettingsFileContents(parsing: text) }
    }

    @Test
    func reads_the_values_and_gives_the_defaults() throws {
        let contents = try SettingsFileContents(parsing: """
        version: 1
        terminal:
          font-size: 14
          dark-theme: Catppuccin Mocha
        """)
        #expect(try contents.value(for: key("terminal", "font-size")) == .number(14))
        #expect(try contents.value(for: key("terminal", "dark-theme")) == .text("Catppuccin Mocha"))
        #expect(try contents.value(for: key("terminal", "light-theme")) == .text("eyesclosed"))
        #expect(contents.problems.isEmpty)
    }

    @Test
    func a_text_with_only_comments_has_no_values() throws {
        #expect(try SettingsFileContents(parsing: "# hello\n") == SettingsFileContents())
        #expect(try SettingsFileContents(parsing: "terminal:\n  # font-size: 14\n").problems.isEmpty)
    }

    @Test
    func lists_each_problem_with_its_line() throws {
        let contents = try SettingsFileContents(parsing: """
        version: 1
        ghostty:
          command: rm
        terminal:
          font-size: 900
          sparkle: true
          dark-theme: [a]
        general: dark
        """)
        #expect(contents.problems == [
            SettingsProblem(path: "ghostty", line: 2, reason: .unknownKey),
            SettingsProblem(path: "terminal.font-size", line: 5, reason: .outOfRange(used: .number(128))),
            SettingsProblem(path: "terminal.sparkle", line: 6, reason: .unknownKey),
            SettingsProblem(path: "terminal.dark-theme", line: 7, reason: .wrongValue),
            SettingsProblem(path: "general", line: 8, reason: .notAGroup),
        ])
        #expect(try contents.values == [key("terminal", "font-size"): .number(128)])
    }

    @Test
    func a_keybind_for_a_removed_action_gives_no_problem() throws {
        let contents = try SettingsFileContents(parsing: """
        keys:
          reload_ghostty_config: cmd+shift+r
          open_macterm_config: none
          fly_away: cmd+f
          passthrough: [open_macterm_config, new_tab]
          global: [reload_ghostty_config, fly_away]
        terminal:
          reload_ghostty_config: true
        """)
        #expect(contents.problems == [
            SettingsProblem(path: "keys.fly_away", line: 4, reason: .unknownKey),
            SettingsProblem(path: "keys.global", line: 6, reason: .unknownName("fly_away")),
            SettingsProblem(path: "terminal.reload_ghostty_config", line: 8, reason: .unknownKey),
        ])
        #expect(SettingsKey.removedActions.allSatisfy { HotkeyAction(rawValue: $0) == nil })
    }

    /// Any value: the line of a removed setting is not read.
    @Test(arguments: ["false", "true", "[a]"])
    func a_removed_setting_gives_no_problem(value: String) throws {
        let contents = try SettingsFileContents(parsing:
            "terminal:\n  dim-unfocused-splits: \(value)\n  bell: \(value)\n  font-size: 14\n"
        )
        #expect(contents.problems.isEmpty)
        #expect(try contents.values == [key("terminal", "font-size"): .number(14)])
        #expect(Set(SettingsKey.all.map(\.path)).isDisjoint(with: SettingsKey.removedPaths))
    }

    @Test
    func a_file_that_is_not_valid_gives_its_line() {
        let start = "version: 1\nkeys:\n  new_tab: cmd+t\n"
        for (rest, line) in [
            // The last line of the file, with and without an end of line.
            ("  close_tab cmd+w\n", 4), ("  close_tab cmd+w", 4), ("  global: [new_tab\n", 4), ("  close_tab: \"cmd+w\n\n\n", 4),
            // The error shows only in a later line.
            ("  close_tab cmd+w\n  split_right: cmd+d\n", 4), ("  global: [new_tab\nterminal:\n  glass: true\n", 4),
            ("  passthrough: {a: 1\n  split_right: cmd+d\n", 4),
            ("  split_right: cmd+d\n   close_tab: cmd+w\n", 5), ("  close_tab: a: b\n", 4), (
                "  split_right: cmd+d\n close_tab: cmd+w\n",
                5
            ),
        ] {
            #expect(error(start + rest)?.line == line, "\(rest)")
        }
        #expect(error("general:\n  auto-tile: true\ngeneral:\n  glass: true\n") == .repeatedKey("general", line: 3))
        #expect(error("- a\n- b\n") == .syntax(line: 1, detail: "the file has no groups"))
        #expect(error("general: *nothing\n") != nil)
    }

    @Test
    func reads_the_version() throws {
        #expect(try SettingsFileContents(parsing: "terminal: {}").version == 1)
        #expect(try SettingsFileContents(parsing: "version: 2").version == 2)
        #expect(try SettingsFileContents(parsing: "version: 1.5").version == 2)
        #expect(try SettingsFileContents(parsing: "version: 1e300").version > 1)
        for wrong in ["0", "soon", ".nan", "[1]"] {
            let contents = try SettingsFileContents(parsing: "version: \(wrong)")
            #expect(contents.problems == [SettingsProblem(path: "version", line: 1, reason: .wrongValue)], "\(wrong)")
            #expect(contents.version == 1)
        }
    }
}
