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
            window.alphaValue = 0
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

        func target(of row: Row) -> SidebarRenameTarget {
            switch row {
            case .project: .project(project.id)
            case .tab: .tab(tab.id)
            }
        }

        /// Opens the field of the row and waits until it has the focus.
        func rename(_ row: Row) async throws {
            try await wait { (outline?.numberOfRows ?? 0) > 0 }
            switch row {
            case .project: state.requestProjectRename(project.id, in: windowState)
            case .tab: state.requestTabRename(tab.id, in: windowState)
            }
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
