import AppKit
@testable import Macterm
import Testing

@MainActor
struct EditMenuInvocationTests {
    private func keyDown(_ key: String, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 8
        ))
    }

    /// A chord with ⌘, ⌃ or ⌥ goes back to ghostty. A click, or Return in
    /// the open menu, runs the action.
    @Test
    func only_a_chord_with_a_modifier_goes_back_to_ghostty() throws {
        for flags: NSEvent.ModifierFlags in [.command, .control, .option, [.command, .shift]] {
            #expect(try EditMenuInvocation.chord(keyDown("c", flags)) != nil, "\(flags)")
        }
        #expect(try EditMenuInvocation.chord(keyDown("\r", [])) == nil)
        #expect(try EditMenuInvocation.chord(keyDown("c", .shift)) == nil)
        #expect(EditMenuInvocation.chord(nil) == nil)
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0
        ))
        #expect(EditMenuInvocation.chord(click) == nil)
    }
}
