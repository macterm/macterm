import Foundation
@testable import Macterm
import Testing

/// The write that keeps the lines of the user (design 022, "Two writers").
@MainActor
struct SettingsFileEditorTests {
    private func set(_ path: String, _ value: SettingsValue?, in text: String) throws -> String {
        let parts = path.split(separator: ".", maxSplits: 1).map(String.init)
        return try SettingsFileEditor.setting(value, for: #require(SettingsKey.named(parts[0], parts[1])), in: text)
    }

    private static let file = """
    # My settings
    version: 1

    # The look
    terminal:
        font-size: 14   # for the big screen
        dark-theme: 'Catppuccin Mocha' # quoted
        # a comment at the end of the group

    future:   # a newer key
      x: { a: 1 }

    keys:
      split_right: cmd+d
      global:
        # the first
        - split_right   # one
        # the second
        - "palette:docker"
      # after the list
    # the end

    """

    // MARK: - A value

    @Test
    func changes_only_the_value_of_the_key() throws {
        #expect(try set("terminal.font-size", .number(16.5), in: Self.file)
            == Self.file.replacingOccurrences(of: "font-size: 14 ", with: "font-size: 16.5 "))
        #expect(try set("terminal.dark-theme", .text("eyesclosed"), in: Self.file)
            == Self.file.replacingOccurrences(of: "'Catppuccin Mocha'", with: "eyesclosed"))
        #expect(try set("keys.split_right", .text("none"), in: Self.file)
            == Self.file.replacingOccurrences(of: "cmd+d", with: "none"))
    }

    @Test
    func a_name_gets_quotes_only_when_it_needs_them() throws {
        let text = "terminal:\n  dark-theme: a\n"
        for (name, written) in [
            ("Catppuccin Mocha", "Catppuccin Mocha"), ("나눔고딕", "나눔고딕"), ("true", "\"true\""), ("12", "\"12\""), ("~", "\"~\""),
            ("a: b", "\"a: b\""), ("a #b", "\"a #b\""), ("- a", "\"- a\""), ("back\\slash", "back\\slash"), ("a ", "\"a \""),
            ("2020-01-01", "\"2020-01-01\""), ("🙂", "\"🙂\""),
        ] {
            #expect(try set("terminal.dark-theme", .text(name), in: text) == "terminal:\n  dark-theme: \(written)\n")
        }
    }

    @Test
    func writes_each_kind() throws {
        let text = "version: 1\n"
        #expect(try set("general.auto-tile", .bool(true), in: text) == "version: 1\ngeneral:\n  auto-tile: true\n")
        #expect(try set("general.scratch-tab-lifetime", .text("off"), in: text) == "version: 1\ngeneral:\n  scratch-tab-lifetime: off\n")
        #expect(try set("terminal.font-family", .list(["Menlo"]), in: text) == "version: 1\nterminal:\n  font-family: Menlo\n")
        #expect(try set("terminal.font-family", .list(["A, B", "C"]), in: text) == "version: 1\nterminal:\n  font-family: [\"A, B\", C]\n")
        #expect(try set("terminal.font-family", .list([]), in: text) == "version: 1\nterminal:\n  font-family: []\n")
        #expect(try set("terminal.padding-x", .pair(8, 4), in: text) == "version: 1\nterminal:\n  padding-x: \"8,4\"\n")
        #expect(try set("keys.palette:docker", .text("cmd+shift+k"), in: text) == "version: 1\nkeys:\n  \"palette:docker\": cmd+shift+k\n")
        #expect(try set("keys.toggle_quick_terminal", .text("ctrl+`"), in: text) == "version: 1\nkeys:\n  toggle_quick_terminal: ctrl+`\n")
    }

    @Test
    func replaces_a_value_of_many_lines() throws {
        #expect(try set("terminal.dark-theme", .text("b"), in: "terminal:\n  dark-theme: >-\n    one\n    two\n\n  font-size: 14\n")
            == "terminal:\n  dark-theme: b\n\n  font-size: 14\n")
        #expect(try set("terminal.dark-theme", .text("b"), in: "terminal:\n  dark-theme: one\n    two\n  font-size: 14\n")
            == "terminal:\n  dark-theme: b\n  font-size: 14\n")
        #expect(try set(
            "terminal.font-family",
            .list(["C"]),
            in: "terminal:\n  font-family: [\n    A, # ]\n    \"B]\"\n  ] # all\n  font-size: 14\n"
        )
            == "terminal:\n  # ]\n  font-family: C # all\n  font-size: 14\n")
    }

    /// The comments in the old value go above the key.
    @Test
    func a_comment_in_the_old_value_stays() throws {
        for (old, value, new) in [
            ("  font-size:\n    14 # big\n", SettingsValue.number(15), "  # big\n  font-size: 15\n"),
            ("  font-size:\n    a: 1 # c1\n    # c2\n    b: 2\n", .number(15), "  # c1\n  # c2\n  font-size: 15\n"),
        ] {
            #expect(try set("terminal.font-size", value, in: "terminal:\n" + old) == "terminal:\n" + new)
        }
        for old in ["one\n    two # why", ">- # why\n    one # text", "&t # why\n    one"] {
            let result = try? set("terminal.dark-theme", .text("b"), in: "terminal:\n  dark-theme: \(old)\n")
            #expect(result == nil || result == "terminal:\n  # why\n  dark-theme: b\n", "\(old)")
        }
        #expect(try set(
            "terminal.font-family", .list(["A", "C"]),
            in: "terminal:\r\n  font-family: [\r\n    \"A # no\", # latin\r\n    B  # korean\r\n  ]\r\n"
        ) == "terminal:\r\n  # latin\r\n  # korean\r\n  font-family: [A, C]\r\n")
        // There is no line of its own for a comment in braces.
        #expect(throws: SettingsFileError.notEditable(path: "keys.global")) {
            try set("keys.global", .list([]), in: "keys: { global: [ new_tab, # mine\n  close_tab ] }\n")
        }
    }

    // MARK: - Remove

    @Test
    func removes_the_lines_of_a_key() throws {
        #expect(try set("terminal.font-size", nil, in: Self.file)
            == Self.file.replacingOccurrences(of: "    font-size: 14   # for the big screen\n", with: ""))
        #expect(try set("keys.global", nil, in: "keys:\n  global:\n    - new_tab\n  split_right: none\n") == "keys:\n  split_right: none\n")
        #expect(try set("keys.global", nil, in: "keys:\n  global: []\n") == "keys:\n")
        #expect(try set("keys.global", nil, in: "keys:\n  new_tab: none\n") == "keys:\n  new_tab: none\n")
        #expect(try set("keys.global", nil, in: "").isEmpty)
        let flow = "terminal: { font-size: 14, dark-theme: a, padding-x: 8 }\n"
        #expect(try set("terminal.font-size", nil, in: flow) == "terminal: { dark-theme: a, padding-x: 8 }\n")
        #expect(try set("terminal.padding-x", nil, in: flow) == "terminal: { font-size: 14, dark-theme: a }\n")
        #expect(try set("keys.global", nil, in: "keys: {global: [new_tab]}\n") == "keys: {}\n")
    }

    @Test
    func a_key_with_no_value_gets_one() throws {
        #expect(try set("terminal.font-size", .number(14), in: "terminal:\n  font-size: # later\n  dark-theme: a\n")
            == "terminal:\n  font-size: 14 # later\n  dark-theme: a\n")
    }

    // MARK: - A list

    @Test
    func a_list_keeps_the_comments_of_the_items_that_stay() throws {
        #expect(try set("keys.global", .list(["palette:docker", "new_tab"]), in: Self.file)
            == Self.file.replacingOccurrences(of: "    - split_right   # one\n", with: "")
            .replacingOccurrences(of: "    - \"palette:docker\"\n", with: "    - \"palette:docker\"\n    - new_tab\n"))
    }

    @Test
    func a_list_at_the_column_of_its_key() throws {
        let text = "keys:\n  global:\n  - split_right\n  - new_tab"
        #expect(try set("keys.global", .list(["new_tab", "close_tab"]), in: text) == "keys:\n  global:\n  - new_tab\n  - close_tab\n")
        #expect(try set("keys.global", .list([]), in: text) == "keys:\n  global: []\n")
    }

    @Test
    func a_list_of_one_font_stays_a_list() throws {
        let text = "terminal:\n  font-family:\n    - Menlo # code\n    - Monaco\n"
        #expect(try set("terminal.font-family", .list(["Menlo"]), in: text) == "terminal:\n  font-family:\n    - Menlo # code\n")
        #expect(try set("terminal.font-family", .list(["Courier"]), in: text) == "terminal:\n  font-family:\n    - Courier\n")
    }

    // MARK: - A new key

    /// The file name of an extension can have any character.
    @Test
    func a_name_of_an_extension_gets_quotes() throws {
        for name in ["palette:docker #2", "palette:Search: web", "palette:a,b", "palette:it's \"x\"", "palette:한글"] {
            for text in ["keys:\n  new_tab: none\n", "keys: { new_tab: none }\n"] {
                let key = try #require(SettingsKey.named("keys", name))
                let result = try SettingsFileEditor.setting(.text("cmd+y"), for: key, in: text)
                #expect(try SettingsFileContents(parsing: result).says(.text("cmd+y"), for: key), "\(name)")
                #expect(try SettingsFileEditor.setting(nil, for: key, in: result) == text)
            }
        }
    }

    @Test
    func a_new_key_goes_after_the_last_key_of_its_group() throws {
        #expect(try set("terminal.padding-x", .integer(8), in: Self.file)
            == Self.file.replacingOccurrences(of: "# quoted\n", with: "# quoted\n    padding-x: 8\n"))
        #expect(try set("keys.new_tab", .text("cmd+y"), in: Self.file)
            == Self.file.replacingOccurrences(of: "docker\"\n", with: "docker\"\n  new_tab: cmd+y\n"))
    }

    @Test
    func a_new_group_goes_after_the_last_one() throws {
        #expect(try set("general.auto-tile", .bool(true), in: "terminal:\n  font-size: 14") ==
            "terminal:\n  font-size: 14\ngeneral:\n  auto-tile: true\n")
        #expect(try set("general.auto-tile", .bool(true), in: "# only this\n") == "# only this\ngeneral:\n  auto-tile: true\n")
        #expect(try set("general.auto-tile", .bool(true), in: "") == "general:\n  auto-tile: true\n")
    }

    @Test
    func an_empty_group_gets_its_first_key() throws {
        #expect(try set("general.auto-tile", .bool(true), in: "general: # mine\nterminal:\n  font-size: 14\n")
            == "general: # mine\n  auto-tile: true\nterminal:\n  font-size: 14\n")
        #expect(try set("general.auto-tile", .bool(true), in: "general: {}\n") == "general: { auto-tile: true }\n")
    }

    @Test
    func a_group_in_braces() throws {
        let text = "terminal: { font-size: 14, dark-theme: a b } # short\n"
        #expect(try set("terminal.font-size", .number(15), in: text) == "terminal: { font-size: 15, dark-theme: a b } # short\n")
        #expect(try set("terminal.padding-x", .integer(8), in: text) ==
            "terminal: { font-size: 14, dark-theme: a b, padding-x: 8 } # short\n")
        #expect(try set("terminal.dark-theme", .text("a, b"), in: text) == "terminal: { font-size: 14, dark-theme: \"a, b\" } # short\n")
    }

    // MARK: - The text around it

    @Test
    func keeps_the_line_breaks_the_byte_order_mark_and_the_document_marks() throws {
        #expect(try set("terminal.padding-x", .integer(8), in: "terminal:\r\n  font-size: 14 # a\r\n")
            == "terminal:\r\n  font-size: 14 # a\r\n  padding-x: 8\r\n")
        #expect(try set("terminal.font-size", .number(15), in: "\u{FEFF}terminal:\n  font-size: 14\n") ==
            "\u{FEFF}terminal:\n  font-size: 15\n")
        #expect(try set("general.auto-tile", .bool(true), in: "---\nterminal:\n  font-size: 14\n...\n")
            == "---\nterminal:\n  font-size: 14\ngeneral:\n  auto-tile: true\n...\n")
    }

    @Test
    func text_that_is_not_ascii_before_a_value() throws {
        #expect(try set("terminal.font-size", .number(15), in: "terminal: { dark-theme: 한글🙂é, font-size: 14 }\n")
            == "terminal: { dark-theme: 한글🙂é, font-size: 15 }\n")
    }

    /// A form that the editor does not change safely gives an error and no
    /// text.
    @Test
    func refuses_what_it_cannot_change_safely() {
        for text in [
            "base: &a\n  font-size: 14\nterminal: *a\n",
            "general: 5\n",
            "? terminal\n: font-size: 14\n",
        ] {
            #expect(throws: SettingsFileError.self, "\(text)") { try set("terminal.font-size", .number(15), in: text)
                try set("general.auto-tile", .bool(true), in: text)
            }
        }
        // The other value is the same anchor, so it would change too.
        #expect(throws: SettingsFileError.notEditable(path: "terminal.dark-theme")) {
            try set("terminal.dark-theme", .text("b"), in: "terminal:\n  dark-theme: &t a\n  light-theme: *t\n")
        }
    }

    /// Each key in each of these forms: the result says the new value, and
    /// each comment and each other line of the user stays.
    @Test
    func each_key_in_each_form_keeps_every_comment() throws {
        let forms = [
            Self.file,
            "",
            "# a\n\n",
            "version: 1 # v",
            "general: # g\n\nterminal: # t\n  # inside\n\nkeys:\n  # k\n",
            "keys: { split_right: cmd+d } # flow\n",
            "terminal:\n  font-family: # list\n    - A # a\n    # b1\n    - B\n\n  # tail\n  font-size: 1\n",
            "  terminal:\n    font-size: 14 # deep\n",
        ]
        let new: [String: SettingsValue] = [
            "terminal.font-family": .list(["B", "Z", "A"]),
            "keys.global": .list(["new_tab", "palette:docker", "split_right"]),
            "terminal.cursor-shape": .text("bar"),
            "terminal.cursor-blink": .bool(true),
        ]
        for text in forms {
            for key in try SettingsKey.all + [#require(SettingsKey.named("keys", "split_right"))] {
                let value = new[key.path] ?? (key.defaultValue == .text("") ? .text("Menlo") : key.defaultValue)
                let result = try SettingsFileEditor.setting(value, for: key, in: text)
                #expect(try SettingsFileContents(parsing: result).says(value, for: key), "\(key.path) in \(text)")
                for line in text.split(separator: "\n") {
                    guard let mark = line.firstIndex(of: "#") else { continue }
                    #expect(result.contains(line[mark...]), "\(key.path) lost \(line)")
                }
            }
        }
    }
}
