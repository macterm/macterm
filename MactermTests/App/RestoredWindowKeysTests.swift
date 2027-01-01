import AppKit
@testable import Macterm
import Testing

/// A window that no test puts on the screen: it says what the test tells it.
final class FakeKeyWindow: NSWindow {
    var shows = false
    var hasKeys = false
    var focusedPane: NSResponder? = NSView()
    /// nil while the window is hidden or has no project yet.
    var showsPane: Bool? = true
    private(set) var fronted = 0
    var onFront: () -> Void = {}
    private(set) var typed = ""

    init() {
        super.init(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
    }

    override var isVisible: Bool { shows }
    override var isKeyWindow: Bool { hasKeys }
    override var isOnActiveSpace: Bool { shows }
    private(set) var placedBelow = 0
    override func order(_ place: NSWindow.OrderingMode, relativeTo _: Int) {
        if place == .below { placedBelow += 1 }
    }

    override func makeKeyAndOrderFront(_: Any?) {
        fronted += 1
        onFront()
    }

    /// AppKit also sends its own events to a window, and `characters` raises for
    /// them. The exception ended the test driver, so the test host never quit.
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { return }
        typed += event.characters ?? ""
    }
}

/// A key event that names its window. The number of a window that was never
/// on the screen gives no window back.
private final class NamedKeyEvent: NSEvent {
    private var named: NSWindow?
    private var text = ""

    static func press(_ text: String, in window: NSWindow) -> NamedKeyEvent {
        let event = NamedKeyEvent()
        event.named = window
        event.text = text
        return event
    }

    override var type: NSEvent.EventType { .keyDown }
    override var window: NSWindow? { named }
    override var modifierFlags: NSEvent.ModifierFlags { [] }
    override var characters: String? { text }
    override var charactersIgnoringModifiers: String? { text }
}

@MainActor
struct RestoredWindowKeysTests {
    @MainActor
    private final class Desk {
        var key: NSWindow?
        var chords: [NSEvent] = []
        var hasOtherWindow = true

        /// The app gives a chord to its shortcuts, and text to the key window.
        func send(_ event: NSEvent) {
            if event.modifierFlags.isDisjoint(with: [.command, .control]) { key?.sendEvent(event) } else { chords.append(event) }
        }
    }

    private let desk = Desk()
    private let launch = FakeKeyWindow()
    private let opening = FakeKeyWindow()
    private let keys: RestoredWindowKeys

    init() {
        let desk = desk
        keys = RestoredWindowKeys(
            keyWindow: { desk.key },
            sendChord: { desk.send($0) },
            focusedView: { ($0 as? FakeKeyWindow)?.focusedPane },
            isForText: { !($0 is NSOutlineView) },
            isDocument: { $0 is NSTextView },
            showsPane: { ($0 as? FakeKeyWindow).flatMap(\.showsPane) },
            canCycle: { _, _ in desk.hasOtherWindow },
            cycleShortcut: { .standard },
            cycleDelay: .zero
        )
        launch.shows = true
        desk.key = launch
    }

