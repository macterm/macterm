import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// Covers the terminal NSView contracts that do not require a live surface.
@MainActor
struct GhosttyTerminalNSViewTests {
    /// libghostty gives the bottom edge of the cursor's row from the top of
    /// the view. The cell is the row itself, not the row below it (issue 1194).
    @Test
    func the_cursor_cell_is_the_row_of_the_cursor() {
        let bounds = NSRect(x: 0, y: 0, width: 800, height: 400)
        let firstRow = GhosttyTerminalNSView.cursorCellRect(imePoint: NSRect(x: 40, y: 20, width: 0, height: 20), in: bounds)
        #expect(firstRow == NSRect(x: 40, y: 380, width: 1, height: 20))
        let lastRow = GhosttyTerminalNSView.cursorCellRect(imePoint: NSRect(x: 40, y: 400, width: 0, height: 20), in: bounds)
        #expect(lastRow == NSRect(x: 40, y: 0, width: 1, height: 20))
    }

    @Test
    func a_cursor_that_scrolled_out_of_the_view_has_no_cell() {
        let bounds = NSRect(x: 0, y: 0, width: 800, height: 400)
        #expect(GhosttyTerminalNSView.cursorCellRect(imePoint: NSRect(x: 40, y: 440, width: 0, height: 20), in: bounds) == nil)
        #expect(GhosttyTerminalNSView.cursorCellRect(imePoint: NSRect(x: 40, y: -20, width: 0, height: 20), in: bounds) == nil)
    }

    @Test
    func terminalSurface_exposesGhosttyAccessibilityContract() {
        let view = GhosttyTerminalNSView(
            paneID: UUID(),
            workingDirectory: "/tmp",
            sessionName: "accessibility-test"
        )

        #expect(view.isAccessibilityElement())
        #expect(view.accessibilityRole() == .textArea)
        #expect(view.accessibilityHelp() == "Terminal content area")
        #expect((view.accessibilityValue() as? String)?.isEmpty == true)
        #expect(view.accessibilitySelectedTextRange() == NSRange())
        #expect(view.accessibilitySelectedText() == nil)
        #expect(view.accessibilityNumberOfCharacters() == 0)
        #expect(view.accessibilityVisibleCharacterRange() == NSRange())
        #expect(view.accessibilityLine(for: 0) == 0)
        #expect(view.accessibilityString(for: NSRange())?.isEmpty == true)
        #expect(view.accessibilityAttributedString(for: NSRange()) == nil)
    }

