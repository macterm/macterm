import AppKit
@testable import Macterm
import Testing

private final class PaneKeyEvent: NSEvent {
    private var named: NSWindow?
    private var text = ""
    private var flags: NSEvent.ModifierFlags = []
    private var repeats = false

    static func press(
        _ text: String, in window: NSWindow, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false
    ) -> PaneKeyEvent {
        let event = PaneKeyEvent()
        event.named = window
        event.text = text
        event.flags = flags
        event.repeats = repeats
        return event
    }

    override var type: NSEvent.EventType { .keyDown }
    override var window: NSWindow? { named }
    override var modifierFlags: NSEvent.ModifierFlags { flags }
    override var characters: String? { text }
    override var charactersIgnoringModifiers: String? { text }
    override var keyCode: UInt16 { 0 }
    // A copy for another window reads these. AppKit raises for them on an
    // event that it did not make.
    override var isARepeat: Bool { repeats }
    override var timestamp: TimeInterval { 0 }
    override var locationInWindow: NSPoint { .zero }
}

@MainActor
struct NewPaneKeysTests {
    /// A window that no test shows: the fake app says what it holds.
    private static func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        return window
    }

    private final class Desk {
        var key: NSWindow?
        var opening: NSWindow?
        var ready: Set<ObjectIdentifier> = []
        /// The pane that each window shows.
        var pane: [ObjectIdentifier: UUID] = [:]
        /// The pane whose view has the keys of each window.
        var view: [ObjectIdentifier: UUID] = [:]
        var fieldHasKeys = false
        /// The palette or the find bar is open.
        var opensField = false
        /// What went on, with the pane that had the keys then.
        var sent: [String] = []
        var sentTo: [UUID?] = []
        /// What went to a pane that did not have the keys.
        var given: [String] = []
        var givenTo: [UUID] = []
        /// The panes that have a view.
        var views: Set<UUID> = []
        var onSend: (String) -> Void = { _ in }

        func show(_ pane: UUID?, in window: NSWindow) {
            self.pane[ObjectIdentifier(window)] = pane
            ready.insert(ObjectIdentifier(window))
        }

        func focus(_ pane: UUID?, in window: NSWindow) {
            view[ObjectIdentifier(window)] = pane
        }
    }

    private let desk = Desk()
    private let keys = NewPaneKeys()
    private let window = Self.makeWindow()
    private let old = UUID()
    private let new = UUID()

    init() {
        let desk = desk
        keys.app = NewPaneKeys.App(
            keyWindow: { desk.key },
            isOpening: { desk.opening === $0 },
            opensField: { _ in desk.opensField },
            isReady: { desk.ready.contains(ObjectIdentifier($0)) },
            pane: { desk.pane[ObjectIdentifier($0)] },
            hasKeys: { desk.view[ObjectIdentifier($0)] == $1 },
            keysAreLoose: { _ in !desk.fieldHasKeys },
            isShortcut: { $0.characters == "]" },
            isRecentTab: { $0.characters == "\t" },
            send: { event in
                desk.sent.append(event.characters ?? "")
                desk.sentTo.append(desk.key.flatMap { desk.view[ObjectIdentifier($0)] })
                desk.onSend(event.characters ?? "")
            },
            give: { event, pane in
                guard desk.views.contains(pane) else { return false }
                desk.given.append(event.characters ?? "")
                desk.givenTo.append(pane)
                return true
            }
        )
        desk.key = window
        desk.show(old, in: window)
        desk.focus(old, in: window)
    }

    /// The app made the new pane, and the old view still has the keys.
    private func split() {
        desk.show(new, in: window)
        keys.expect(pane: new)
    }

    private func type(_ text: String, in target: NSWindow? = nil, _ flags: NSEvent.ModifierFlags = []) -> [KeyDisposition] {
        text.map { keys.handle(PaneKeyEvent.press(String($0), in: target ?? window, flags)) }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let start = Date()
        while !condition(), Date().timeIntervalSince(start) < 10 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(condition())
    }

    @Test
    func keys_for_a_new_pane_wait_for_its_view_and_arrive_in_order() async throws {
        split()
        #expect(type("echo") == [.handled, .handled, .handled, .handled])
        #expect(desk.sent.isEmpty)

        desk.focus(new, in: window)
        try await waitUntil { desk.sent.count == 4 }
        #expect(desk.sent.joined() == "echo")
        #expect(desk.sentTo == [new, new, new, new])
        #expect(type("x") == [.passThrough])
    }

    @Test
    func a_view_that_has_the_keys_takes_them_at_once() {
        split()
        desk.focus(new, in: window)
        #expect(type("ls") == [.passThrough, .passThrough])
        #expect(desk.sent.isEmpty)
    }

    @Test
    func a_view_that_loses_the_keys_gets_the_next_ones_later() async throws {
        split()
        desk.focus(new, in: window)
        #expect(type("a") == [.passThrough])
        desk.focus(nil, in: window)
        #expect(type("b") == [.handled])
        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["b"] }
    }

    @Test
    func with_no_new_pane_each_key_passes() {
        #expect(type("ls") == [.passThrough, .passThrough])
    }

    @Test
    func a_window_with_no_pane_for_the_keys_keeps_them_from_no_field() {
        split()
        desk.show(nil, in: window)
        #expect(type("a") == [.passThrough])
    }

    @Test
    func text_typed_before_a_click_still_goes_to_the_new_pane() async throws {
        split()
        #expect(type("ls") == [.handled, .handled])
        // What follows a shortcut was for where it led.
        #expect(type("]", [.command]) == [.handled])
        #expect(type("x") == [.handled])
        keys.clicked()
        #expect(type("b") == [.handled])
        desk.show(old, in: window)
        desk.focus(old, in: window)
        try await waitUntil { desk.sent == ["b"] }
        // The new pane has no view yet: its text waits for one.
        #expect(desk.given.isEmpty)

        desk.views.insert(new)
        try await waitUntil { desk.given.count == 2 }
        #expect(desk.given.joined() == "ls")
        #expect(desk.givenTo == [new, new])
        #expect(desk.sentTo == [old])
    }

    @Test
    func text_for_the_new_pane_stays_when_its_focus_moves_again() async throws {
        split()
        #expect(type("a") == [.handled])
        keys.clicked()
        desk.show(old, in: window)
        desk.focus(old, in: window)
        try await waitUntil { desk.given.isEmpty && keys.holdsText(for: new) }
        // Another split ends this wait, and not the text of the first one.
        let next = UUID()
        desk.show(next, in: window)
        keys.expect(pane: next)
        #expect(type("b") == [.handled])
        desk.views.insert(new)
        try await waitUntil { desk.given == ["a"] }
    }

    @Test
    func a_close_of_the_new_pane_sends_its_text_to_its_view() async throws {
        split()
        #expect(type("ls") == [.handled, .handled])
        #expect(type("]", [.command]) == [.handled])

        keys.sendTextBeforeClose(of: new)
        #expect(keys.holdsText(for: new))
        desk.views.insert(new)
        try await waitUntil { !keys.holdsText(for: new) }
        #expect(desk.given.joined() == "ls")
        #expect(desk.sent.isEmpty)
    }

    @Test
    func a_window_that_the_cli_asks_for_takes_no_waiting_keys() async throws {
        split()
        #expect(type("ls") == [.handled, .handled])
        keys.expectWindow(besides: [window])
        desk.focus(new, in: window)
        try await waitUntil { desk.sent.joined() == "ls" }
        #expect(desk.sentTo == [new, new])
    }

    @Test
    func with_an_input_method_the_text_before_a_click_is_dropped() async throws {
        keys.app?.composesText = { true }
        split()
        #expect(type("a") == [.handled])
        keys.clicked()
        desk.show(old, in: window)
        desk.focus(old, in: window)
        #expect(type("b") == [.handled])
        desk.views.insert(new)
        try await waitUntil { desk.sent.joined() == "b" }
        #expect(!keys.holdsText(for: new))
        #expect(desk.given.isEmpty)
    }

    @Test
    func a_dead_key_before_a_click_drops_the_text() {
        split()
        #expect(type("a") == [.handled])
        #expect(keys.handle(PaneKeyEvent.press("", in: window)) == .handled)
        keys.sendTextBeforeClose(of: new)
        #expect(!keys.holdsText(for: new))
    }

    /// The quick terminal opened and closed before any key (issue 1563).
    @Test
    func a_panel_that_closed_takes_no_later_keys() {
        keys.expectPanel(besides: [window])
        keys.panelClosed()
        #expect(type("ls") == [.passThrough, .passThrough])
    }

    @Test
    func text_for_a_panel_that_closes_goes_to_its_pane() async throws {
        let panel = Self.makeWindow()
        keys.expectPanel(besides: [window])
        desk.key = panel
        desk.show(new, in: panel)
        #expect(type("ls", in: panel) == [.handled, .handled])
        keys.panelClosed()
        desk.key = window
        #expect(type("x") == [.passThrough])
        desk.views.insert(new)
        try await waitUntil { desk.given.joined() == "ls" }
        #expect(desk.givenTo == [new, new])
        #expect(desk.sent.isEmpty)
    }

    @Test
    func a_panel_that_opens_leaves_the_text_of_a_split_for_the_split() async throws {
        let panel = Self.makeWindow()
        let quick = UUID()
        split()
        #expect(type("a") == [.handled])
        keys.expectPanel(besides: [window])
        desk.key = panel
        desk.show(quick, in: panel)
        #expect(type("b", in: panel) == [.handled])
        desk.views.insert(new)
        desk.focus(quick, in: panel)
        try await waitUntil { desk.given == ["a"] && desk.sent == ["b"] }
        #expect(desk.givenTo == [new])
        #expect(desk.sentTo == [quick])
    }

    @Test
    func a_panel_that_closes_for_a_new_window_keeps_its_hold() {
        keys.expectPanel(besides: [window])
        keys.expectWindow(besides: [window])
        keys.panelClosed()
        #expect(type("a") == [.handled])
    }

    @Test
    func the_chosen_window_chord_ends_the_wait() {
        keys.app?.isWindowCycle = { $0.characters == "§" }
        split()
        #expect(type("a") == [.handled])
        #expect(type("§", [.option]) == [.passThrough])
        #expect(type("b") == [.passThrough])
    }

    @Test
    func a_close_waits_for_the_text_that_waits_for_its_pane() async throws {
        let appState = TestModel.appState()
        var shown: UUID?
        var hasView = false
        var given: [String] = []
        appState.newPaneKeys.app = NewPaneKeys.App(
            keyWindow: { [window] in window },
            isReady: { _ in true },
            pane: { _ in shown },
            hasKeys: { _, _ in false },
            keysAreLoose: { _ in true },
            isShortcut: { _ in false },
            isRecentTab: { _ in false },
            send: { _ in },
            give: { event, _ in
                guard hasView else { return false }
                given.append(event.characters ?? "")
                return true
            }
        )
        appState.typedTextSent = { _ in }
        let scratch = try #require(appState.ensureScratchProject())
        _ = try #require(appState.createTab(projectID: scratch, projects: []))
        let pane = try #require(appState.focusedPane(for: scratch))
        shown = pane.id
        #expect(appState.newPaneKeys.handle(PaneKeyEvent.press("a", in: window)) == .handled)

        var decided = false
        appState.judgeClose([pane], target: "test") { _ in decided = true }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!decided)
        hasView = true
        try await waitUntil { decided }
        #expect(given == ["a"])
    }

    @Test
    func a_click_on_another_pane_gets_only_the_keys_typed_after_it() async throws {
        split()
        #expect(type("a") == [.handled])
        keys.clicked()
        #expect(type("b") == [.handled])
        desk.show(old, in: window)
        try await waitUntil { desk.sent == ["b"] }
        #expect(desk.sentTo == [old])
        #expect(type("c") == [.passThrough])
    }

    @Test
    func keys_typed_after_a_click_go_to_the_clicked_pane_when_the_focus_moves() async throws {
        split()
        keys.clicked()
        #expect(type("ls") == [.handled, .handled])
        desk.show(old, in: window)
        try await waitUntil { desk.sent.count == 2 }
        #expect(desk.sentTo == [old, old])
    }

    @Test
    func a_key_right_after_a_kept_chord_waits_for_what_the_chord_opens() async throws {
        keys.chordPause = .seconds(2)
        split()
        #expect(type("p", [.command]) == [.handled])
        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["p"] }
        desk.pane[ObjectIdentifier(window)] = nil
        #expect(type("s") == [.handled])
        try await waitUntil { desk.sent == ["p", "s"] }
    }

    /// The palette is open a moment before its field has the keys.
    private func openPalette() {
        desk.opensField = true
        desk.pane[ObjectIdentifier(window)] = nil
    }

    private func focusPaletteField() {
        desk.fieldHasKeys = true
        desk.focus(nil, in: window)
    }

    @Test
    func text_after_a_kept_chord_waits_until_the_field_that_it_opened_has_the_keys() async throws {
        keys.chordPause = .milliseconds(10)
        split()
        desk.onSend = { [self] in if $0 == "p" { openPalette() } }
        #expect(type("p", [.command]) == [.handled])
        #expect(type("qq") == [.handled, .handled])
        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["p"] }
        try await Task.sleep(for: .milliseconds(200))
        #expect(desk.sent == ["p"])
        focusPaletteField()
        try await waitUntil { desk.sent == ["p", "q", "q"] }
        #expect(desk.sentTo == [new, nil, nil])
    }

    @Test
    func text_after_a_chord_that_went_straight_on_waits_for_its_field_too() async throws {
        keys.chordPause = .milliseconds(10)
        split()
        desk.focus(new, in: window)
        #expect(type("p", [.command]) == [.passThrough])
        openPalette()
        #expect(type("q") == [.handled])
        try await Task.sleep(for: .milliseconds(200))
        #expect(desk.sent.isEmpty)
        focusPaletteField()
        try await waitUntil { desk.sent == ["q"] }
    }

    @Test
    func a_chord_waits_and_the_keys_after_it_go_where_it_takes_them() async throws {
        split()
        desk.onSend = { [desk, window] text in
            // The chord opens a field: no pane has the keys.
            if text == "p" { desk.show(nil, in: window) }
        }
        #expect(type("p", in: window, .command) == [.handled])
        #expect(type("tab") == [.handled, .handled, .handled])

        desk.focus(new, in: window)
        try await waitUntil { desk.sent.count == 4 }
        #expect(desk.sent.joined() == "ptab")
    }

    @Test
    func a_chord_that_makes_a_pane_holds_the_keys_after_it_for_that_pane() async throws {
        split()
        let third = UUID()
        desk.onSend = { [desk, keys, window] text in
            guard text == "d" else { return }
            desk.show(third, in: window)
            keys.expect(pane: third)
        }
        #expect(type("d", in: window, .command) == [.handled])
        #expect(type("ls") == [.handled, .handled])

        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["d"] }
        try await Task.sleep(for: .milliseconds(200))
        #expect(desk.sent == ["d"])

        desk.focus(third, in: window)
        try await waitUntil { desk.sent.count == 3 }
        #expect(desk.sentTo == [new, third, third])
    }

    @Test
    func quit_and_window_cycle_do_not_wait() {
        split()
        #expect(type("a") == [.handled])
        #expect(type("`", in: window, .command) == [.passThrough])
        desk.focus(new, in: window)
        keys.giveKeys()
        #expect(desk.sent.isEmpty)
    }

    @Test
    func keys_wait_for_the_pane_of_a_new_window() async throws {
        let opened = Self.makeWindow()
        keys.expectWindow(besides: [window])
        #expect(type("a") == [.handled])

        desk.key = opened
        #expect(type("b", in: opened) == [.handled])
        desk.show(new, in: opened)
        #expect(desk.sent.isEmpty)
        desk.focus(new, in: opened)
        try await waitUntil { desk.sent.count == 2 }
        #expect(desk.sent.joined() == "ab")
        #expect(desk.sentTo == [new, new])
    }

    @Test
    func a_new_tab_arms_the_keys_for_its_pane() throws {
        let appState = TestModel.appState()
        var shown: UUID?
        appState.newPaneKeys.app = NewPaneKeys.App(
            keyWindow: { [window] in window },
            isReady: { _ in true },
            pane: { _ in shown },
            hasKeys: { _, _ in false },
            keysAreLoose: { _ in true },
            isShortcut: { _ in false },
            isRecentTab: { _ in false },
            send: { _ in }
        )
        let scratch = try #require(appState.ensureScratchProject())
        _ = try #require(appState.createTab(projectID: scratch, projects: []))
        let first = try #require(appState.focusedPane(for: scratch))
        shown = first.id
        #expect(appState.newPaneKeys.handle(PaneKeyEvent.press("a", in: window)) == .handled)
    }

    @Test
    func a_split_and_split_auto_arm_the_keys() throws {
        let appState = TestModel.appState()
        var shown: UUID?
        appState.newPaneKeys.app = NewPaneKeys.App(
            keyWindow: { [window] in window },
            isReady: { _ in true },
            pane: { _ in shown },
            hasKeys: { _, _ in false },
            keysAreLoose: { _ in true },
            isShortcut: { _ in false },
            isRecentTab: { _ in false },
            send: { _ in }
        )
        let scratch = try #require(appState.ensureScratchProject())
        _ = try #require(appState.createTab(projectID: scratch, projects: []))
        let first = try #require(appState.focusedPane(for: scratch))
        appState.autoSplitPane(projectID: scratch, projects: [])
        // The split armed the keys again, for the pane that it made.
        shown = try #require(appState.focusedPane(for: scratch)).id
        #expect(shown != first.id)
        #expect(appState.newPaneKeys.handle(PaneKeyEvent.press("a", in: window)) == .handled)
    }

    @Test
    func a_field_that_the_user_clicks_keeps_its_keys() {
        split()
        keys.clicked()
        desk.focus(nil, in: window)
        desk.fieldHasKeys = true
        #expect(type("a") == [.passThrough])
    }

    @Test
    func a_click_that_moves_no_focus_keeps_the_wait() async throws {
        split()
        keys.clicked()
        #expect(type("a") == [.handled])
        try await Task.sleep(for: .milliseconds(50))
        #expect(desk.sent.isEmpty)
        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["a"] }
        #expect(desk.sentTo == [new])
    }

    @Test
    func a_click_on_an_old_window_ends_the_wait_for_a_new_one() {
        keys.expectWindow(besides: [window])
        keys.clicked()
        #expect(type("ls") == [.passThrough, .passThrough])
    }

    @Test
    func after_command_n_the_old_window_gets_no_key_also_with_no_pane() {
        desk.show(nil, in: window)
        keys.expectWindow(besides: [window])
        #expect(type("a") == [.handled])
    }

    @Test
    func a_shortcut_with_no_command_takes_the_keys_after_it() async throws {
        split()
        let other = UUID()
        desk.onSend = { [desk, window] text in
            guard text == "]" else { return }
            desk.show(other, in: window)
            desk.focus(other, in: window)
        }
        #expect(type("]ls", in: window, .control).count == 3)
        desk.focus(new, in: window)
        try await waitUntil { desk.sent.count == 3 }
        #expect(desk.sentTo == [new, other, other])
    }

    @Test
    func a_key_after_a_kept_chord_waits_while_the_split_moves_the_view() async throws {
        split()
        #expect(type("v", [.command]) == [.handled])
        #expect(type("x") == [.handled])
        desk.onSend = { [desk, window] sent in
            if sent == "v" { desk.focus(nil, in: window) }
        }
        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["v"] }
        try await Task.sleep(for: .milliseconds(300))
        #expect(desk.sent == ["v"])
        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["v", "x"] }
    }

    @Test
    func a_click_after_a_kept_chord_drops_the_keys_typed_before_it() async throws {
        keys.chordPause = .seconds(1)
        split()
        #expect(type("v", [.command]) == [.handled])
        #expect(type("a") == [.handled])
        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["v"] }
        keys.clicked()
        #expect(type("b") == [.handled])
        desk.show(old, in: window)
        desk.focus(old, in: window)
        try await waitUntil { desk.sent == ["v", "b"] }
        #expect(desk.sentTo == [new, old])
    }

    @Test
    func a_window_that_the_launch_opens_takes_no_key_that_waits() async throws {
        split()
        #expect(type("a") == [.handled])
        let restored = Self.makeWindow()
        desk.opening = restored
        desk.key = restored
        desk.show(old, in: restored)
        keys.giveKeys()
        desk.key = window
        desk.opening = nil
        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["a"] }
        #expect(desk.sentTo == [new])
    }

    /// Command-D during a launch: the launch holds the keys first.
    @Test
    func a_key_that_the_launch_holds_does_not_come_here() {
        let restored = Self.makeWindow()
        let launch = RestoredWindowKeys(keyWindow: { restored })
        launch.begin(restored, fallback: window)
        let router = KeyRouter()
        router.register(launch)
        router.register(keys)
        split()
        #expect(router.dispatch(PaneKeyEvent.press("a", in: restored, [])))
        desk.focus(new, in: window)
        keys.giveKeys()
        #expect(desk.sent.isEmpty)
    }

    @Test
    func a_held_chord_does_not_repeat_after_it() async throws {
        split()
        _ = keys.handle(PaneKeyEvent.press("d", in: window, .command, repeats: true))
        #expect(type("a") == [.handled])
        desk.focus(new, in: window)
        try await waitUntil { !desk.sent.isEmpty }
        #expect(desk.sent == ["a"])
    }

    @Test
    func command_control_h_waits_and_the_recent_tabs_chord_does_not() {
        split()
        #expect(type("h", in: window, [.command, .control]) == [.handled])
        #expect(type("\t", in: window, .control) == [.passThrough])
        desk.focus(new, in: window)
        keys.giveKeys()
        #expect(desk.sent.isEmpty)
    }

    @Test
    func a_pane_that_another_makes_while_keys_wait_takes_none() async throws {
        split()
        #expect(type("a") == [.handled])
        keys.expect(pane: UUID())
        desk.focus(new, in: window)
        try await waitUntil { desk.sent == ["a"] }
    }
}
