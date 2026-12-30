import Foundation
@testable import Macterm
import Testing
import Yams

/// The keys of `settings.yaml` (design 022, "Every Macterm preference").
@MainActor
struct SettingsKeyTests {
    private func read(_ path: String, _ yaml: String) throws -> SettingsKey.Reading {
        let parts = path.split(separator: ".", maxSplits: 1).map(String.init)
        let key = try #require(SettingsKey.named(parts[0], parts[1]))
        let node = try Yams.compose(yaml: yaml)
        return try key.read(#require(node))
    }

    // MARK: - The schema

    private func schema() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("assets/settings.schema.json")
        return try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func properties(_ object: Any?) -> [String: [String: Any]] {
        (object as? [String: Any])?["properties"] as? [String: [String: Any]] ?? [:]
    }

    @Test
    func the_schema_has_the_same_keys() throws {
        let schema = try schema()
        #expect(schema["$id"] as? String == SettingsFileStore.schemaModeline.components(separatedBy: "$schema=").last)
        let groups = properties(schema)
        #expect(Set(groups.keys) == SettingsKey.groups.union(["version"]))
        for group in SettingsKey.groups {
            var expected = Set(SettingsKey.all.filter { $0.group == group }.map(\.name))
            if group == SettingsKey.bindingsGroup { expected.formUnion(HotkeyAction.allCases.map(\.rawValue)) }
            #expect(Set(properties(groups[group]).keys) == expected)
        }
        let keybind = (schema["$defs"] as? [String: [String: Any]])?["keybind"]?["anyOf"] as? [[String: Any]]
        #expect(keybind?.first?["enum"] as? [String] == HotkeyAction.allCases.map(\.rawValue))
    }

    @Test
    func the_schema_has_the_same_values_limits_and_defaults() throws {
        let schema = try schema()
        let definitions = try #require(schema["$defs"] as? [String: [String: Any]])
        for key in SettingsKey.all {
            var entry = try #require(properties(properties(schema)[key.group])[key.name])
            if let name = (entry["$ref"] as? String)?.split(separator: "/").last {
                entry.merge(definitions[String(name)] ?? [:]) { own, _ in own }
            }
            let options = entry["oneOf"] as? [[String: Any]] ?? []
            let limited = options.first { $0["minimum"] != nil } ?? entry
            let minimum = (limited["minimum"] as? NSNumber)?.doubleValue
            let maximum = (limited["maximum"] as? NSNumber)?.doubleValue
            switch key.kind {
            case .bool: #expect(entry["type"] as? String == "boolean", "\(key.path)")
            case let .choice(words): #expect(entry["enum"] as? [String] == words, "\(key.path)")
            case let .integer(range, word):
                #expect(minimum == Double(range.lowerBound) && maximum == Double(range.upperBound), "\(key.path)")
                #expect(options.compactMap { $0["const"] as? String }.first == word, "\(key.path)")
            case let .padding(range):
                #expect(minimum == Double(range.lowerBound) && maximum == Double(range.upperBound), "\(key.path)")
            case let .number(range):
                #expect(minimum == range.lowerBound && maximum == range.upperBound, "\(key.path)")
            case .theme,
                 .font: #expect(entry["pattern"] != nil, "\(key.path)")
            case .names: #expect(options.count == 2, "\(key.path)")
            case let .words(words):
                #expect((entry["items"] as? [String: Any])?["enum"] as? [String] == words, "\(key.path)")
            case .list,
                 .bindings: #expect(entry["type"] as? String == "array", "\(key.path)")
            case .chord: Issue.record("a chord is not in the list of keys")
            }
            // "Not set" is no default: the schema then has none.
            if key.path.hasPrefix("terminal.cursor-") {
                #expect(entry["default"] == nil, "\(key.path)")
                continue
            }
            let isSame = switch key.defaultValue {
            case let .bool(value): entry["default"] as? Bool == value
            case let .integer(value): (entry["default"] as? NSNumber)?.intValue == value
            case let .number(value): (entry["default"] as? NSNumber)?.doubleValue == value
            case let .text(value): entry["default"] as? String == value
            case let .list(value): entry["default"] as? [String] == value
            case .pair: false
            }
            #expect(isSame, "\(key.path)")
        }
    }

    // MARK: - The preferences

    /// A new case of a preference needs a word in the file.
    @Test
    func each_choice_has_a_word() throws {
        let counts = [
            "general.sidebar-icon-size": SidebarIconSize.allCases.count,
            "general.sidebar-peek-style": SidebarPeekStyle.allCases.count,
            "general.scratch-tab-lifetime": ScratchTabLifetime.allCases.count,
            "general.confirm-close": ConfirmCloseSurface.allCases.count,
            "general.open-text-files": TextFilePlacement.allCases.count,
            "general.copy-mode-keys": CopyModeKeymap.allCases.count,
            "appearance.glass-style": WindowGlassStyle.allCases.count,
            "appearance.app-icon": AppIconTheme.allCases.count,
            "appearance.tab-switcher": TabSwitcherVisibility.allCases.count,
            "appearance.tab-switcher-position": TabSwitcherPosition.allCases.count,
            // Less the case that is "not set".
            "terminal.cursor-shape": CursorShape.allCases.count - 1,
            "terminal.option-as-alt": OptionAsAlt.allCases.count,
            "terminal.new-tab-folder": WorkingFolder.allCases.count,
            "terminal.new-split-folder": WorkingFolder.allCases.count,
            "quick-terminal.size-mode": QuickTerminalAdjustMode.allCases.count,
            "quick-terminal.position-mode": QuickTerminalAdjustMode.allCases.count,
        ]
        for (path, count) in counts {
            let key = try #require(SettingsKey.all.first { $0.path == path })
            guard case let .choice(words) = key.kind else {
                Issue.record("\(path) has no words")
                continue
            }
            #expect(words.count == count, "\(path)")
        }
    }

    @Test
    func each_default_is_a_good_value() {
        for key in SettingsKey.all where ![.list([]), .text("")].contains(key.defaultValue) {
            #expect(key.checked(key.defaultValue) == SettingsKey.Reading(value: key.defaultValue), "\(key.path)")
        }
    }

    /// These are of one Mac, or a synced file must not weaken them (design
    /// 022, "Safety").
    @Test
    func the_protections_are_not_in_the_file() {
        #expect(SettingsKey.all.filter { $0.group == "passwords" }.map(\.name) == ["offer-to-save"])
        for word in ["auth", "touch", "consent", "host", "roaming", "channel", "update", "language", "command", "shell"] {
            #expect(!SettingsKey.all.contains { $0.path.contains(word) }, "\(word)")
        }
    }

    @Test
    func each_default_keybind_is_a_good_chord() throws {
        for action in HotkeyAction.allCases {
            let key = try #require(SettingsKey.named("keys", action.rawValue))
            #expect(key.checked(.text(action.defaultShortcut)).value != nil, "\(action.rawValue)")
        }
    }

    // MARK: - Values

    @Test
    func reads_each_kind() throws {
        #expect(try read("general.auto-tile", "yes").value == .bool(true))
        #expect(try read("general.scratch-tab-lifetime", "off").value == .text("off"))
        #expect(try read("appearance.blur", "40").value == .integer(40))
        #expect(try read("appearance.blur", "40.0").value == .integer(40))
        #expect(try read("appearance.recent-tab-count", "all").value == .text("all"))
        #expect(try read("appearance.window-opacity", "1").value == .number(1))
        #expect(try read("terminal.font-family", "Menlo").value == .list(["Menlo"]))
        #expect(try read("terminal.font-family", "[Menlo, Apple SD Gothic Neo]").value == .list(["Menlo", "Apple SD Gothic Neo"]))
        #expect(try read("terminal.padding-x", "8").value == .integer(8))
        #expect(try read("terminal.padding-x", "\"8, 4\"").value == .pair(8, 4))
        #expect(try read("terminal.padding-x", "\"8,8\"").value == .integer(8))
        #expect(try read("terminal.bell", "[sound, attention]").value == .list(["sound", "attention"]))
        #expect(try read("terminal.bell", "[]").value == .list([]))
        #expect(try read("terminal.cursor-blink", "false").value == .bool(false))
        #expect(try read("keys.split_right", "cmd+d").value == .text("cmd+d"))
        #expect(try read("keys.palette:docker", "none").value == .text("none"))
    }

    @Test
    func a_value_out_of_range_is_the_nearest_limit() throws {
        #expect(try read("terminal.font-size", "500") == .init(value: .number(128), problems: [.outOfRange(used: .number(128))]))
        #expect(try read("appearance.window-opacity", "-1") == .init(value: .number(0), problems: [.outOfRange(used: .number(0))]))
        #expect(try read("appearance.recent-tab-count", "1e30").value == .integer(12))
        #expect(try read("terminal.padding-y", "\"50,4\"") == .init(value: .pair(40, 4), problems: [.outOfRange(used: .pair(40, 4))]))
    }

    @Test
    func a_wrong_value_has_no_value() throws {
        for (path, yaml) in [
            ("general.auto-tile", "1"), ("general.auto-tile", "[true]"), ("general.confirm-close", "sometimes"),
            ("appearance.blur", "4.5"), ("appearance.blur", "nan"), ("terminal.font-size", "large"), ("terminal.font-size", "~"),
            ("terminal.font-size", ".inf"), ("terminal.padding-x", "\"1,2,3\""), ("terminal.padding-x", "\"1,\""),
            ("terminal.font-family", "[Menlo, [a]]"), ("terminal.font-family", "{a: b}"), ("keys.split_right", "cmd+hyper"),
            ("keys.split_right", "d"), ("terminal.font-family-bold", "[Menlo]"),
            ("terminal.bell", "[attention, flash]"), ("terminal.cursor-shape", "default"),
        ] {
            #expect(try read(path, yaml) == .init(value: nil, problems: [.wrongValue]), "\(path): \(yaml)")
        }
    }

    /// These names go in the config of libghostty (design 022, "Safety").
    @Test
    func a_name_cannot_add_a_config_line_or_be_a_path() throws {
        for yaml in [#""a\ncommand = x""#, #""a\rb""#, #""a\u2028b""#, #""a\0b""#, #"'a"b'"#, #""""#] {
            #expect(try read("terminal.dark-theme", yaml).value == nil, "\(yaml)")
            #expect(try read("terminal.font-family", "[Menlo, \(yaml)]").value == nil, "\(yaml)")
        }
        for yaml in ["/tmp/theme", "../theme", "'light:a,dark:b'"] {
            #expect(try read("terminal.dark-theme", yaml).value == nil, "\(yaml)")
        }
    }

    @Test
    func an_unknown_name_in_a_list_of_keybinds_stays() throws {
        let reading = try read("keys.global", "[split_right, fly_away, 'palette:docker']")
        #expect(reading == .init(value: .list(["split_right", "fly_away", "palette:docker"]), problems: [.unknownName("fly_away")]))
    }
}