    private func waitUntil(_ condition: () throws -> Bool) async throws {
        let start = Date()
        while try !condition(), Date().timeIntervalSince(start) < 10 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try condition())
    }

    private func press(
        _ characters: String = "a", _ flags: NSEvent.ModifierFlags = [], in window: NSWindow? = nil,
        to other: RestoredWindowKeys? = nil, at time: TimeInterval = 0
    ) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
        ))
        return (other ?? keys).handle(event) == .handled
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
        #expect(launch.typed.isEmpty)
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(launch.fronted == 1)
        #expect(launch.typed == "ls\r")
        #expect(opening.typed.isEmpty)
        desk.key = launch
        #expect(try !press())
    }

    /// AppKit changes the key window some time after it got the chord.
    @Test
    func the_text_after_command_backtick_waits_for_its_window() async throws {
        let next = FakeKeyWindow()
        next.focusedPane = nil
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("a"))
        #expect(try press("`", .command))
        #expect(try press("b"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(desk.chords.count == 1)
        #expect(launch.typed == "a")
        // A key of this moment stays after the kept ones.
        #expect(try press("c"))
        #expect(launch.typed == "a")
        desk.key = next
        // Its pane has no focus yet.
        try await Task.sleep(for: .milliseconds(50))
        #expect(next.typed.isEmpty)
        #expect(try press("d"))
        next.focusedPane = NSView()
        let start = Date()
        while next.typed.isEmpty, Date().timeIntervalSince(start) < 10 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(next.typed == "bcd")
        #expect(launch.typed == "a")
        #expect(opening.typed.isEmpty)
        #expect(try !press())
    }

    /// Command-W and Command-Q act on the window that the user sees in front.
    /// The text after a chord never goes to the pane from before it, also when
    /// the focus moves some frames later (the palette, a new tab).
    @Test
    func a_chord_waits_and_the_text_after_it_goes_until_the_focus_moved() async throws {
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("a", in: opening))
        #expect(try press("p", .command, in: opening))
        #expect(try press("b\r", in: opening))
        #expect(desk.chords.isEmpty)
        #expect(!keys.finish(opening))
        keys.giveKeys()
        let chord = try #require(desk.chords.first)
        #expect(desk.chords.count == 1)
        #expect(chord.charactersIgnoringModifiers == "p")
        #expect(chord.modifierFlags.contains(.command))
        #expect(launch.typed == "a")
        #expect(try press("c\r"))
        try await Task.sleep(for: .milliseconds(50))
        // The focus did not move yet.
        #expect(try press("d\r"))
        launch.focusedPane = nil
        try await Task.sleep(for: .milliseconds(20))
        #expect(try press("e\r"))
        launch.focusedPane = NSView()
        // What the user types from now on is live.
        try await waitUntil { try !press("f") }
        #expect(launch.typed == "a")
        #expect(opening.typed.isEmpty)
    }

    @Test
    func the_chords_after_a_chord_go_on_without_the_text() async throws {
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("w", .command))
        #expect(try press("b\r"))
        #expect(try press("q", .command))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        // Command-V waits for the palette of Command-P.
        try await Task.sleep(for: .milliseconds(50))
        #expect(desk.chords.count == 1)
        launch.focusedPane = NSView()
        try await waitUntil { desk.chords.count == 2 }
        #expect(desk.chords.map(\.charactersIgnoringModifiers) == ["w", "q"])
        // The chord moved no focus (Command-C).
        try await waitUntil { try !press("c") }
        #expect(launch.typed.isEmpty)
    }

    @Test
    func the_text_after_command_backtick_goes_on_after_an_earlier_chord() async throws {
        let next = FakeKeyWindow()
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("c", .command))
        #expect(try press("x"))
        #expect(try press("`", .command))
        #expect(try press("ls"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        try await waitUntil { desk.chords.count == 2 }
        desk.key = next
        try await waitUntil { !next.typed.isEmpty }
        #expect(next.typed == "ls")
        #expect(launch.typed.isEmpty)
    }

    /// The next window opens before the focus moved.
    @Test
    func a_window_that_opens_after_a_chord_does_not_bring_its_text_back() throws {
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("p", .command))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(try press("b\r"))
        openTakingTheKeys()
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(launch.typed.isEmpty)
    }

    @Test
    func the_fake_window_takes_an_event_with_no_characters() throws {
        try launch.sendEvent(#require(NSEvent.otherEvent(
            with: .appKitDefined, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0
        )))
        #expect(launch.typed.isEmpty)
    }

    /// AppKit ignores Command-backtick right after a window got the keys back.
    /// The text after it waits with it. Any other chord goes on at once.
    @Test
    func command_backtick_waits_after_a_window_opened() async throws {
        let desk = desk
        let keys = RestoredWindowKeys(
            keyWindow: { desk.key },
            sendChord: { desk.send($0) },
            focusedView: { ($0 as? FakeKeyWindow)?.focusedPane },
            isForText: { !($0 is NSOutlineView) },
            isDocument: { $0 is NSTextView },
            showsPane: { ($0 as? FakeKeyWindow).flatMap(\.showsPane) },
            canCycle: { _, _ in desk.hasOtherWindow },
            cycleShortcut: { .standard },
            cycleDelay: .milliseconds(200)
        )
        #expect(try !press("`", .command, to: keys))
        // AppKit changed the key window, and the user came back.
        keys.windowBecameKey(FakeKeyWindow())
        launch.onFront = { [desk, launch] in desk.key = launch }
        keys.begin(opening, fallback: nil)
        desk.key = opening
        #expect(!keys.finish(opening))
        #expect(try !press("w", .command, to: keys))
        #expect(try press("`", .command, to: keys))
        #expect(try press("a", to: keys))
        #expect(desk.chords.isEmpty)
        try await waitUntil { desk.chords.count == 1 }
        let next = FakeKeyWindow()
        desk.key = next
        try await waitUntil { next.typed == "a" }
        #expect(launch.typed.isEmpty)
        #expect(try !press("`", .command, to: keys))
    }

    /// A window with a project screen has no pane.
    @Test
    func a_chord_after_text_that_no_pane_takes_goes_on() async throws {
        launch.focusedPane = nil
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("a"))
        #expect(try press("q", .command))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        let start = Date()
        while desk.chords.isEmpty, Date().timeIntervalSince(start) < 10 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(desk.chords.count == 1)
        #expect(launch.typed.isEmpty)
    }

    /// AppKit queued the key while the window that opened had the keys.
    @Test
    func a_late_key_that_names_the_opened_window_goes_to_the_key_window() {
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(!keys.finish(opening))
        keys.giveKeys()
        let event = NamedKeyEvent.press("x", in: opening)
        #expect(keys.handle(event) == .handled)
        #expect(launch.typed == "x")
        #expect(opening.typed.isEmpty)
        // The user clicked it.
        desk.key = opening
        #expect(keys.handle(event) == .passThrough)
    }

    @Test
    func a_click_ends_the_wait_for_a_pane() async throws {
        launch.focusedPane = nil
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("a"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        let clicked = FakeKeyWindow()
        desk.key = clicked
        let start = Date()
        while try press("b"), Date().timeIntervalSince(start) < 1.5 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(try !press("c"))
        #expect(launch.typed.isEmpty)
        #expect(clicked.typed.isEmpty)
    }

    /// The next window opens before AppKit changed the key window.
    @Test
    func the_text_after_command_backtick_goes_on_with_the_next_window() throws {
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("`", .command))
        #expect(try press("b"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        let chosen = FakeKeyWindow()
        chosen.shows = true
        desk.key = chosen
        let second = FakeKeyWindow()
        keys.begin(second, fallback: launch)
        desk.key = second
        #expect(try press("c"))
        #expect(!keys.finish(second))
        keys.giveKeys()
        #expect(chosen.typed == "bc")
        #expect(launch.typed.isEmpty)
    }

    /// A keybind of Macterm acts, and does not type.
    @Test
    func a_kept_key_goes_to_the_other_responders_first() throws {
        final class Taker: KeyResponder {
            var taken = ""
            func handle(_ event: NSEvent) -> KeyDisposition {
                guard event.characters == "x" else { return .passThrough }
                taken += "x"
                return .handled
            }
        }
        let router = KeyRouter()
        let taker = Taker()
        router.register(keys)
        router.register(taker)
        keys.router = router
        openTakingTheKeys()
        for letter in ["a", "x", "b"] {
            #expect(try press(letter))
        }
        #expect(taker.taken.isEmpty)
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(taker.taken == "x")
        #expect(launch.typed == "ab")
    }

    /// The user closed the Settings window that had the keys.
    @Test
    func the_keys_go_to_the_fallback_when_their_owner_closed() throws {
        let settings = FakeKeyWindow()
        desk.key = settings
        keys.begin(opening, fallback: launch)
        desk.key = opening
        #expect(try press())
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(launch.fronted == 1)
        #expect(launch.typed == "a")
        #expect(settings.typed.isEmpty)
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
        keys.giveKeys()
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
        keys.giveKeys()
        #expect(chosen.fronted == 1)
        #expect(launch.fronted == 0)
    }

    @Test
    func an_inactive_app_keeps_the_launch_window_in_front() {
        desk.key = nil
        keys.begin(opening, fallback: launch)
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(launch.fronted == 1)
    }

    @Test
    func a_window_whose_owner_closed_keeps_the_keys() throws {
        openTakingTheKeys()
        #expect(try press())
        launch.shows = false
        #expect(keys.finish(opening))
        keys.giveKeys()
        #expect(launch.fronted == 0)
        #expect(opening.typed.isEmpty)
        #expect(desk.chords.isEmpty)
    }

    /// Another window starts to open before AppKit changed the key window.
    @Test(arguments: [false, true])
    func the_text_after_command_backtick_goes_to_its_window_while_another_opens(chordWaits: Bool) throws {
        let next = FakeKeyWindow()
        next.shows = true
        let other = FakeKeyWindow()
        if chordWaits {
            launch.onFront = { [desk, launch] in desk.key = launch }
            openTakingTheKeys()
            #expect(try press("`", .command))
            #expect(try press("a"))
            _ = keys.finish(opening)
            keys.giveKeys()
            #expect(desk.chords.count == 1)
        } else {
            #expect(try !press("`", .command))
        }
        keys.begin(other, fallback: launch)
        desk.key = other
        #expect(try press("b"))
        desk.key = next
        keys.windowBecameKey(next)
        keys.windowBecameKey(next)
        // It waits for the kept ones.
        #expect(try press("c"))
        #expect(!keys.finish(other))
        keys.giveKeys()
        #expect(next.typed == (chordWaits ? "abc" : "bc"))
        #expect(launch.typed.isEmpty)
        #expect(other.typed.isEmpty)
    }

    @Test
    func a_click_while_a_window_opens_drops_the_kept_keys_only() throws {
        openTakingTheKeys()
        #expect(try press("a"))
        let clicked = FakeKeyWindow()
        clicked.shows = true
        desk.key = clicked
        keys.windowBecameKey(clicked)
        #expect(try !press("b"))
        desk.key = opening
        #expect(try press("c"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(clicked.fronted == 1)
        #expect(clicked.typed == "c")
        #expect(launch.typed.isEmpty)
    }

    /// The pane of a window that just opened comes some frames later.
    @Test
    func the_text_waits_for_the_pane_of_a_window_that_just_opened() async throws {
        openTakingTheKeys()
        _ = keys.finish(opening)
        keys.giveKeys()
        // The user goes to it with Command-backtick.
        opening.focusedPane = nil
        #expect(try press("a"))
        #expect(try press("b"))
        #expect(opening.typed.isEmpty)
        opening.focusedPane = NSView()
        try await waitUntil { opening.typed == "ab" }
        #expect(try !press("c"))
        // SwiftUI moves the view of the pane, and AppKit takes its keys.
        opening.focusedPane = nil
        #expect(try press("d"))
        opening.focusedPane = NSView()
        try await waitUntil { opening.typed == "abd" }
        // It had its pane for a time: no key waits any more. The time starts
        // at this key at the latest.
        #expect(try !press("e"))
        try await Task.sleep(for: .milliseconds(1100))
        #expect(try !press("e"))
        opening.focusedPane = nil
        #expect(try !press("f"))
    }

    @Test
    func a_window_that_never_registers_gives_the_kept_keys_to_the_owner() throws {
        openTakingTheKeys()
        #expect(try press("a"))
        keys.abandon()
        #expect(launch.fronted == 1)
        #expect(launch.typed == "a")
    }

    /// AppKit ignored the chord, so the window in front is the window of the
    /// text. It gets all of it, in its order.
    @Test
    func the_text_after_a_command_backtick_that_moves_nothing_goes_to_the_key_window() async throws {
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("a"))
        #expect(try press("`", .command))
        #expect(try press("b"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(try press("c"))
        // The next window opens in the wait.
        openTakingTheKeys()
        #expect(try press("d"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(try press("e"))
        #expect(try press("n", .command))
        #expect(launch.typed == "a")
        try await waitUntil { desk.chords.count == 2 }
        #expect(launch.typed == "abcde")
        #expect(opening.typed.isEmpty)
    }

    /// AppKit ignores a chord right after an earlier one moved the keys, also
    /// when the last window opened long before. A repeat of a held chord goes.
    @Test(arguments: [Duration.seconds(2), .zero])
    func a_second_command_backtick_waits_after_the_first_one_moved_the_keys(paneLimit: Duration) async throws {
        let desk = desk
        let delay = Duration.milliseconds(200)
        let keys = RestoredWindowKeys(
            keyWindow: { desk.key },
            sendChord: { desk.send($0) },
            focusedView: { ($0 as? FakeKeyWindow)?.focusedPane },
            isForText: { !($0 is NSOutlineView) },
            isDocument: { $0 is NSTextView },
            showsPane: { ($0 as? FakeKeyWindow).flatMap(\.showsPane) },
            canCycle: { _, _ in true },
            cycleShortcut: { .standard },
            cycleDelay: delay,
            paneLimit: paneLimit
        )
        let next = FakeKeyWindow()
        launch.onFront = { [desk, launch] in desk.key = launch }
        keys.begin(opening, fallback: nil)
        desk.key = opening
        for (text, flags) in [("a", []), ("`", .command), ("b", []), ("`", .command), ("c", [])]
            as [(String, NSEvent.ModifierFlags)]
        {
            #expect(try press(text, flags, to: keys))
        }
        let held = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "`", charactersIgnoringModifiers: "`", isARepeat: true, keyCode: 0
        ))
        #expect(keys.handle(held) == .handled)
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(keys.handle(held) == .handled)
        try await waitUntil { desk.chords.count == 1 }
        // AppKit has no key window for a moment between the two.
        desk.key = nil
        try await Task.sleep(for: .milliseconds(20))
        let moved = ContinuousClock.now
        desk.key = next
        keys.noteKeysMoved(to: next)
        keys.windowBecameKey(next)
        try await waitUntil { desk.chords.count == 2 }
        #expect(moved.duration(to: .now) >= delay)
        #expect(next.typed == "b")
        desk.key = launch
        keys.windowBecameKey(launch)
        try await waitUntil { launch.typed == "ac" }
        #expect(next.typed == "b")
        #expect(desk.chords.count == 2)
    }

    /// No window opens at the chord, and AppKit is slow to change the key
    /// window.
    @Test
    func the_text_after_a_command_backtick_between_two_windows_waits() async throws {
        let next = FakeKeyWindow()
        keys.windowBecameKey(next)
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(try !press("`", .command))
        #expect(try press("b"))
        openTakingTheKeys()
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(try press("c"))
        desk.key = next
        try await waitUntil { next.typed == "bc" }
        #expect(launch.typed.isEmpty)
    }

    /// The app is idle, and AppKit changes the key window some time after the
    /// chord (issue 1547). The keys of that time are for the next window, a
    /// Command-W too, and the text after it goes on at once.
    @Test
    func an_idle_app_gives_the_keys_after_command_backtick_to_the_next_window() async throws {
        let next = FakeKeyWindow()
        #expect(try !press("a"))
        #expect(try !press("`", .command))
        #expect(try press("l"))
        #expect(try press("s"))
        #expect(try press("w", .command))
        #expect(try press("b"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(launch.typed.isEmpty)
        #expect(desk.chords.isEmpty)
        // A window with no pane, such as Settings, takes them too.
        next.focusedPane = nil
        desk.key = nil
        #expect(try press("c"))
        desk.key = next
        keys.noteKeysMoved(to: next)
        keys.windowBecameKey(next)
        try await waitUntil { next.typed == "lsbc" }
        #expect(desk.chords.count == 1)
        #expect(launch.typed.isEmpty)
        #expect(try !press("d"))
        #expect(try !press("w", .command))
    }

    /// The chord went to Settings, and the user closed Settings at once.
    @Test
    func a_window_that_the_keys_come_back_to_keeps_no_key() throws {
        let settings = FakeKeyWindow()
        #expect(try !press("`", .command))
        desk.key = settings
        keys.noteKeysMoved(to: settings)
        desk.key = launch
        keys.noteKeysMoved(to: launch)
        #expect(try !press("a"))
        #expect(try !press("w", .command))
    }

    /// The pane of the window comes late, so the last keys of the launch go
    /// after its time. The text after a chord is still for no old view.
    @Test
    func the_last_keys_of_a_launch_follow_its_rules() async throws {
        let desk = desk
        let keys = RestoredWindowKeys(
            keyWindow: { desk.key },
            sendChord: { desk.send($0) },
            focusedView: { ($0 as? FakeKeyWindow)?.focusedPane },
            isForText: { _ in true },
            canCycle: { _, _ in true },
            cycleShortcut: { .standard },
            cycleDelay: .zero,
            paneLimit: .milliseconds(300)
        )
        launch.onFront = { [desk, launch] in desk.key = launch }
        launch.focusedPane = nil
        keys.begin(opening, fallback: nil)
        desk.key = opening
        #expect(try press("a", to: keys))
        #expect(try press("p", .command, to: keys))
        #expect(try press("l", to: keys))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        launch.focusedPane = NSView()
        try await waitUntil { desk.chords.count == 1 }
        #expect(launch.typed == "a")
        try await waitUntil { try !press("b", to: keys) }
        #expect(launch.typed == "a")
    }

    /// The user chose Control-Tab for the next window.
    @Test
    func the_keys_after_the_chord_of_the_user_wait() throws {
        let desk = desk
        let chosen = WindowCycleShortcut.parse([
            "enabled": 1, "value": ["parameters": [9, 48, NSEvent.ModifierFlags.control.rawValue]],
        ])
        let keys = RestoredWindowKeys(
            keyWindow: { desk.key }, sendChord: { desk.send($0) }, canCycle: { _, _ in true },
            cycleShortcut: { chosen }, cycleDelay: .zero
        )
        #expect(try !press("`", .command, to: keys))
        #expect(try !press("a", to: keys))
        let tab = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0, windowNumber: 0, context: nil,
            characters: "\t", charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48
        ))
        #expect(keys.handle(tab) == .passThrough)
        #expect(try press("a", to: keys))
    }

    /// AppKit moved nothing. The text is for the window in front, but the
    /// Command-W was for another window, and it must not close a tab of this one.
    @Test
    func a_command_backtick_that_moves_nothing_in_an_idle_app_closes_nothing() async throws {
        #expect(try !press("`", .command))
        #expect(try press("a"))
        #expect(try press("w", .command))
        #expect(try press("b"))
        #expect(try press("q", .command))
        // The text after the dropped chord goes with it.
        try await waitUntil { desk.chords.count == 1 }
        #expect(launch.typed == "a")
        #expect(desk.chords.map(\.characters) == ["q"])
        try await waitUntil { try !press("c") }
    }

    @Test
    func an_idle_app_with_one_window_keeps_no_key_after_command_backtick() throws {
        desk.hasOtherWindow = false
        #expect(try !press("`", .command))
        #expect(try !press("a"))
        #expect(try !press("w", .command))
    }

    /// Two quick chords go to AppKit at once. The text is for the window of the
    /// last one, also when that is the first window again.
    @Test
    func the_text_after_two_quick_command_backticks_waits_for_the_last() async throws {
        let next = FakeKeyWindow()
        #expect(try !press("`", .command))
        #expect(try !press("`", .command))
        #expect(try press("a"))
        desk.key = next
        keys.windowBecameKey(next)
        keys.noteKeysMoved(to: next)
        try await Task.sleep(for: .milliseconds(50))
        #expect(next.typed.isEmpty)
        desk.key = launch
        keys.noteKeysMoved(to: launch)
        try await waitUntil { launch.typed == "a" }
        #expect(next.typed.isEmpty)
    }

    /// AppKit dropped the second chord, so the window of the first one gets the
    /// text. Its Command-W was for the window of the second one.
    @Test
    func a_dropped_command_backtick_holds_the_text_for_a_short_time_only() async throws {
        let next = FakeKeyWindow()
        #expect(try !press("`", .command))
        #expect(try !press("`", .command))
        #expect(try press("a"))
        #expect(try press("w", .command))
        desk.key = next
        keys.noteKeysMoved(to: next)
        let start = ContinuousClock.now
        try await waitUntil { next.typed == "a" }
        #expect(start.duration(to: .now) < RestoredWindowKeys.cycleLimit)
        #expect(launch.typed.isEmpty)
        #expect(desk.chords.isEmpty)
    }

    /// AppKit dropped two chords. A click of the user some time later is not
    /// one of their moves.
    @Test
    func a_click_after_dropped_command_backticks_holds_no_key() async throws {
        let next = FakeKeyWindow()
        for _ in 1 ... 4 {
            #expect(try !press("`", .command))
        }
        desk.key = next
        keys.noteKeysMoved(to: next)
        try await Task.sleep(for: RestoredWindowKeys.nextMoveLimit + .milliseconds(20))
        desk.key = launch
        // The app reports one move two times.
        keys.noteKeysMoved(to: launch)
        keys.windowBecameKey(launch)
        #expect(try !press("a"))
        #expect(try !press("w", .command))
    }

    /// Command-T changes the pane some frames after it.
    @Test
    func the_text_after_a_kept_chord_waits_for_the_focus() async throws {
        let next = FakeKeyWindow()
        #expect(try !press("`", .command))
        #expect(try press("t", .command))
        #expect(try press("m", at: 10))
        desk.key = next
        keys.noteKeysMoved(to: next)
        try await waitUntil { desk.chords.count == 1 }
        #expect(next.typed.isEmpty)
        #expect(try press("a", at: 11))
        #expect(next.typed.isEmpty)
        next.focusedPane = NSView()
        try await waitUntil { next.typed == "ma" }
        #expect(try !press("b"))
    }

    /// The focus does not move. The text waits as long as the user did, so the
    /// repeats of a held chord keep their time.
    @Test
    func the_text_after_a_kept_chord_keeps_the_time_of_the_user() async throws {
        let next = FakeKeyWindow()
        #expect(try !press("`", .command))
        for index in 0 ... 20 {
            #expect(try press("=", .command, at: 10 + 0.01 * Double(index)))
        }
        #expect(try press("m", at: 10.25))
        desk.key = next
        keys.noteKeysMoved(to: next)
        let start = ContinuousClock.now
        try await waitUntil { next.typed == "m" }
        #expect(desk.chords.count == 21)
        #expect(start.duration(to: .now) >= .milliseconds(240))
        // Each chord with the whole limit takes 10 s.
        #expect(start.duration(to: .now) < .seconds(5))
    }

    /// The user holds the chord. A repeat goes to AppKit when it can move the
    /// keys, and none waits, so that no window comes after the user let go.
    @Test
    func the_repeats_of_a_held_command_backtick_do_not_wait_in_an_idle_app() async throws {
        let held = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
            characters: "`", charactersIgnoringModifiers: "`", isARepeat: true, keyCode: 0
        ))
        let next = FakeKeyWindow()
        #expect(try !press("`", .command))
        #expect(keys.handle(held) == .passThrough)
        desk.key = opening
        keys.noteKeysMoved(to: opening)
        desk.key = next
        keys.windowBecameKey(next)
        try await Task.sleep(for: .milliseconds(50))
        #expect(desk.chords.isEmpty)
        #expect(keys.handle(held) == .passThrough)
        #expect(try press("a"))
        desk.key = launch
        try await waitUntil { launch.typed == "a" }
        #expect(desk.chords.isEmpty)
    }

    /// The next window starts to open first, and did not take the keys yet.
    @Test
    func the_text_after_a_command_backtick_waits_before_the_next_window_takes_the_keys() throws {
        let next = FakeKeyWindow()
        next.shows = true
        keys.begin(opening, fallback: nil)
        #expect(try !press("`", .command))
        #expect(try press("a"))
        desk.key = next
        keys.windowBecameKey(next)
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(next.typed == "a")
        #expect(launch.typed.isEmpty)
    }

    /// The user types only after the chord went on, from here or at once.
    @Test(arguments: [false, true])
    func the_text_waits_also_when_it_comes_after_command_backtick_went_on(atOnce: Bool) async throws {
        let next = FakeKeyWindow()
        launch.onFront = { [desk, launch] in desk.key = launch }
        if atOnce {
            keys.begin(opening, fallback: nil)
            #expect(try !press("`", .command))
        } else {
            openTakingTheKeys()
            #expect(try press("`", .command))
        }
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(desk.chords.count == (atOnce ? 0 : 1))
        #expect(try press("ls"))
        #expect(launch.typed.isEmpty)
        desk.key = next
        try await waitUntil { next.typed == "ls" }
        #expect(launch.typed.isEmpty)
    }

    /// The user went to another app, so the window of the text is not known.
    @Test
    func an_inactive_app_drops_the_text_after_command_backtick() async throws {
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("`", .command))
        #expect(try press("ls"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        desk.key = nil
        try await waitUntil { try !press("a") }
        desk.key = launch
        #expect(try !press("a"))
        #expect(launch.typed.isEmpty)
    }

    @Test
    func the_text_after_command_backtick_does_not_wait_with_one_window() throws {
        desk.hasOtherWindow = false
        launch.onFront = { [desk, launch] in desk.key = launch }
        openTakingTheKeys()
        #expect(try press("`", .command))
        #expect(try press("ls"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(launch.typed == "ls")
    }

    /// The chord went on while a window opened, and AppKit changes the key
    /// window before or after that window gave the keys back.
    @Test(arguments: [false, true])
    func a_command_backtick_while_a_window_opens_keeps_its_text(finishesFirst: Bool) async throws {
        let next = FakeKeyWindow()
        next.shows = true
        launch.onFront = { [desk, launch] in desk.key = launch }
        keys.begin(opening, fallback: nil)
        #expect(try !press("`", .command))
        desk.key = opening
        #expect(try press("ls"))
        if finishesFirst {
            #expect(!keys.finish(opening))
            keys.giveKeys()
            #expect(launch.typed.isEmpty)
            desk.key = next
            keys.windowBecameKey(next)
        } else {
            desk.key = next
            keys.windowBecameKey(next)
            #expect(!keys.finish(opening))
            keys.giveKeys()
        }
        try await waitUntil { next.typed == "ls" }
        #expect(launch.typed.isEmpty)
    }

    @Test
    func a_key_for_a_panel_passes_while_a_window_opens() throws {
        openTakingTheKeys()
        #expect(try press("a"))
        desk.key = FakeKeyWindow()
        #expect(try !press("b"))
    }

    /// No pane comes, so a key waits for the project a second at most, and
    /// does not hold Command-Q.
    @Test
    func a_window_with_a_project_screen_soon_holds_no_key() async throws {
        openTakingTheKeys()
        opening.focusedPane = nil
        opening.showsPane = false
        _ = keys.finish(opening)
        keys.giveKeys()
        #expect(try press("\u{1B}"))
        #expect(try !press("q", .command))
        try await waitUntil { try !press("\u{1B}") }
    }

    /// Command-Q right after the user closed the only window.
    @Test
    func command_q_goes_on_with_no_owner_of_the_keys() throws {
        openTakingTheKeys()
        for (key, flags) in [("a", []), ("w", .command), ("q", .command), ("q", [.command, .option])] as [(String, NSEvent.ModifierFlags)] {
            #expect(try press(key, flags))
        }
        launch.shows = false
        #expect(keys.finish(opening))
        keys.giveKeys()
        #expect(desk.chords.map(\.charactersIgnoringModifiers) == ["q"])
        #expect(opening.typed.isEmpty)
    }

    @Test
    func a_window_that_is_open_takes_its_keys() throws {
        openTakingTheKeys()
        _ = keys.finish(opening)
        keys.giveKeys()
        // The user clicks it.
        #expect(try !press())
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(launch.fronted == 1)
    }

    // MARK: - Each key of a launch (issue 1536)

    /// Tab, Return, the arrows, Escape, Space and a letter.
    static let controlKeys = ["\t", "\u{19}", "\r", "\u{F700}", "\u{F701}", "\u{F702}", "\u{F703}", "\u{1B}", " ", "n"]

    enum Phase: CaseIterable {
        /// The app has no window yet.
        case noWindow
        /// The launch window waits for its restore, and the sidebar or nothing has its keys.
        case hidden
        /// It shows, and its pane has no view yet.
        case showsWithNoPane
        /// AppKit gave the keys to the sidebar.
        case sidebarHasKeys
        /// The pane had the keys, and AppKit took them.
        case paneMoves
    }

    private func enter(_ phase: Phase) throws {
        launch.focusedPane = nil
        launch.showsPane = nil
        desk.key = nil
        keys.awaitLaunchWindow()
        if phase == .noWindow { return }
        keys.launchWindowOpens(launch)
        desk.key = launch
        if phase == .hidden { return }
        launch.showsPane = true
        if phase == .sidebarHasKeys { launch.focusedPane = NSOutlineView() }
        if phase == .paneMoves {
            launch.focusedPane = NSView()
            #expect(try !press("x"))
            launch.focusedPane = nil
        }
    }

    /// Every key waits, whatever has the keys of the window, and all go to the
    /// pane in their order.
    @Test(arguments: Phase.allCases)
    func each_key_of_a_launch_waits_for_the_pane(phase: Phase) async throws {
        try enter(phase)
        for key in Self.controlKeys {
            #expect(try press(key), "a control of the window got a key")
        }
        #expect(launch.typed.isEmpty)
        if phase == .noWindow {
            keys.launchWindowOpens(launch)
            desk.key = launch
        }
        launch.showsPane = true
        try await Task.sleep(for: .milliseconds(30))
        #expect(launch.typed.isEmpty)
        launch.focusedPane = NSView()
        try await waitUntil { launch.typed == Self.controlKeys.joined() }
        #expect(try !press("c"))
    }

    /// The pane never comes: the keys go nowhere, also after the wait. The
    /// chords go on.
    @Test
    func a_key_that_no_pane_takes_is_dropped() async throws {
        let desk = desk
        let keys = RestoredWindowKeys(
            keyWindow: { desk.key },
            sendChord: { desk.chords.append($0) },
            focusedView: { ($0 as? FakeKeyWindow)?.focusedPane },
            isForText: { !($0 is NSOutlineView) },
            isDocument: { $0 is NSTextView },
            canCycle: { _, _ in true }, cycleShortcut: { .standard },
            cycleDelay: .zero,
            paneLimit: .milliseconds(20)
        )
        launch.focusedPane = nil
        keys.launchWindowOpens(launch)
        for _ in 0 ..< 3 {
            for key in Self.controlKeys {
                #expect(try press(key, to: keys))
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        #expect(launch.typed.isEmpty)
        #expect(try !press("q", .command, to: keys))
        launch.focusedPane = NSView()
        #expect(try !press("a", to: keys))
        #expect(launch.typed.isEmpty)
    }

    /// The window shows a project screen: the keys from before are dropped,
    /// and Tab, the arrows and Return act in it.
    @Test
    func a_launch_window_with_a_project_screen_takes_its_keys_when_it_shows() async throws {
        try enter(.hidden)
        for key in Self.controlKeys {
            #expect(try press(key))
        }
        launch.showsPane = false
        try await waitUntil { try !press("\t") }
        for key in Self.controlKeys {
            #expect(try !press(key))
        }
        #expect(launch.typed.isEmpty)
    }

    /// The project of the window comes a moment after the window: a launch
    /// with no saved state. The sidebar has the keys for that time.
    @Test
    func a_window_with_no_project_yet_keeps_the_hold() async throws {
        try enter(.hidden)
        #expect(try press("a"))
        launch.showsPane = false
        launch.focusedPane = NSOutlineView()
        #expect(try press("\r"))
        try await Task.sleep(for: .milliseconds(300))
        #expect(try press("b"))
        launch.showsPane = true
        try await Task.sleep(for: .milliseconds(300))
        #expect(launch.typed.isEmpty)
        launch.focusedPane = NSView()
        try await waitUntil { launch.typed == "a\rb" }
    }

    /// The kept keys of a project screen never act on the sidebar's rows.
    @Test
    func the_kept_keys_never_reach_the_sidebar_of_a_project_screen() async throws {
        try enter(.hidden)
        #expect(try press("a"))
        #expect(try press("\r"))
        launch.showsPane = false
        launch.focusedPane = NSOutlineView()
        try await waitUntil { try !press("\u{F701}") }
        #expect(!launch.typed.contains("a") && !launch.typed.contains("\r"))
    }

    /// Command-W never closes a tab in place of the text that was dropped.
    @Test
    func a_chord_is_dropped_with_the_text_that_no_pane_took() async throws {
        try enter(.showsWithNoPane)
        #expect(try press("a"))
        #expect(try press("w", .command))
        try await Task.sleep(for: .milliseconds(2300))
        #expect(desk.chords.isEmpty)
        #expect(launch.typed.isEmpty)
    }

    @Test
    func a_click_before_the_pane_drops_the_chord_with_the_text() async throws {
        try enter(.showsWithNoPane)
        #expect(try press("a"))
        #expect(try press("w", .command))
        keys.clicked(in: launch)
        launch.focusedPane = NSOutlineView()
        try await waitUntil { try !press("\u{F701}") }
        #expect(desk.chords.isEmpty)
        #expect(!launch.typed.contains("a"))
    }

    /// Only the text is for a pane.
    @Test
    func a_chord_after_text_acts_on_a_project_screen() async throws {
        try enter(.hidden)
        #expect(try press("a"))
        #expect(try press("t", .command))
        launch.showsPane = false
        try await waitUntil { desk.chords.count == 1 }
        #expect(launch.typed.isEmpty)
    }

    /// The hold of a project screen ends while another saved window opens.
    @Test
    func the_keys_of_a_project_screen_go_nowhere_while_another_window_opens() async throws {
        launch.onFront = { [desk, launch] in desk.key = launch }
        try enter(.hidden)
        launch.showsPane = false
        launch.focusedPane = NSOutlineView()
        openTakingTheKeys()
        #expect(try press("a"))
        #expect(try press("\r"))
        try await Task.sleep(for: .milliseconds(1500))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        try await Task.sleep(for: .milliseconds(100))
        #expect(launch.typed.isEmpty)
    }

    @Test
    func the_find_field_of_a_document_is_no_document() {
        #expect(RestoredWindowKeys.isDocument(MarkdownTextView(frame: .zero, textContainer: nil), isInPane: { _ in true }))
        #expect(!RestoredWindowKeys.isDocument(NSTextView(), isInPane: { _ in true }))
    }

    /// The user clicked the sidebar before the pane was there.
    @Test
    func a_click_ends_the_hold_of_its_window() async throws {
        try enter(.showsWithNoPane)
        #expect(try press("a"))
        keys.clicked(in: opening)
        #expect(try press("b"))
        keys.clicked(in: launch)
        launch.focusedPane = NSOutlineView()
        try await waitUntil { try !press("\r") }
        #expect(try !press("\u{F701}"))
        #expect(launch.typed.isEmpty)
    }

    /// A click on the pane keeps the text from before it.
    @Test
    func a_click_on_the_pane_keeps_the_text() async throws {
        try enter(.showsWithNoPane)
        #expect(try press("a"))
        keys.clicked(in: launch)
        launch.focusedPane = NSView()
        try await waitUntil { launch.typed == "a" }
    }

    /// The keys from before the first window keep the rules of the launch, also
    /// after a click: the text after a chord is not for the old pane.
    @Test
    func a_click_keeps_the_rules_for_the_first_keys() async throws {
        launch.focusedPane = nil
        desk.key = nil
        keys.awaitLaunchWindow()
        #expect(try press("a"))
        #expect(try press("t", .command, at: 10))
        #expect(try press("l", at: 10.01))
        keys.launchWindowOpens(launch)
        desk.key = launch
        keys.clicked(in: launch)
        launch.focusedPane = NSView()
        try await waitUntil { desk.chords.count == 1 }
        try await waitUntil { try !press("b") }
        #expect(launch.typed == "a")
    }

    /// The other saved windows open while the launch window has no pane.
    @Test
    func the_keys_wait_for_the_launch_window_while_another_opens() async throws {
        launch.onFront = { [desk, launch] in desk.key = launch }
        try enter(.showsWithNoPane)
        #expect(try press("a"))
        openTakingTheKeys()
        #expect(try press("\t"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(try press("b"))
        #expect(launch.typed.isEmpty)
        launch.focusedPane = NSView()
        try await waitUntil { launch.typed == "a\tb" }
        #expect(opening.typed.isEmpty)
    }

    /// The hold ends a second after the pane got the keys, with no key: a
    /// focus that leaves the pane later is the user's.
    @Test
    func the_hold_ends_with_no_key() async throws {
        try enter(.showsWithNoPane)
        launch.focusedPane = NSView()
        try await Task.sleep(for: .seconds(3))
        launch.focusedPane = NSOutlineView()
        #expect(try !press("\u{F701}"))
    }

    /// Tab and Return of the launch moved the keys from a Markdown pane to
    /// another view, and then the arrows did not scroll it (UI review 1555).
    @Test
    func a_document_gets_only_the_keys_of_a_launch_that_scroll_it() async throws {
        try enter(.showsWithNoPane)
        for key in ["a", "\t", "\r", "\u{F701}", "\u{1B}", " "] {
            #expect(try press(key))
        }
        launch.focusedPane = NSTextView()
        try await waitUntil { launch.typed == "\u{F701} " }
        #expect(try press("\t"))
        #expect(try press("\r"))
        #expect(try !press("\u{F701}"))
        #expect(launch.typed == "\u{F701} ")
    }

    /// Recent Tab acts from a Markdown pane also during the launch.
    @Test
    func a_keybind_with_no_command_acts_from_a_document() async throws {
        final class Taker: KeyResponder {
            var count = 0
            func handle(_ event: NSEvent) -> KeyDisposition {
                guard event.modifierFlags.contains(.control) else { return .passThrough }
                count += 1
                return .handled
            }
        }
        let router = KeyRouter()
        let taker = Taker()
        router.register(keys)
        router.register(taker)
        keys.router = router
        try enter(.showsWithNoPane)
        #expect(try press("\t", .control))
        launch.focusedPane = NSTextView()
        try await waitUntil { taker.count == 1 }
        #expect(try press("\t", .control))
        #expect(taker.count == 2)
        #expect(launch.typed.isEmpty)
    }

    /// After the launch, Tab moves the focus as the user asks.
    @Test
    func a_document_passes_tab_on_after_the_launch() async throws {
        try enter(.showsWithNoPane)
        launch.focusedPane = NSTextView()
        #expect(try press("\t"))
        try await Task.sleep(for: .seconds(2))
        #expect(try !press("\t"))
        launch.focusedPane = NSOutlineView()
        #expect(try !press("\r"))
    }

    /// The user clicked a row, and then another saved window took the keys.
    @Test
    func a_key_after_a_click_goes_to_the_sidebar_while_another_window_opens() async throws {
        launch.onFront = { [desk, launch] in desk.key = launch }
        try enter(.showsWithNoPane)
        keys.clicked(in: launch)
        launch.focusedPane = NSOutlineView()
        try await Task.sleep(for: .milliseconds(20))
        openTakingTheKeys()
        #expect(try press("\u{F701}"))
        #expect(!keys.finish(opening))
        keys.giveKeys()
        #expect(launch.typed == "\u{F701}")
    }

    /// The server is slow. Command-Q does not wait. Another chord waits 2 s at
    /// most, and is dropped with the text before it.
    @Test
    func a_chord_goes_with_the_text_of_a_slow_server() async throws {
        try enter(.hidden)
        #expect(try press("a"))
        #expect(try press(",", .command))
        try await Task.sleep(for: .milliseconds(100))
        #expect(desk.chords.isEmpty)
        // It goes with the text, and then a next one acts.
        try await waitUntil { try !press(",", .command) }
        #expect(desk.chords.isEmpty)
        try await waitUntil { try press("b") && !press("q", .command) }
        #expect(launch.typed.isEmpty)
    }

    @Test
    func command_q_goes_on_before_the_first_window() throws {
        try enter(.noWindow)
        #expect(try press("a"))
        #expect(try !press("q", .command))
    }
}
