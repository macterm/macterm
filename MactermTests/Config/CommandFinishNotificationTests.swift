import Foundation
import GhosttyKit
@testable import Macterm
import Testing

@MainActor
struct CommandFinishNotificationTests {
    /// The keys of a real, finalized config that loads Macterm's defaults
    /// and then `userConfig`.
    private func load(_ userConfig: String = "", macterm: Bool = true) throws -> CommandFinishNotification {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-command-finish-\(UUID().uuidString).conf")
        let text = (macterm ? MactermConfig.defaultsBody : "") + userConfig + "\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        ghostty_config_load_file(config, file.path)
        ghostty_config_finalize(config)
        return CommandFinishNotification(config: config)
    }

    /// A new instance stands in when no config has loaded.
    @Test
    func a_new_instance_has_ghosttys_defaults() throws {
        #expect(try load(macterm: false) == CommandFinishNotification())
    }

    @Test
    func macterms_defaults_notify_with_no_bell_for_an_unfocused_pane_after_5_seconds() throws {
        let keys = try load()
        #expect(keys.condition == .unfocused)
        #expect(keys.action == .notify)
        #expect(keys.after == .seconds(5))
    }

    @Test(arguments: ["never", "unfocused", "always"])
    func the_users_condition_wins(value: String) throws {
        #expect(try load("notify-on-command-finish = \(value)").condition.rawValue == value)
    }

    /// The flags of a line start from ghostty's defaults, not from Macterm's line.
    @Test
    func the_users_action_replaces_macterms() throws {
        #expect(try load("notify-on-command-finish-action = bell").action == .bell)
        #expect(try load("notify-on-command-finish-action = notify").action == [.bell, .notify])
        #expect(try load("notify-on-command-finish-action = no-bell").action.isEmpty)
    }

    @Test
    func the_users_time_reads_as_a_duration() throws {
        #expect(try load("notify-on-command-finish-after = 1m30s").after == .seconds(90))
        #expect(try load("notify-on-command-finish-after = 250ms").after == .milliseconds(250))
        #expect(try load("notify-on-command-finish-after = 0").after == .zero)
    }

    @Test
    func never_does_nothing() {
        let keys = CommandFinishNotification(condition: .never, action: [.bell, .notify], after: .zero)
        #expect(keys.actions(duration: .seconds(60), isFocused: false).isEmpty)
        #expect(keys.actions(duration: .seconds(60), isFocused: true).isEmpty)
    }

    @Test
    func unfocused_does_nothing_in_the_focused_pane() {
        let keys = CommandFinishNotification(condition: .unfocused, action: .notify, after: .seconds(5))
        #expect(keys.actions(duration: .seconds(60), isFocused: false) == .notify)
        #expect(keys.actions(duration: .seconds(60), isFocused: true).isEmpty)
    }

    @Test
    func always_includes_the_focused_pane() {
        let keys = CommandFinishNotification(condition: .always, action: [.bell, .notify], after: .seconds(5))
        #expect(keys.actions(duration: .seconds(60), isFocused: true) == [.bell, .notify])
    }

    @Test
    func a_command_counts_from_the_set_time_on() {
        let keys = CommandFinishNotification(condition: .always, action: .notify, after: .seconds(5))
        #expect(keys.actions(duration: .seconds(4.9), isFocused: false).isEmpty)
        #expect(keys.actions(duration: .seconds(5), isFocused: false) == .notify)
    }
}
