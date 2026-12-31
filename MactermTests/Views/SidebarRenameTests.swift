import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The name field of a real sidebar row (issue 1421).
@MainActor
struct SidebarRenameTests {
    enum Row: CaseIterable { case project, tab }

    /// A click on another row takes the focus from the field. The rename
    /// ends with the typed name. Without this, the row kept the plain field,
    /// which looks like the title with its marks gone.
    @Test(arguments: Row.allCases)
    func a_field_that_loses_the_focus_ends_the_rename(row: Row) async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        try await fixture.rename(row)
        fixture.sidebar.renameText = "typed"

        try fixture.focusList()
        try await wait { fixture.sidebar.renameTarget == nil }

        #expect(fixture.sidebar.renameTarget == nil)
        #expect(fixture.name(of: row) == "typed")
        #expect(fixture.window.firstResponder === fixture.outline, "the list keeps the focus that the click gave it")
    }

    /// A rename shows a hidden sidebar, so the request can come before the row.
    @Test(arguments: Row.allCases)
    func a_request_before_the_row_opens_the_field(row: Row) async throws {
        let fixture = try Fixture(requested: row)
        defer { fixture.window.close() }
        try await fixture.waitForField()
    }

    @Test
    func a_second_rename_keeps_the_text_of_the_first() async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        try await fixture.rename(.project)
        fixture.sidebar.renameText = "typed"

        fixture.state.requestTabRename(fixture.tab.id, in: fixture.windowState)
        try await wait { fixture.sidebar.isRenaming(.tab(fixture.tab.id)) }

        #expect(fixture.sidebar.isRenaming(.tab(fixture.tab.id)))
        #expect(fixture.name(of: .project) == "typed")
    }

    /// The row of a closed project is not in the sidebar, so no field opened,
    /// and the typed name ran in the shell (issue 1472).
    @Test(arguments: Row.allCases)
    func a_rename_opens_the_closed_projects_above_the_row(row: Row) async throws {
        let fixture = try Fixture(closed: true)
        defer { fixture.window.close() }
        try await fixture.rename(row)
        #expect(fixture.sidebar.isRenaming(fixture.target(of: row)))
    }

    /// A row that is scrolled out of view has no cell.
    @Test(arguments: Row.allCases)
    func a_rename_scrolls_to_a_row_out_of_view(row: Row) async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        for index in 0 ..< 80 {
            _ = try #require(fixture.store.create(name: "p\(index)", path: ""))
        }
        try await wait { (fixture.outline?.numberOfRows ?? 0) > 80 }
        let outline = try #require(fixture.outline)
        outline.scrollRowToVisible(outline.numberOfRows - 1)
        try await wait { outline.view(atColumn: 0, row: 1, makeIfNecessary: false) == nil }
        try #require(outline.view(atColumn: 0, row: 1, makeIfNecessary: false) == nil)

        try await fixture.rename(row)
        #expect(fixture.sidebar.isRenaming(fixture.target(of: row)))
    }

    /// The row is clear of the edges, and the row of its project shows too
    /// (UI review 1489).
    @Test(arguments: [false, true])
    func a_row_that_a_rename_scrolls_to_shows_with_its_project(isBelow: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        let others = try (0 ..< 80).map { try #require(fixture.store.create(name: "p\($0)", path: "")).id }
        if isBelow { fixture.store.reorder(parent: nil, ids: others + [fixture.parent.id]) }
        try await wait { (fixture.outline?.numberOfRows ?? 0) > 80 }
        let outline = try #require(fixture.outline)
        outline.scrollRowToVisible(isBelow ? 0 : outline.numberOfRows - 1)
        let row = try #require(fixture.sidebar.orderedItems.firstIndex { $0.isTab })
        try await wait { outline.view(atColumn: 0, row: row, makeIfNecessary: false) == nil }
        try #require(outline.view(atColumn: 0, row: row, makeIfNecessary: false) == nil)

        try await fixture.rename(.tab)
        /// The insets of the sidebar can come after the field, and the rows
        /// can get a new outline view. The row must be clear in the end.
        func clear() -> ClosedRange<CGFloat>? {
            guard let scroll = fixture.outline?.enclosingScrollView else { return nil }
            let clip = scroll.contentView.bounds
            return clip.minY + scroll.contentInsets.top ... clip.maxY - scroll.contentInsets.bottom
        }
        func bothRows() -> NSRect? {
            fixture.outline.map { $0.rect(ofRow: row - 1).union($0.rect(ofRow: row)) }
        }
        try await wait {
            guard let clear = clear(), let rows = bothRows() else { return false }
            return clear.contains(rows.minY) && clear.contains(rows.maxY)
        }
        let edges = try #require(clear())
        let rows = try #require(bothRows())
        #expect(edges.contains(rows.minY))
        #expect(edges.contains(rows.maxY))
    }

    /// The keys come before the field, some of them in the queue at the
    /// request. The field gets them all, in their order (UI review 1489).
    @Test(arguments: Row.allCases)
    func the_field_gets_the_keys_typed_before_it_opens(row: Row) async throws {
        let fixture = try Fixture(closed: true)
        defer { fixture.window.close() }
        let terminal = fixture.addTerminal()
        try #require(fixture.window.makeFirstResponder(terminal))

        fixture.request(row)
        try fixture.type("touch x\r")
        #expect(fixture.sidebar.renameTarget == nil, "the field is not there yet")
        try await wait { fixture.name(of: row) == "touch x" }
        #expect(fixture.name(of: row) == "touch x")
        #expect(fixture.sidebar.renameTarget == nil)
    }

    /// ghostty's `prompt_surface_title`: the next key can come before the
    /// next turn of the main queue, and must not reach the shell.
    @Test
    func a_key_right_after_the_keybind_goes_to_the_field() async throws {
        let fixture = try Fixture(closed: true)
        defer { fixture.window.close() }
        let terminal = fixture.addTerminal()
        try #require(fixture.window.makeFirstResponder(terminal))
        let paneID = try #require(fixture.tab.focusedPaneID)

        fixture.state.renameTab(containing: paneID, projectID: fixture.project.id, in: fixture.window)
        #expect(fixture.window.firstResponder === terminal, "libghostty still handles the key")
        #expect(try fixture.router.dispatch(#require(fixture.key("t"))))
        try fixture.type("ouch x\r")
        try await wait { fixture.tab.customTitle != nil }
        #expect(fixture.tab.customTitle == "touch x")
    }

    @Test
    func the_field_stays_open_with_the_letters_typed_before_it() async throws {
        let fixture = try Fixture(closed: true)
        defer { fixture.window.close() }
        fixture.request(.project)
        try fixture.type("ab")
        try await fixture.waitForField()
        try fixture.type("cd")
        try await wait { fixture.sidebar.renameText == "abcd" }
        #expect(fixture.sidebar.renameText == "abcd")
        #expect(fixture.sidebar.isRenaming(.project(fixture.project.id)))
    }

    /// What comes after the Escape goes to no other view.
    @Test
    func an_escape_typed_before_the_field_cancels_the_rename() async throws {
        let fixture = try Fixture(closed: true)
        defer { fixture.window.close() }
        fixture.request(.project)
        try fixture.type("ab\u{1B}cd")
        try await wait { fixture.sidebar.renameTarget == nil && fixture.sidebar.renameRequest == nil }
        #expect(fixture.sidebar.renameTarget == nil)
        #expect(fixture.name(of: .project) == "admin")
    }

    /// The menu of a row in a window behind: the keys can still name the
    /// window that was key before.
    @Test
    func a_key_that_names_the_other_window_goes_to_the_field_of_the_key_window() throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        let hold = fixture.state.renameKeys
        let other = fixture.host(WindowState())
        defer { other.close() }
        let key = try #require(fixture.key("a", in: other))
        #expect(hold.handle(key) == .passThrough)
        fixture.request(.tab)
        #expect(try hold.handle(#require(fixture.key("a"))) == .handled)
        #expect(hold.handle(key) == .passThrough, "a window that is not key keeps its own keys")
        #expect(try hold.handle(#require(fixture.key("w", modifiers: .command))) == .passThrough)
    }

    /// The first field ends with its own text, and the keys go to the second.
    @Test
    func a_second_rename_gets_its_own_keys() async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        try await fixture.rename(.project)
        fixture.request(.tab)
        try fixture.type("second\r")
        try await wait { fixture.name(of: .tab) == "second" }
        #expect(fixture.name(of: .tab) == "second")
        #expect(fixture.name(of: .project) == "admin")
    }

    /// The first field is still open at the request.
    @Test
    func a_second_rename_of_the_same_row_gets_its_keys() async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        try await fixture.rename(.tab)
        fixture.request(.tab)
        try fixture.type("again\r")
        try await wait { fixture.name(of: .tab) == "again" }
        #expect(fixture.name(of: .tab) == "again")
    }

    /// The first field reports the loss of its focus after the second rename
    /// began.
    @Test(arguments: Row.allCases)
    func a_rename_after_a_rename_that_ended_gets_its_keys(row: Row) async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        for name in ["first", "second"] {
            fixture.request(row)
            try fixture.type(name + "\r")
            try await wait { fixture.name(of: row) == name }
            #expect(fixture.name(of: row) == name)
        }
    }

    /// A new field can be the first responder before SwiftUI writes its text
    /// to the model (issue 1495). The field here is AppKit's own, so that the
    /// test decides when SwiftUI reports the focus.
    @Test
    func the_keys_wait_until_the_field_reports_its_focus() async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        fixture.window.contentView = field
        let target = SidebarRenameTarget.tab(UUID())
        fixture.state.renameKeys.begin(target, of: fixture.sidebar, in: fixture.window)
        fixture.sidebar.beginRename(target, text: "")
        fixture.sidebar.renameFieldAppeared()
        #expect(fixture.window.makeFirstResponder(field))
        try fixture.type("ab")
        try await Task.sleep(for: .milliseconds(200))
        #expect(field.stringValue.isEmpty)

        fixture.sidebar.renameFieldTookFocus()
        try await wait { field.stringValue == "ab" }
        #expect(field.stringValue == "ab")
        fixture.sidebar.discardRename()
    }

    /// The first field still has the focus while the second request waits.
    @Test
    func the_keys_do_not_go_to_the_field_of_the_rename_before() async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        fixture.window.contentView = field
        let target = SidebarRenameTarget.tab(UUID())
        fixture.sidebar.beginRename(target, text: "")
        fixture.sidebar.renameFieldTookFocus()
        #expect(fixture.window.makeFirstResponder(field))

        fixture.state.renameKeys.begin(target, of: fixture.sidebar, in: fixture.window)
        fixture.sidebar.requestRename(target)
        try fixture.type("ab")
        try await Task.sleep(for: .milliseconds(200))
        #expect(field.stringValue.isEmpty)

        fixture.sidebar.beginRename(target, text: "")
        fixture.sidebar.renameFieldTookFocus()
        try await wait { field.stringValue == "ab" }
        #expect(field.stringValue == "ab")
        fixture.sidebar.discardRename()
    }

    /// The first text field of the app can stop the main thread for longer
    /// than the limit.
    @Test
    func a_stop_of_the_main_thread_does_not_use_up_the_limit() async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        fixture.window.contentView = field
        let target = SidebarRenameTarget.tab(UUID())
        fixture.state.renameKeys.begin(target, of: fixture.sidebar, in: fixture.window, wait: 0.3)
        fixture.sidebar.beginRename(target, text: "")
        fixture.sidebar.renameFieldAppeared()
        #expect(fixture.window.makeFirstResponder(field))
        try fixture.type("ab")
        usleep(350_000)
        try await Task.sleep(for: .milliseconds(30))
        fixture.sidebar.renameFieldTookFocus()
        try await wait { field.stringValue == "ab" }
        #expect(field.stringValue == "ab")
        fixture.sidebar.discardRename()
    }

    /// No field opens: the keys go, and later keys are not kept.
    @Test
    func keys_with_no_field_go_at_the_limit() async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        let hold = RenameKeyHold()
        let missing = SidebarRenameTarget.tab(UUID())
        hold.begin(missing, of: fixture.sidebar, in: fixture.window, wait: 0.1)
        fixture.sidebar.requestRename(missing, wait: 60)
        let key = try #require(fixture.key("a"))
        #expect(hold.handle(key) == .handled)
        try await wait { hold.handle(key) == .passThrough }
        #expect(hold.handle(key) == .passThrough)
    }

    /// The field comes some frames after the key. What the user types in that
    /// time must not go to the shell.
    @Test
    func the_terminal_gives_up_the_keys_at_the_request() async throws {
        let fixture = try Fixture(closed: true)
        defer { fixture.window.close() }
        let terminal = fixture.addTerminal()
        try #require(fixture.window.makeFirstResponder(terminal))

        fixture.state.requestTabRename(fixture.tab.id, in: fixture.windowState)
        #expect(fixture.window.firstResponder === fixture.window)
        #expect(fixture.sidebar.holdsKeysForRename)

        try await fixture.waitForField()
        #expect(fixture.sidebar.isRenaming(.tab(fixture.tab.id)))
    }

    /// No row takes the request. A pane that renders in that time does not
    /// take the keys, and the pane gets them back at the end.
    @Test
    func a_pane_gets_the_keys_back_only_when_the_request_goes() async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        fixture.windowState.activeProjectID = fixture.project.id
        let pane = try #require(fixture.tab.focusedPane)
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(fixture.windowState.id))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        surface.content.ensureView()
        let view = try #require(surface.contentView)
        fixture.window.contentView?.addSubview(view)
        FocusRestoration.restoreFocusWhenAttached(surface)
        try await wait { fixture.window.firstResponder is GhosttyTerminalNSView }
        try #require(fixture.window.firstResponder is GhosttyTerminalNSView)

        fixture.state.requestTabRename(UUID(), in: fixture.windowState)
        FocusRestoration.restoreFocusWhenAttached(surface)
        FocusRestoration.restoreFocus(to: pane.id, in: fixture.tab.splitRoot, window: fixture.window)
        try await Task.sleep(for: .milliseconds(300))
        #expect(fixture.window.firstResponder === fixture.window)

        try await wait { fixture.window.firstResponder is GhosttyTerminalNSView }
        #expect(fixture.window.firstResponder is GhosttyTerminalNSView)
    }

    /// The other window shows the same tab, and its sidebar has the row.
    @Test
    func a_rename_opens_the_field_in_its_own_window_only() async throws {
        let fixture = try Fixture(closed: true)
        defer { fixture.window.close() }
        let other = WindowState()
        other.expandedRows = [fixture.parent.id, fixture.project.id]
        let otherWindow = fixture.host(other)
        defer { otherWindow.close() }
        try await wait { other.sidebar.orderedItems.contains { $0.isTab } }
        try #require(other.sidebar.orderedItems.contains { $0.isTab })

        let paneID = try #require(fixture.tab.focusedPaneID)
        fixture.state.renameTab(containing: paneID, projectID: fixture.project.id, in: fixture.window)
        try await fixture.waitForField()
        #expect(fixture.sidebar.isRenaming(.tab(fixture.tab.id)))
        #expect(other.sidebar.renameTarget == nil)
        #expect(other.sidebar.renameRequest == nil)
    }

    @Test
    func a_request_that_no_row_takes_goes_and_opens_no_field_later() async throws {
        let fixture = try Fixture(closed: true)
        defer { fixture.window.close() }
        try await wait { (fixture.outline?.numberOfRows ?? 0) > 0 }
        var dropped = false
        fixture.sidebar.requestRename(.tab(fixture.tab.id), wait: 0.1) { dropped = true }
        try await wait { dropped }
        #expect(dropped)
        #expect(fixture.sidebar.renameRequest == nil)
        #expect(!fixture.sidebar.holdsKeysForRename)

        fixture.windowState.expandedRows = [fixture.parent.id, fixture.project.id]
        try await wait { (fixture.outline?.numberOfRows ?? 0) > 2 }
        try #require((fixture.outline?.numberOfRows ?? 0) > 2)
        try await Task.sleep(for: .milliseconds(300))
        #expect(fixture.sidebar.renameTarget == nil)
        #expect(!(fixture.window.firstResponder is NSTextView))
    }

    /// The CLI can rename the project while the field is open.
    @Test
    func a_field_with_no_change_does_not_write_the_old_name() async throws {
        let fixture = try Fixture()
        defer { fixture.window.close() }
        try await fixture.rename(.project)
        fixture.store.rename(id: fixture.project.id, to: "backend")

        try fixture.focusList()
        try await wait { fixture.sidebar.renameTarget == nil }

        #expect(fixture.sidebar.renameTarget == nil)
        #expect(fixture.name(of: .project) == "backend")
    }

    @MainActor
    private struct Fixture {
        let state = TestModel.appState()
        let router = KeyRouter()
        let store: ProjectStore
        let windowState = WindowState()
        let project: Project
        let tab: TerminalTab
        let window: NSWindow
        /// The project that has `project` in it.
        let parent: Project

        var sidebar: SidebarPresentationState { windowState.sidebar }

        var outline: SidebarOutlineView? {
            window.contentView?.layoutSubtreeIfNeeded()
            return Self.outline(in: window.contentView)
        }

        /// `requested`: a row whose rename is asked for before the sidebar is there.
        /// `closed`: the project and its parent are closed.
        init(requested: Row? = nil, closed: Bool = false) throws {
            state.renameKeys.router = router
            router.register(state.renameKeys)
            store = TestModel.projectStore(state)
            parent = try #require(store.create(name: "parent", path: ""))
            let project = try #require(store.create(name: "admin", path: "/tmp", parent: parent.id))
            self.project = project
            let tabID = try #require(state.createTab(projectID: project.id, projectPath: project.path))
            tab = try #require(state.model.tabs(of: project.id).first { $0.id == tabID })
            if !closed { windowState.expandedRows = [parent.id, project.id] }
            switch requested {
            case .project: state.requestProjectRename(project.id, in: windowState)
            case .tab: state.requestTabRename(tabID, in: windowState)
            case nil: break
            }
            window = Self.host(windowState, state: state, store: store)
        }

        /// A window with the sidebar of `windowState`.
        func host(_ windowState: WindowState) -> NSWindow {
            Self.host(windowState, state: state, store: store)
        }

        private static func host(_ windowState: WindowState, state: AppState, store: ProjectStore) -> NSWindow {
            let window = KeyWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 600),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            _ = state.canonicalWindowState(for: window, proposed: windowState)
            window.contentView = NSHostingView(
                rootView: SidebarContent(presentation: windowState.sidebar, isInteractive: true)
                    .environment(state)
                    .environment(windowState)
                    .environment(store)
            )
            // Not 0: the rows refuse the keys in a window that does not show.
            window.alphaValue = 0.01
            window.orderFrontRegardless()
            return window
        }

        /// A terminal view with no surface, beside the rows.
        func addTerminal() -> GhosttyTerminalNSView {
            let terminal = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "sidebar-rename-test")
            terminal.holdSurfaceCreation()
            window.contentView?.addSubview(terminal)
            return terminal
        }

        func request(_ row: Row) {
            switch row {
            case .project: state.requestProjectRename(project.id, in: windowState)
            case .tab: state.requestTabRename(tab.id, in: windowState)
            }
        }

        /// Presses the key of each character. The test host has no key
        /// window, so `NSApp.sendEvent` does not reach the window.
        func type(_ text: String) throws {
            for character in text {
                let key = try #require(key(String(character)))
                if !router.dispatch(key) { window.sendEvent(key) }
            }
        }

        func key(_ characters: String, modifiers: NSEvent.ModifierFlags = [], in other: NSWindow? = nil) -> NSEvent? {
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: (other ?? window).windowNumber,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: characters == "\r" ? 36 : characters == "\u{1B}" ? 53 : 0
            )
        }

        func target(of row: Row) -> SidebarRenameTarget {
            switch row {
            case .project: .project(project.id)
            case .tab: .tab(tab.id)
            }
        }

        /// Opens the field of the row and waits until it has the focus.
        func rename(_ row: Row) async throws {
            try await wait { (outline?.numberOfRows ?? 0) > 0 }
            request(row)
            try await waitForField()
        }

        func waitForField() async throws {
            try await wait {
                window.contentView?.layoutSubtreeIfNeeded()
                return window.firstResponder is NSTextView
            }
            try #require(window.firstResponder is NSTextView)
        }

        func focusList() throws {
            #expect(try window.makeFirstResponder(#require(outline)))
        }

        func name(of row: Row) -> String? {
            switch row {
            case .project: store.projects.first { $0.id == project.id }?.name
            case .tab: tab.customTitle
            }
        }

        private static func outline(in view: NSView?) -> SidebarOutlineView? {
            guard let view else { return nil }
            if let outline = view as? SidebarOutlineView { return outline }
            return view.subviews.lazy.compactMap { outline(in: $0) }.first
        }
    }

    /// The test host is not the active app, so no window becomes key.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }
}

@MainActor
private func wait(_ condition: () -> Bool) async throws {
    for _ in 0 ..< 250 where !condition() {
        try await Task.sleep(for: .milliseconds(20))
    }
}
