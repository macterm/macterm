import Foundation
@testable import Macterm
import Testing

/// When the sheet about the move of the Ghostty config shows, and its words.
@MainActor
struct GhosttyMoveSheetTests {
    private let url = TestRunFolder.url
        .appendingPathComponent("ghostty-move-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("ghostty-move.json")

    private func shown(_ change: (inout GhosttyMoveRecord) -> Void) throws -> GhosttyMoveRecord? {
        var record = GhosttyMoveRecord()
        change(&record)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try record.write(to: url)
        return present()
    }

    private func present() -> GhosttyMoveRecord? {
        let window = WindowState()
        TestModel.appState().presentGhosttyMoveIfNeeded(in: window, record: url)
        return window.ghosttyMove
    }

    @Test
    func a_move_that_copied_shows_until_it_is_seen() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let record = try shown {
            $0.outcome = .done
            $0.copied = ["terminal.font-size"]
        }
        #expect(record != nil)
        #expect(present() != nil, "a quit before the user closed it")
        GhosttyMoveRecord.markSeen(at: url)
        #expect(present() == nil)
        #expect(GhosttyMoveRecord.read(from: url)?.copied == ["terminal.font-size"])
    }

    @Test
    func a_user_with_no_ghostty_config_sees_nothing() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(try shown { $0.outcome = .done } == nil)
        #expect(try shown { $0.outcome = .settingsFromElsewhere } == nil)
    }

    @Test
    func no_record_shows_nothing() {
        #expect(present() == nil)
    }

    @Test
    func a_move_that_waits_shows_nothing() throws {
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        #expect(try shown { $0.foundConfig = true } == nil)
    }

    private func reason(_ line: String, _ reason: GhosttyMoveItem.Reason) throws -> String {
        try GhosttyMoveText.reason(of: GhosttyMoveItem(#require(GhosttyMoveLine.parse(line, file: "/c").first), reason: reason))
    }

    @Test
    func a_reason_names_the_setting_and_its_range() throws {
        #expect(try reason("font-size = 300", .nearest(used: "128")) == "“Font size” can be 4 to 128. Macterm uses 128.")
        #expect(try reason("window-padding-x = 99", .nearest(used: "40")) == "“Horizontal padding” can be 0 to 40. Macterm uses 40.")
        #expect(try reason("adjust-cell-height = 3", .nearest(used: "100%")) == "“Line height” can be 80% to 200%. Macterm uses 100%.")
        #expect(try reason("mouse-scroll-multiplier = 50", .nearest(used: "")).contains("0.1 to 10"))
    }

    /// `nearest` is in the list of a build that had a setting for the dim.
    @Test(arguments: [GhosttyMoveItem.Reason.noSetting, .nearest(used: "0.7")])
    func a_split_opacity_says_that_macterm_always_dims(reason why: GhosttyMoveItem.Reason) throws {
        #expect(try reason("unfocused-split-opacity = 1", why) == "Macterm always dims unfocused splits, by its own amount.")
    }

    /// `onlyPart` is in the list of a build that had settings for the bell.
    @Test(arguments: [GhosttyMoveItem.Reason.noSetting, .onlyPart])
    func a_bell_line_says_what_a_bell_does(reason why: GhosttyMoveItem.Reason) throws {
        #expect(try reason("bell-features = audio", why) == "A bell always shows in the Dock and never plays a sound in Macterm.")
    }

    @Test
    func a_shortcut_says_that_it_does_not_work() throws {
        let stopped = "This shortcut does not work now."
        #expect(try reason("keybind = ctrl+shift+g=text:git status", .noSetting) == stopped)
        #expect(try reason("keybind = ctrl+g=unbind", .noSetting) != stopped)
        #expect(try reason("keybind = clear", .noSetting) != stopped)
        #expect(try reason("keybind = super+c=copy_to_clipboard", .noSetting) != stopped, "it still works")
        #expect(try reason("title = a", .noSetting) != stopped)
    }

    /// An item can look the same as before, as a color for dark mode only.
    @Test
    func the_summary_does_not_say_that_each_item_changed() {
        var record = GhosttyMoveRecord()
        record.outcome = .done
        record.items = [GhosttyMoveItem(file: "/c", reason: .darkModeOnly)]
        for copied in [[], ["terminal.dark-theme"]] {
            record.copied = copied
            #expect(GhosttyMoveText.summary(of: record).contains("or only in part, so some can work differently now"))
        }
    }

    @Test
    func the_sheet_names_the_themes_with_the_users_colors() {
        func text(_ light: String?, _ dark: String?) -> String? {
            var record = GhosttyMoveRecord()
            record.colorThemes = .init(light: light, dark: dark)
            return GhosttyMoveText.colorThemes(of: record)
        }
        #expect(GhosttyMoveText.colorThemes(of: GhosttyMoveRecord()) == nil)
        #expect(text(nil, nil) == nil)
        #expect(text("A", "A") == "Your colors are in a new theme: “A”.")
        #expect(text("A", "B") == "Your colors are in two new themes: “A” for light mode and “B” for dark mode.")
        #expect(text(nil, "B") == "Your colors are in a new theme: “B” for dark mode.")
    }

    /// The value of a line that can hold a secret is not in the list, and
    /// the row does not invent one.
    @Test
    func a_row_has_the_key_with_no_hidden_value() {
        let lines = GhosttyMoveLine.parse("env = TOKEN=abc\nmystery abc\n", file: "/c")
        let rows = lines.map { GhosttyMoveText.title(of: GhosttyMoveItem($0, reason: .noSetting)) }
        #expect(rows.first == "env = TOKEN")
        #expect(rows.allSatisfy { $0?.contains("abc") == false })
        #expect(GhosttyMoveText.title(of: GhosttyMoveItem(file: "/c", reason: .fileNotRead)) == nil)
    }
}
