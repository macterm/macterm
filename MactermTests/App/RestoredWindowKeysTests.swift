import AppKit
@testable import Macterm
import Testing

/// A window that no test puts on the screen: it says what the test tells it.
final class FakeKeyWindow: NSWindow {
    var shows = false
    var hasKeys = false
    private(set) var fronted = 0
    private(set) var typed = ""

    init() {
        super.init(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
    }

    override var isVisible: Bool { shows }
    override var isKeyWindow: Bool { hasKeys }
    override func makeKeyAndOrderFront(_: Any?) {
        fronted += 1
    }

    override func sendEvent(_ event: NSEvent) {
        typed += event.characters ?? ""
    }
}

@MainActor
struct RestoredWindowKeysTests {
    private final class Desk {
        var key: NSWindow?
    }

    private let desk = Desk()
    private let launch = FakeKeyWindow()
    private let opening = FakeKeyWindow()
    private let keys: RestoredWindowKeys

    init() {
        let desk = desk
        keys = RestoredWindowKeys(keyWindow: { desk.key })
        launch.shows = true
        desk.key = launch
    }

    private func press(_ characters: String = "a", _ flags: NSEvent.ModifierFlags = [], in window: NSWindow? = nil) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
        ))
        return keys.handle(event) == .handled
    }

    private func openTakingTheKeys() {
        keys.begin(opening, fallback: nil)
        opening.shows = true
        opening.hasKeys = true
        desk.key = opening
    }

    @Test
    func the_keys_for_a_window_that_opens_go_to_the_owner_in_their_order() throws {
        openTakingTheKeys()
        for letter in ["l", "s", "\r"] {
            #expect(try press(letter))
        }
        #expect(try press("q", .command))
        #expect(launch.typed.isEmpty)
        #expect(!keys.finish(opening))
        #expect(launch.fronted == 1)
        #expect(launch.typed == "ls\r")
        #expect(opening.typed.isEmpty)
        desk.key = launch
        #expect(try !press())
    }

    @Test
    func a_key_for_the_owner_passes_while_a_window_opens() throws {
        keys.begin(opening, fallback: nil)
        #expect(try !press())
    }

    @Test
    func a_window_that_the_user_clicked_while_another_opens_stays_key() throws {
        openTakingTheKeys()
        #expect(try press())
        let clicked = FakeKeyWindow()
        desk.key = clicked
        opening.hasKeys = false
        #expect(!keys.finish(opening))
        #expect(launch.fronted == 0)
        #expect(launch.typed.isEmpty)
        #expect(clicked.typed.isEmpty)
    }

    @Test
    func the_keys_go_back_to_the_window_that_the_user_chose_before() {
        let chosen = FakeKeyWindow()
        chosen.shows = true
        desk.key = chosen
        keys.begin(opening, fallback: launch)
        desk.key = opening
        _ = keys.finish(opening)
        #expect(chosen.fronted == 1)
        #expect(launch.fronted == 0)
    }

    @Test
    func an_inactive_app_keeps_the_launch_window_in_front() {
        desk.key = nil
        keys.begin(opening, fallback: launch)
        #expect(!keys.finish(opening))
        #expect(launch.fronted == 1)
    }

    @Test
    func a_window_whose_owner_closed_keeps_the_keys() throws {
        openTakingTheKeys()
        #expect(try press())
        launch.shows = false
        #expect(keys.finish(opening))
        #expect(launch.fronted == 0)
        #expect(opening.typed.isEmpty)
    }

    @Test
    func a_window_that_is_open_takes_its_keys() throws {
        openTakingTheKeys()
        _ = keys.finish(opening)
        // The user clicks it.
        #expect(try !press())
        #expect(!keys.finish(opening))
        #expect(launch.fronted == 1)
    }
}
