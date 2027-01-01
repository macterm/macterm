import AppKit
@testable import Macterm
import Testing

@MainActor
struct WindowCycleShortcutTests {
    private func event(_ text: String, code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code
        ))
    }

    private func entry(enabled: Bool, _ parameters: [Int]) -> [String: Any] {
        ["enabled": enabled, "value": ["type": "standard", "parameters": parameters]]
    }

    @Test
    func with_no_entry_it_is_the_key_of_command_backtick_in_each_layout() throws {
        let shortcut = try #require(WindowCycleShortcut.parse(nil))
        #expect(try shortcut.matches(event("`", code: 50, .command)))
        #expect(try shortcut.matches(event("<", code: 50, .command)))
        #expect(try shortcut.matches(event("~", code: 50, [.command, .shift])))
        #expect(try !shortcut.matches(event("w", code: 13, .command)))
        #expect(try !shortcut.matches(event("`", code: 50, [])))
        #expect(try !shortcut.matches(event("`", code: 50, [.command, .control])))
    }

    @Test
    func an_entry_is_the_choice_of_the_user() throws {
        #expect(WindowCycleShortcut.parse(entry(enabled: false, [96, 50, 1_048_576])) == nil)
        #expect(WindowCycleShortcut.parse(entry(enabled: true, [96, 50, 1_048_576])) == .standard)
        let tab = try #require(WindowCycleShortcut.parse(entry(enabled: true, [65535, 48, 262_144])))
        #expect(try tab.matches(event("\t", code: 48, .control)))
        #expect(try !tab.matches(event("`", code: 50, .command)))
    }
}
