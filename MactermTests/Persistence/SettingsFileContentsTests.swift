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
    func a_file_that_is_not_valid_gives_its_line() {
        guard case let .syntax(line, _) = error("version: 1\ngeneral:\n  auto-tile: [true\nterminal:\n  a: 1\n") else {
            Issue.record("no syntax error")
            return
        }
        #expect((line ?? 0) >= 3)
        #expect(error("general:\n  auto-tile: true\ngeneral:\n  glass: true\n") == .syntax(
            line: 3,
            detail: "the key general is there two times"
        ))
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
