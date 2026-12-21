import AppKit
import Foundation
import GhosttyKit
@testable import Macterm
import Testing

@MainActor
struct GhosttyKeyEquivalentTests {
    /// A finalized config from `lines`, read as the app reads the user's files.
    private func config(_ lines: String) throws -> ghostty_config_t {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-key-equivalent-\(UUID().uuidString).conf")
        try lines.write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let config = try #require(ghostty_config_new())
        ghostty_config_load_file(config, file.path)
        ghostty_config_finalize(config)
        return config
    }

    private func item(for action: String, in lines: String) throws -> NSMenuItem {
        let config = try config(lines)
        defer { ghostty_config_free(config) }
        let item = NSMenuItem(title: action, action: nil, keyEquivalent: "x")
        item.keyEquivalentModifierMask = [.command]
        GhosttyKeyEquivalent.apply(action: action, in: config, to: item)
        return item
    }

    /// ghostty's defaults: ⌘Home and ⌘End.
    @Test
    func the_default_scroll_bindings_show() throws {
        let home = try #require(UnicodeScalar(NSHomeFunctionKey)).description
        let end = try #require(UnicodeScalar(NSEndFunctionKey)).description
        for (action, key) in [("scroll_to_top", home), ("scroll_to_bottom", end)] {
            let item = try item(for: action, in: "")
            #expect(item.keyEquivalent == key, "\(action)")
            #expect(item.keyEquivalentModifierMask == [.command], "\(action)")
        }
    }

    /// ghostty's default ⌘C and ⌘V are performable, so the reverse map gives
    /// the dedicated Copy and Paste keys. The menu trigger gives ⌘C and ⌘V.
    @Test(arguments: [("copy_to_clipboard", "c"), ("paste_from_clipboard", "v")])
    func the_default_copy_and_paste_show_their_keys(action: String, key: String) throws {
        let item = try item(for: action, in: "")
        #expect(item.keyEquivalent == key)
        #expect(item.keyEquivalentModifierMask == [.command])
    }

    /// A performable binding that the user adds shows too.
    @Test
    func a_performable_user_binding_shows() throws {
        let lines = "keybind = super+c=unbind\nkeybind = performable:ctrl+shift+c=copy_to_clipboard\n"
        let item = try item(for: "copy_to_clipboard", in: lines)
        #expect(item.keyEquivalent == "c")
        #expect(item.keyEquivalentModifierMask == [.control, .shift])
    }

    /// With ⌘C unbound, only the dedicated Copy key is left, and a menu
    /// cannot show it.
    @Test
    func only_a_dedicated_key_shows_no_key() throws {
        let item = try item(for: "copy_to_clipboard", in: "keybind = super+c=unbind\n")
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.keyEquivalentModifierMask.isEmpty)
    }

    @Test
    func a_user_binding_shows_with_its_modifiers() throws {
        let item = try item(for: "copy_to_clipboard", in: "keybind = ctrl+shift+c=copy_to_clipboard\n")
        #expect(item.keyEquivalent == "c")
        #expect(item.keyEquivalentModifierMask == [.control, .shift])
    }

    /// A named physical key shows: it types the same thing on every layout.
    @Test
    func a_named_physical_key_shows() throws {
        let up = try #require(UnicodeScalar(NSUpArrowFunctionKey)).description
        let item = try item(for: "scroll_to_top", in: "keybind = alt+arrow_up=scroll_to_top\n")
        #expect(item.keyEquivalent == up)
        #expect(item.keyEquivalentModifierMask == [.option])
    }

    /// A physical key of the writing system types a different character on
    /// each layout, so it shows no key rather than a guess.
    @Test
    func a_physical_key_of_the_writing_system_shows_no_key() throws {
        let config = try config("keybind = alt+bracket_left=scroll_to_top\n")
        defer { ghostty_config_free(config) }
        let action = "scroll_to_top"
        let trigger = ghostty_config_menu_trigger(config, action, UInt(action.utf8.count))
        #expect(trigger.tag == GHOSTTY_TRIGGER_PHYSICAL)
        #expect(trigger.key.physical == GHOSTTY_KEY_BRACKET_LEFT)
        let item = try item(for: action, in: "keybind = alt+bracket_left=scroll_to_top\n")
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.keyEquivalentModifierMask.isEmpty)
    }

    /// A key that the user cleared shows no key, and clears a stale one.
    @Test
    func an_unbound_action_shows_no_key() throws {
        let item = try item(for: "scroll_to_top", in: "keybind = super+home=unbind\n")
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.keyEquivalentModifierMask.isEmpty)
    }

    /// An action with no binding at all. No default binds this text.
    @Test
    func an_action_with_no_binding_shows_no_key() throws {
        let item = try item(for: "text:macterm", in: "")
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.keyEquivalentModifierMask.isEmpty)
    }

    /// A menu cannot show a sequence: an action bound only to one shows no key.
    @Test
    func a_sequence_shows_no_key() throws {
        let item = try item(for: "text:macterm", in: "keybind = ctrl+a>e=text:macterm\n")
        #expect(item.keyEquivalent.isEmpty)
        #expect(item.keyEquivalentModifierMask.isEmpty)
    }

    @Test
    func no_config_shows_no_key() {
        let item = NSMenuItem(title: "Copy", action: nil, keyEquivalent: "c")
        GhosttyKeyEquivalent.apply(action: "copy_to_clipboard", in: nil, to: item)
        #expect(item.keyEquivalent.isEmpty)
    }

    /// Only the four modifiers that a menu shows: no side, no lock key.
    @Test
    func the_side_and_lock_bits_do_not_show() {
        let mods = ghostty_input_mods_e(
            GHOSTTY_MODS_SUPER.rawValue | GHOSTTY_MODS_SUPER_RIGHT.rawValue | GHOSTTY_MODS_CAPS.rawValue | GHOSTTY_MODS_ALT.rawValue
        )
        #expect(GhosttyKeyEquivalent.modifiers(of: mods) == [.command, .option])
    }
}
