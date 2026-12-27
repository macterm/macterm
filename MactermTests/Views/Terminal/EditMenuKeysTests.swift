import AppKit
import Foundation
import GhosttyKit
@testable import Macterm
import Testing

/// The keys of the Edit menu's Copy and Paste follow the view that gets the
/// action. The test builds its own menu, as SwiftUI's Edit menu holds the
/// items, and opens no menu.
@MainActor
struct EditMenuKeysTests {
    private func config(_ lines: String) throws -> ghostty_config_t {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-edit-menu-keys-\(UUID().uuidString).conf")
        try lines.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let config = try #require(ghostty_config_new())
        ghostty_config_load_file(config, file.path)
        ghostty_config_finalize(config)
        return config
    }

    /// A main menu with an Edit menu as SwiftUI builds it: ⌘C and ⌘V, and
    /// another item that the sync must not touch.
    private func mainMenu() -> (NSMenu, copy: NSMenuItem, paste: NSMenuItem, other: NSMenuItem) {
        let edit = NSMenu(title: "Edit")
        let copy = edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let paste = edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let other = edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let main = NSMenu()
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        return (main, copy, paste, other)
    }

    private func key(_ item: NSMenuItem) -> String {
        "\(item.keyEquivalentModifierMask == .command ? "⌘" : "\(item.keyEquivalentModifierMask.rawValue)+")\(item.keyEquivalent)"
    }

    private let terminal = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "edit-menu-keys-test")
    private let text = NSTextView()

    /// UI review 1190: after a terminal with ⌘C unbound, a Markdown pane (a
    /// text view) gets ⌘C back.
    @Test
    func a_text_view_gets_the_standard_keys_back_after_an_unbound_terminal() throws {
        let config = try config("keybind = super+c=unbind\n")
        defer { ghostty_config_free(config) }
        let (menu, copy, paste, other) = mainMenu()

        EditMenuKeys.apply(to: menu, config: config) { _ in terminal }
        #expect(copy.keyEquivalent.isEmpty)
        #expect(key(paste) == "⌘v")

        EditMenuKeys.apply(to: menu, config: config) { _ in text }
        #expect(key(copy) == "⌘c")
        #expect(key(paste) == "⌘v")
        #expect(key(other) == "⌘a")
    }

    /// A terminal shows ghostty's key of each action, from the config that
    /// the sync gets, so a reload changes it.
    @Test
    func a_terminal_shows_the_keys_of_the_loaded_config() throws {
        let (menu, copy, paste, _) = mainMenu()
        let moved = try config("keybind = super+c=unbind\nkeybind = super+shift+c=copy_to_clipboard\n")
        defer { ghostty_config_free(moved) }
        EditMenuKeys.apply(to: menu, config: moved) { _ in terminal }
        #expect(copy.keyEquivalent.lowercased() == "c")
        #expect(copy.keyEquivalentModifierMask == [.command, .shift])

        let defaults = try config("")
        defer { ghostty_config_free(defaults) }
        EditMenuKeys.apply(to: menu, config: defaults) { _ in terminal }
        #expect(key(copy) == "⌘c")
        #expect(key(paste) == "⌘v")
    }

    /// The view that the responder chain of `window` gives for `action`, as
    /// `NSApp.target(forAction:to:from:)` gives it for the key window.
    private func target(_ action: Selector, in window: NSWindow) -> Any? {
        var responder = window.firstResponder
        while let current = responder {
            if current.responds(to: action) { return current }
            responder = current.nextResponder
        }
        return nil
    }

    /// The real views get the actions: the key follows the first responder
    /// of a window from a terminal to a text view and back. The terminal
    /// gets no surface: a surface in the unit-test host starts a real shell.
    @Test
    func the_key_follows_the_first_responder() throws {
        let config = try config("keybind = super+c=unbind\n")
        defer { ghostty_config_free(config) }
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 200),
            styleMask: .borderless, backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        window.contentView = content
        terminal.holdSurfaceCreation()
        terminal.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        text.frame = NSRect(x: 200, y: 0, width: 200, height: 200)
        content.addSubview(terminal)
        content.addSubview(text)
        let (menu, copy, _, _) = mainMenu()

        #expect(terminal.surface == nil)

        try #require(window.makeFirstResponder(terminal))
        EditMenuKeys.apply(to: menu, config: config) { target($0, in: window) }
        #expect(copy.keyEquivalent.isEmpty)

        try #require(window.makeFirstResponder(text))
        EditMenuKeys.apply(to: menu, config: config) { target($0, in: window) }
        #expect(key(copy) == "⌘c")

        try #require(window.makeFirstResponder(terminal))
        EditMenuKeys.apply(to: menu, config: config) { target($0, in: window) }
        #expect(copy.keyEquivalent.isEmpty)
    }

    /// With no view for the action (no key window), the items show AppKit's
    /// keys.
    @Test
    func no_view_gives_the_standard_keys() throws {
        let config = try config("keybind = super+c=unbind\n")
        defer { ghostty_config_free(config) }
        let (menu, copy, _, _) = mainMenu()
        EditMenuKeys.apply(to: menu, config: config) { _ in terminal }
        EditMenuKeys.apply(to: menu, config: config) { _ in nil }
        #expect(key(copy) == "⌘c")
    }
}
