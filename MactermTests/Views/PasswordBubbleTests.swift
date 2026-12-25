import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The bubble's real view in a window that never comes to the screen
/// (issue 1194). `PasswordPromptMonitorStateTests` has the terminal's side
/// of the same keys.
@MainActor
struct PasswordBubbleTests {
    enum Bubble: CaseIterable {
        case autofill
        case rejected
        case save
        case problem

        var content: PasswordBubble.Content {
            let entry = PasswordEntryID(command: "/usr/bin/ssh prod", prompt: "ethan@prod's password:")
            return switch self {
            case .autofill: .autofill(entry, busy: false)
            case .rejected: .rejected(entry)
            case .save: .save(entry, isUpdate: false, problem: nil)
            case .problem: .save(entry, isUpdate: true, problem: "The keychain is locked.")
            }
        }
    }

    @MainActor
    private final class Host {
        var pressed: [String] = []
        let window: NSWindow

        init(_ content: PasswordBubble.Content) {
            let model = PasswordBubbleModel()
            model.content = content
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
                styleMask: [.titled], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            model.actions = PasswordBubble.Actions(
                primary: { [weak self] in self?.pressed.append("primary") },
                autofill: { [weak self] in self?.pressed.append("autofill") },
                dismiss: { [weak self] in self?.pressed.append("dismiss") },
                removeSaved: { [weak self] in self?.pressed.append("removeSaved") }
            )
            window.contentView = NSHostingView(rootView: PasswordBubbleView(model: model))
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }

        func press(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = []) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
            )!
            _ = window.performKeyEquivalent(with: event)
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// ⌃C has the character of the keypad's Enter, U+0003, which a default
    /// button also answers.
    @Test(arguments: Bubble.allCases)
    func control_c_presses_no_button(_ bubble: Bubble) {
        let host = Host(bubble.content)
        host.press("\u{3}", keyCode: 8, modifiers: .control)
        #expect(host.pressed.isEmpty)
    }

    /// Return and Escape reach the bubble from the terminal only.
    @Test(arguments: Bubble.allCases)
    func the_view_answers_no_return_and_no_escape(_ bubble: Bubble) {
        let host = Host(bubble.content)
        host.press("\r", keyCode: 36)
        host.press("\u{3}", keyCode: 76, modifiers: .numericPad)
        host.press("\u{1b}", keyCode: 53)
        #expect(host.pressed.isEmpty)
    }
}
