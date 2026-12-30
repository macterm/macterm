import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct SidebarRenameTests {
    enum Row: CaseIterable { case project, tab }

    /// A click on another row takes the focus from the name field (issue
    /// 1421). The rename ends with the typed name, as with Return. Without
    /// this, the row kept the plain field, which looks like the title with
    /// its marks gone.
    @Test(arguments: Row.allCases)
    func a_field_that_loses_the_focus_ends_the_rename(row: Row) async throws {
        let state = TestModel.appState()
        let store = TestModel.projectStore(state)
        let project = try #require(store.create(name: "admin", path: "/tmp"))
        let windowState = WindowState()
        windowState.expandedRows.insert(project.id)
        let tabID = try #require(state.createTab(projectID: project.id, projectPath: project.path))
        let tab = try #require(state.model.tabs(of: project.id).first { $0.id == tabID })
        let target: SidebarRenameTarget = row == .project ? .project(project.id) : .tab(tab.id)

        let window = KeyWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(
            rootView: SidebarContent(presentation: windowState.sidebar, isInteractive: true)
                .environment(state)
                .environment(windowState)
                .environment(store)
        )
        window.alphaValue = 0
        window.orderFrontRegardless()

        func outline() -> SidebarOutlineView? {
            window.contentView?.layoutSubtreeIfNeeded()
            return Self.views(SidebarOutlineView.self, in: window.contentView).first
        }
        try await wait { (outline()?.numberOfRows ?? 0) > 0 }
        windowState.sidebar.beginRename(target, text: "typed")
        try await wait {
            window.contentView?.layoutSubtreeIfNeeded()
            return window.firstResponder is NSTextView
        }

        // Another app in front does not end the rename.
        window.isKey = false
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        try await Task.sleep(for: .milliseconds(200))
        #expect(windowState.sidebar.renameTarget == target)
        window.isKey = true
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try await Task.sleep(for: .milliseconds(200))

        #expect(try window.makeFirstResponder(#require(outline())))
        try await wait { windowState.sidebar.renameTarget == nil }

        #expect(windowState.sidebar.renameTarget == nil)
        #expect(!FocusRestoration.isEditingInlineName)
        let projectName = store.projects.first { $0.id == project.id }?.name
        #expect((row == .project ? projectName : tab.customTitle) == "typed")
        #expect(window.firstResponder === outline(), "the list keeps the focus that the click gave it")
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 150 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    /// The test host is not the active app, so no window becomes key.
    private final class KeyWindow: NSWindow {
        var isKey = true
        override var isKeyWindow: Bool { isKey }
    }
}
