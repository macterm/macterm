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

        var sidebar: SidebarPresentationState { windowState.sidebar }

        var outline: SidebarOutlineView? {
            window.contentView?.layoutSubtreeIfNeeded()
            return Self.outline(in: window.contentView)
        }

        /// `requested`: a row whose rename is asked for before the sidebar is there.
        init(requested: Row? = nil) throws {
            store = TestModel.projectStore(state)
            let project = try #require(store.create(name: "admin", path: "/tmp"))
            self.project = project
            let tabID = try #require(state.createTab(projectID: project.id, projectPath: project.path))
            tab = try #require(state.model.tabs(of: project.id).first { $0.id == tabID })
            windowState.expandedRows.insert(project.id)
            switch requested {
            case .project: state.renamingProjectID = project.id
            case .tab: state.renamingTabID = tabID
            case nil: break
            }
            window = KeyWindow(
                contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 600),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(
                rootView: SidebarContent(presentation: windowState.sidebar, isInteractive: true)
                    .environment(state)
                    .environment(windowState)
                    .environment(store)
            )
            window.alphaValue = 0
            window.orderFrontRegardless()
        }

        /// Opens the field of the row and waits until it has the focus.
        func rename(_ row: Row) async throws {
            try await wait { (outline?.numberOfRows ?? 0) > 1 }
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