    @Test
    func cursorMapping_coversTheShapesGhosttyEmits() {
        // The shapes the core actually sends over a terminal: text grid,
        // links, and TUI drag affordances.
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_TEXT) == NSCursor.iBeam)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_POINTER) == NSCursor.pointingHand)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_DEFAULT) == NSCursor.arrow)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_GRAB) == NSCursor.openHand)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_GRABBING) == NSCursor.closedHand)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_CROSSHAIR) == NSCursor.crosshair)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED) == NSCursor.operationNotAllowed)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_NS_RESIZE) != nil)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_EW_RESIZE) != nil)
    }

    @Test
    func cursorMapping_ignoresShapesWithNoMacOSCounterpart() {
        // Unknown → nil keeps the previous cursor, mirroring Ghostty.app.
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_ZOOM_IN) == nil)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_WAIT) == nil)
        #expect(GhosttyTerminalNSView.cursor(for: GHOSTTY_MOUSE_SHAPE_PROGRESS) == nil)
    }

    // MARK: - Window focus

    private final class FocusTestWindow: NSPanel {
        var keyForTest = false
        override var isKeyWindow: Bool { keyForTest }

        func setKeyForTest(_ key: Bool) {
            keyForTest = key
            NotificationCenter.default.post(
                name: key ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification,
                object: self
            )
        }
    }

    private func makeFocusWindow() -> FocusTestWindow {
        let window = FocusTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    @Test
    func surfaceFocus_stopsWhenTheWindowLosesKeyAndReturnsWithKey() {
        let window = makeFocusWindow()
        let view = makeView()
        defer { view.destroySurface() }
        window.contentView?.addSubview(view)
        window.setKeyForTest(true)
        view.isFocused = true
        #expect(window.makeFirstResponder(view))
        #expect(view.surfaceIsFocused)

        window.setKeyForTest(false)

        #expect(window.firstResponder === view)
        #expect(view.isFocused)
        #expect(!view.surfaceIsFocused)

        window.setKeyForTest(true)
        #expect(view.surfaceIsFocused)
    }

    @Test
    func surfaceFocus_restoreCannotFocusANonKeyWindow() {
        let window = makeFocusWindow()
        let view = makeView()
        defer { view.destroySurface() }
        window.contentView?.addSubview(view)
        #expect(window.makeFirstResponder(view))

        view.notifySurfaceFocused()

        #expect(!view.surfaceIsFocused)
    }

    @Test
    func surfaceFocus_keyWindowFocusesOnlyItsFirstResponder() {
        let window = makeFocusWindow()
        let first = makeView()
        let second = makeView()
        defer {
            first.destroySurface()
            second.destroySurface()
        }
        window.contentView?.addSubview(first)
        window.contentView?.addSubview(second)
        #expect(window.makeFirstResponder(first))

        window.setKeyForTest(true)
        #expect(first.surfaceIsFocused)
        #expect(!second.surfaceIsFocused)

        #expect(window.makeFirstResponder(second))
        #expect(!first.surfaceIsFocused)
        #expect(second.surfaceIsFocused)
    }

    @Test
    func surfaceFocus_followsTheViewToItsNewWindow() {
        let oldWindow = makeFocusWindow()
        let newWindow = makeFocusWindow()
        let view = makeView()
        defer { view.destroySurface() }
        oldWindow.contentView?.addSubview(view)
        oldWindow.setKeyForTest(true)
        #expect(oldWindow.makeFirstResponder(view))
        #expect(view.surfaceIsFocused)

        view.removeFromSuperview()
        #expect(!view.surfaceIsFocused)
        newWindow.contentView?.addSubview(view)
        #expect(newWindow.makeFirstResponder(view))
        #expect(!view.surfaceIsFocused)

        oldWindow.setKeyForTest(true)
        #expect(!view.surfaceIsFocused)
        newWindow.setKeyForTest(true)
        #expect(view.surfaceIsFocused)
        oldWindow.setKeyForTest(false)
        #expect(view.surfaceIsFocused)
    }

    @Test
    func secureInput_followsTheKeyWindowAndTheFirstResponder() {
        let input = SecureInput.shared
        let oldEnable = input.enableHook
        let oldDisable = input.disableHook
        let oldActive = input.isAppActive
        input.enableHook = { noErr }
        input.disableHook = { noErr }
        input.isAppActive = { true }
        defer {
            input.enableHook = oldEnable
            input.disableHook = oldDisable
            input.isAppActive = oldActive
        }
        input.setGlobal(false)
        let window = makeFocusWindow()
        let view = makeView()
        defer {
            view.passwordInput = false
            view.destroySurface()
        }
        window.contentView?.addSubview(view)
        #expect(window.makeFirstResponder(view))

        view.passwordInput = true
        #expect(!input.enabled)

        window.setKeyForTest(true)
        #expect(input.enabled)

        window.setKeyForTest(false)
        #expect(window.firstResponder === view)
        #expect(!input.enabled)

        window.setKeyForTest(true)
        #expect(input.enabled)
    }

    // MARK: - Context-menu scroll navigation

    private typealias Snapshot = GhosttyTerminalNSView.ScrollbarSnapshot

    @Test
    func scrollNavigation_disablesBothActionsWithoutScrollbackGeometry() {
        // Alt screen (total == len) and a snapshot whose viewport is larger than
        // the buffer both mean "no scrollback"; neither may underflow.
        for snapshot in [Snapshot(total: 24, offset: 0, len: 24), Snapshot(total: 24, offset: 10, len: 30)] {
            #expect(!snapshot.hasScrollback)
            #expect(snapshot.maxScrollableRow == 0)
            #expect(!snapshot.canScrollUp)
            #expect(!snapshot.canScrollDown)
        }
    }

    @Test
    func scrollNavigation_enablesOnlyAvailableDirectionsAtTheBoundaries() {
        let top = Snapshot(total: 100, offset: 0, len: 24)
        #expect(top.maxScrollableRow == 76)
        #expect(!top.canScrollUp)
        #expect(top.canScrollDown)

        let bottom = Snapshot(total: 100, offset: 76, len: 24)
        #expect(bottom.canScrollUp)
        #expect(!bottom.canScrollDown)
    }

    @Test
    func scrollNavigation_enablesBothActionsBetweenTheBoundaries() {
        let middle = Snapshot(total: 100, offset: 32, len: 24)
        #expect(middle.canScrollUp)
        #expect(middle.canScrollDown)
    }

    // MARK: - Interaction

    /// A modifier key alone is not input to the pane. After Escape closes
    /// the palette, the pane has the focus, and the ⌘ of the next palette
    /// chord comes to it first. That key must not post
    /// `.paneUserInteraction`, which collapses the sidebar's set of rows
    /// (`AppState.collapseSidebarSelection(in:)`) before the palette
    /// records its target. A typed key still posts it.
    @Test
    func a_modifier_key_alone_does_not_collapse_the_sidebar_set() throws {
        let view = makeView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: true)
        window.contentView?.addSubview(view)
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        pane.connectViewCallbacks(view)
        let posts = PostCounter()
        let token = NotificationCenter.default.addObserver(forName: .paneUserInteraction, object: window, queue: nil) { _ in
            posts.posted += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let command = try #require(NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: .command,
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: 55
        ))
        view.flagsChanged(with: command)
        #expect(posts.posted == 0, "the ⌘ of a chord is not input to the pane")

        view.onInteraction?()
        #expect(posts.posted == 1, "a typed key or a click still collapses the set")
    }

    // MARK: - The surface of the test host

    /// In the unit-test host, a view with a size in a window gets a surface
    /// with no pty and no process (issue 1318). On macOS, libghostty starts
    /// a shell or a command through `/usr/bin/login`, so the test looks for
    /// a child of the test host with that path.
    @Test
    func a_surface_of_the_test_host_starts_no_login() async throws {
        #expect(!GhosttyTerminalNSView.surfacesRunProcesses)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 200),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = makeView()
        defer { view.destroySurface() }
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        window.contentView?.addSubview(view)
        try #require(view.surface != nil)

        // A login starts in a few milliseconds. Look for 1 s.
        let clock = ContinuousClock()
        let end = clock.now + .seconds(1)
        var logins: Set<pid_t> = []
        while clock.now < end {
            logins.formUnion(Self.loginChildren())
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(logins.isEmpty, "a surface of the test host started a login: \(logins)")
    }

    /// The child processes of the test host that run `/usr/bin/login`.
    private static func loginChildren() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 512)
        let size = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let count = Int(proc_listchildpids(getpid(), &pids, size))
        guard count > 0 else { return [] }
        return pids.prefix(min(count, pids.count)).filter { pid in
            ProcessInspector.executablePath(pid: pid) == "/usr/bin/login"
        }
    }

    // MARK: - IME composition state

    private func makeView() -> GhosttyTerminalNSView {
        GhosttyTerminalNSView(
            paneID: UUID(),
            workingDirectory: "/tmp",
            sessionName: "marked-text-test"
        )
    }

    /// AppKit can still have the input context of the old window at the first
    /// keys after a change of the key window. Its view then types them too.
    @Test
    func a_key_uses_the_input_context_of_its_own_view() {
        final class Context: NSTextInputContext {
            var activations = 0
            override func activate() {
                activations += 1
            }
        }
        let old = Context(client: makeView())
        let own = Context(client: makeView())
        GhosttyTerminalNSView.take(own, current: old)
        #expect(own.activations == 1)
        GhosttyTerminalNSView.take(own, current: own)
        #expect(own.activations == 1)
        #expect(old.activations == 0)
    }

    /// The mirror has to track AppKit's calls even with no surface attached —
    /// it used to be gated on one, so a composition begun before the surface
    /// existed read as not-composing.
    @Test
    func markedText_tracksCompositionWithoutASurface() {
        let view = makeView()
        #expect(!view.hasMarkedText())

        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))

        #expect(view.hasMarkedText())
        #expect(view.markedRange() == NSRange(location: 0, length: 1))
    }

    /// `unmarkText` was gated on a surface too — the damaging direction, since
    /// a stranded range makes `keyDown` drop every unmodified key.
    @Test
    func markedText_unmarkClearsWithoutASurface() {
        let view = makeView()
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.hasMarkedText())

        view.unmarkText()

        #expect(!view.hasMarkedText())
        #expect(view.markedRange() == NSRange(location: NSNotFound, length: 0))
    }

    /// An empty commit is how some input sources abandon a composition, and it
    /// bailed out ahead of the clear.
    @Test
    func markedText_emptyCommitEndsTheComposition() {
        let view = makeView()
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.hasMarkedText())

        view.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))

        #expect(!view.hasMarkedText())
    }

    /// Focus leaving mid-composition is the path with no AppKit guarantee of an
    /// `unmarkText`, and the one that left a pane unable to type.
    @Test
    func markedText_focusLossAbandonsTheComposition() {
        let view = makeView()
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.hasMarkedText())

        _ = view.resignFirstResponder()

        #expect(!view.hasMarkedText())
    }

    /// A destroyed surface has nowhere to commit, so the preedit must not
    /// outlive it into a reattached surface.
    @Test
    func markedText_surfaceTeardownAbandonsTheComposition() {
        let view = makeView()
        view.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.hasMarkedText())

        view.destroySurface()

        #expect(!view.hasMarkedText())
    }

    // MARK: - Command chords under a non-Latin layout

    /// Whether ghostty's default keybinds claim ⌘ on `keyCode`, sent the way
    /// `performKeyEquivalent` sends it: super, the layout's own key as the
    /// unshifted codepoint, and `text` as the key's text. Run against ghostty's
    /// real defaults, so a GhosttyKit bump that changes how a binding is found
    /// fails here rather than in a Ukrainian user's hands.
    private func defaultKeybindsClaimCommand(keyCode: UInt32, unshifted: Unicode.Scalar, text: String?) throws -> Bool {
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        ghostty_config_finalize(config)
        var ke = ghostty_input_key_s()
        ke.action = GHOSTTY_ACTION_PRESS
        ke.keycode = keyCode
        ke.mods = GHOSTTY_MODS_SUPER
        ke.consumed_mods = GHOSTTY_MODS_NONE
        ke.unshifted_codepoint = unshifted.value
        guard let text else { return ghostty_config_key_is_binding(config, ke) }
        return text.withCString { ptr in
            ke.text = ptr
            return ghostty_config_key_is_binding(config, ke)
        }
    }

    /// Under a Ukrainian layout the C and V keys type `с` and `м`, which is all
    /// libghostty had to go on — and `super+c`/`super+v` are unicode `c`/`v`,
    /// so copy and paste never fired. The Command map's letter as the key's
    /// text is what reaches them (`HotkeyRegistry.commandKeyCharacter`).
    @Test
    func commandChord_onACyrillicKey_reachesCopyAndPasteOnlyThroughItsText() throws {
        #expect(try !defaultKeybindsClaimCommand(keyCode: 8, unshifted: "\u{0441}", text: nil))
        #expect(try !defaultKeybindsClaimCommand(keyCode: 9, unshifted: "\u{043C}", text: nil))
        #expect(try defaultKeybindsClaimCommand(keyCode: 8, unshifted: "\u{0441}", text: "c"))
        #expect(try defaultKeybindsClaimCommand(keyCode: 9, unshifted: "\u{043C}", text: "v"))
        // The same chord under a US layout needs no text at all.
        #expect(try defaultKeybindsClaimCommand(keyCode: 8, unshifted: "c", text: nil))
    }

    /// The flip side, and why `isAppShortcut` names its system keys by
    /// `eventToken`: with `q` as the text, ghostty's own `super+q=quit` claims
    /// ⌘Q under a Cyrillic layout — an action Macterm leaves unhandled, so the
    /// menu bar's Quit must get the chord first.
    @Test
    func commandQ_onACyrillicKey_isGhosttysQuitOnceItCarriesItsText() throws {
        #expect(try defaultKeybindsClaimCommand(keyCode: 12, unshifted: "\u{0439}", text: "q"))
    }

    /// After a change of the Display P3 colors setting, the renderer reads a
    /// reported color's numbers in the new space, so Macterm does too.
    @Test
    func a_reported_color_keeps_its_numbers_in_the_new_color_space() throws {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "report-test")
        view.surfaceDidChangeBackgroundColor(NSColor(srgbRed: 0.1, green: 0.6, blue: 0.2, alpha: 1))

        view.readReportedColor(in: .displayP3)

        let color = try #require(view.reportedBackgroundColor)
        #expect(color.colorSpace == .displayP3)
        #expect(abs(color.redComponent - 0.1) < 0.0001)
        #expect(abs(color.greenComponent - 0.6) < 0.0001)
        #expect(abs(color.blueComponent - 0.2) < 0.0001)
    }
}

/// Counts the posts of a notification in a test.
private final class PostCounter: @unchecked Sendable {
    var posted = 0
}
