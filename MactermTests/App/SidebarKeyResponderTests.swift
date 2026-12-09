import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// Return and Cmd-Delete on the real sidebar (Ethan in UI review 0822 of
/// PR 1100). The sidebar is in a window that the test does not show. A
/// click is a mouse event to the window, and a key goes through
/// `NSApp.sendEvent`, so that the router's monitor and the responders see
/// it as they see a key of the user. Each test runs with the `List` and
/// with the outline view (`Preferences.sidebarOutline`).
@MainActor
@Suite(.serialized)
struct SidebarKeyResponderTests {
    /// A window that counts as key while the test app is not active.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var canBecomeKey: Bool { true }

        /// Each change of the first responder and its callers, for the
        /// message of a failed check. CI's Unit job left the window with no
        /// key view after a click on the project row, and only there.
        var responderTrace: [String] = []

        override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
            let before = firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            let result = super.makeFirstResponder(responder)
            let asked = responder.map { String(describing: type(of: $0)) } ?? "nil"
            let after = firstResponder.map { String(describing: type(of: $0)) } ?? "nil"
            let callers = Thread.callStackSymbols.dropFirst(1).prefix(14)
                .map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).prefix(1).joined() }
                .joined(separator: " < ")
            responderTrace.append("\(before) -> ask \(asked) -> \(after) (\(result)) by \(callers)")
            return result
        }
    }

    @MainActor
    private struct Harness {
        let state: AppState
        let store: ProjectStore
        let project: Project
        let windowState: WindowState
        let window: NSWindow
        let router: KeyRouter
        let responder: SidebarKeyResponder
        let outline: NSOutlineView
        let usesOutline: Bool

        func close() {
            router.uninstall()
            window.close()
            Preferences.defaults.removeObject(forKey: Preferences.Keys.sidebarOutline.name)
            Preferences.defaults.removeObject(forKey: Preferences.Keys.showNewProjectButton.name)
        }

        var sidebarHasKeys: Bool { window.firstResponder === outline }

        var tabID: UUID? { state.model.tabs(of: project.id).first?.id }
    }

    /// The project "admin" with its first tab, in the sidebar of a window.
    private func makeHarness(outlineSidebar: Bool) async throws -> Harness {
        Preferences.defaults.set(outlineSidebar, forKey: Preferences.Keys.sidebarOutline.name)
        // The footer's button takes no part, and it must not cover a row.
        Preferences.defaults.set(false, forKey: Preferences.Keys.showNewProjectButton.name)
        let state = TestModel.appState()
        let store = TestModel.projectStore(state)
        store.onAdd = { [weak state] in state?.projectAdded($0) }
        let project = try #require(store.create(name: "admin", path: "/tmp"))
        state.selectProject(project)
        let window = KeyWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState(activeProjectID: project.id))
        windowState.expandedRows.insert(project.id)
        window.contentView = NSHostingView(
            rootView: SidebarContent(presentation: windowState.sidebar, isInteractive: true)
                .environment(state)
                .environment(windowState)
                .environment(store)
        )
        window.alphaValue = 0
        window.orderFrontRegardless()
        let router = KeyRouter()
        let responder = SidebarKeyResponder(appState: state, projectStore: store)
        router.register(responder)
        router.install()
        await settle { Self.outline(in: window.contentView) != nil }
        let outline = try #require(Self.outline(in: window.contentView), "the sidebar has its rows")
        await settle { outline.numberOfRows >= 2 }
        return Harness(
            state: state, store: store, project: project, windowState: windowState, window: window,
            router: router, responder: responder, outline: outline, usesOutline: outlineSidebar
        )
    }

    private func settle(_ isDone: () -> Bool) async {
        for _ in 0 ..< 100 where !isDone() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func outline(in view: NSView?) -> NSOutlineView? {
        guard let view else { return nil }
        if let outline = view as? NSOutlineView { return outline }
        return view.subviews.lazy.compactMap { outline(in: $0) }.first
    }

    /// A click on `row`. In the `List`, a mouse event on the title, where
    /// the row selects itself in our code (`InlineRenameClickTarget`). In
    /// the outline view, AppKit's click loop does not run in a window that
    /// is not on screen, so the test selects the row as that loop does
    /// (`selectRowIndexes`, which tells the delegate).
    private func click(row: Int, in h: Harness) {
        if h.usesOutline {
            h.outline.selectRowIndexes([row], byExtendingSelection: false)
            return
        }
        let rect = h.outline.rect(ofRow: row)
        let point = h.outline.convert(NSPoint(x: rect.minX + 70, y: rect.midY), to: nil)
        if let window = h.window as? KeyWindow, let content = window.contentView {
            let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
            let chain = sequence(first: hit, next: { $0?.superview }).prefix(5)
                .map { $0.map { String(describing: type(of: $0)) } ?? "nil" }.joined(separator: " < ")
            window.responderTrace.append(
                "  row \(row) of \(h.outline.numberOfRows), rect \(rect), level \(h.outline.level(forRow: row)), "
                    + "selected \(h.outline.selectedRowIndexes.map(\.self)), hits \(chain)"
            )
        }
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )
        }
        // Both events go through the event queue, as a click of the user
        // does, so that `NSApp.currentEvent` is the click while the row
        // acts on it. The gesture environment can hold the mouse-down
        // back, and a mouse-up in the queue before it lets the table's own
        // tracking wait forever. The mouse-up therefore comes later, from
        // another thread.
        if let down = event(.leftMouseDown) { NSApp.postEvent(down, atStart: false) }
        if let up = event(.leftMouseUp) {
            nonisolated(unsafe) let up = up
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { NSApp.postEvent(up, atStart: false) }
        }
    }

    /// Clicks the rows until one selects `item`, and waits for the window.
    private func select(_ item: SidebarItem, in h: Harness) async throws {
        (h.window as? KeyWindow)?.responderTrace.append("select \(item)")
        for row in 0 ..< h.outline.numberOfRows {
            (h.window as? KeyWindow)?.responderTrace.append("click row \(row)")
            click(row: row, in: h)
            await settle { h.windowState.sidebar.selection == [item] }
            (h.window as? KeyWindow)?.responderTrace.append(
                "  then selection \(h.windowState.sidebar.selection), outline selected \(h.outline.selectedRowIndexes.map(\.self))"
            )
            if h.windowState.sidebar.selection == [item] { break }
        }
        try #require(h.windowState.sidebar.selection == [item], "a click selects \(item)")
        // Past the sidebar's second look for the keys (`SidebarKeyFocus`).
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func keyEvent(
        _ keyCode: UInt16,
        _ characters: String,
        _ flags: NSEvent.ModifierFlags,
        repeats: Bool,
        in h: Harness
    ) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: h.window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: repeats, keyCode: keyCode
        )
    }

    /// A key press and its release, through the application.
    private func press(_ keyCode: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], repeats: Bool = false, in h: Harness) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: h.window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters, isARepeat: repeats && type == .keyDown, keyCode: keyCode
            )
            else { continue }
            NSApp.sendEvent(event)
        }
    }

    private func commandDelete(repeats: Bool = false, in h: Harness) {
        press(51, "\u{7f}", .command, repeats: repeats, in: h)
    }

    @Test(arguments: [false, true])
    func cmd_delete_on_a_clicked_project_row_removes_the_project(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        try await select(.project(h.project.id), in: h)
        #expect(h.sidebarHasKeys, "a click on the row gives the sidebar the keys")

        commandDelete(in: h)
        await settle { h.store.projects.isEmpty }
        #expect(h.store.projects.isEmpty)
    }

    @Test(arguments: [false, true])
    func a_click_on_a_tab_row_keeps_the_keys_in_the_sidebar(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        let tabID = try #require(h.tabID)
        let paneID = try #require(h.state.model.tab(tabID)?.focusedPaneID)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)

        #expect(h.sidebarHasKeys)
        #expect(FocusRestoration.sidebarKeepsKeys(over: paneID, in: h.window), "the pane's render leaves the keys")
    }

    @Test(arguments: [false, true])
    func return_on_a_clicked_tab_row_renames_the_tab(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        let tabID = try #require(h.tabID)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)

        press(36, "\r", in: h)
        await settle { h.windowState.sidebar.renameTarget != nil }
        #expect(h.windowState.sidebar.renameTarget == .tab(tabID))
    }

    @Test(arguments: [false, true])
    func cmd_delete_on_a_clicked_tab_row_closes_the_tab(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        let tabID = try #require(h.tabID)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)

        commandDelete(in: h)
        await settle { h.state.model.tab(tabID) == nil }
        #expect(h.state.model.tab(tabID) == nil)
        #expect(h.store.projects.map(\.id) == [h.project.id], "the project stays")
    }

    @Test(arguments: [false, true])
    func delete_alone_removes_nothing(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        try await select(.project(h.project.id), in: h)

        press(51, "\u{7f}", in: h)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(h.store.projects.map(\.id) == [h.project.id])
    }

    @Test(arguments: [false, true])
    func cmd_shift_delete_removes_nothing(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        try await select(.project(h.project.id), in: h)

        press(51, "\u{7f}", [.command, .shift], in: h)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(h.store.projects.map(\.id) == [h.project.id])
    }

    /// A held Cmd-Delete acts once. Its repeats stay with the sidebar,
    /// also after the remove gave the keys to a pane, so that the
    /// terminal never gets them.
    @Test
    func a_held_cmd_delete_acts_once_and_keeps_its_repeats() async throws {
        let h = try await makeHarness(outlineSidebar: true)
        defer { h.close() }
        let second = try #require(h.store.create(name: "infra", path: "/tmp"))
        await settle { h.outline.numberOfRows >= 3 }
        try await select(.project(h.project.id), in: h)

        let first = try #require(keyEvent(51, "\u{7f}", .command, repeats: false, in: h))
        #expect(h.responder.handle(first) == .handled)
        await settle { !h.store.projects.contains { $0.id == h.project.id } }
        h.window.makeFirstResponder(nil)
        let repeated = try #require(keyEvent(51, "\u{7f}", .command, repeats: true, in: h))
        #expect(h.responder.handle(repeated) == .handled)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(h.store.projects.map(\.id) == [second.id])

        let next = try #require(keyEvent(51, "\u{7f}", .command, repeats: false, in: h))
        #expect(h.responder.handle(next) == .passThrough, "a new press in a pane is the terminal's")
    }

    /// A click on a row gives the sidebar the keys again after a pane
    /// took them.
    @Test(arguments: [false, true])
    func a_second_click_gives_the_keys_back(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        let tabID = try #require(h.tabID)
        try await select(.project(h.project.id), in: h)
        h.window.makeFirstResponder(nil)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)
        await settle { h.sidebarHasKeys }
        #expect(
            h.sidebarHasKeys,
            """
            a click on a tab row, first responder \(String(describing: h.window.firstResponder))
            \(((h.window as? KeyWindow)?.responderTrace ?? []).joined(separator: "\n"))
            """
        )
        h.window.makeFirstResponder(nil)
        try await select(.project(h.project.id), in: h)
        await settle { h.sidebarHasKeys }
        #expect(
            h.sidebarHasKeys,
            """
            a click on the project row, first responder \(String(describing: h.window.firstResponder))
            \(((h.window as? KeyWindow)?.responderTrace ?? []).joined(separator: "\n"))
            """
        )

        commandDelete(in: h)
        await settle { h.store.projects.isEmpty }
        #expect(h.store.projects.isEmpty)
    }

    /// The hold of a tab that the user selected ends when the selection
    /// leaves it. A later show of that tab by other means gives its pane
    /// the keys.
    @Test(arguments: [false, true])
    func the_hold_ends_when_the_selection_leaves_the_tab(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        let tabID = try #require(h.tabID)
        let paneID = try #require(h.state.model.tab(tabID)?.focusedPaneID)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)
        #expect(FocusRestoration.sidebarKeepsKeys(over: paneID, in: h.window))

        try await select(.project(h.project.id), in: h)
        #expect(!FocusRestoration.sidebarKeepsKeys(over: paneID, in: h.window))
    }

    /// A click on a row while the sidebar has the keys keeps them there
    /// (UI review 0836: the row turned grey, and no view had the keys).
    @Test(arguments: [false, true])
    func a_click_while_the_sidebar_has_the_keys_keeps_them(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        let tabID = try #require(h.tabID)
        try await select(.project(h.project.id), in: h)
        #expect(h.sidebarHasKeys)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)
        #expect(h.sidebarHasKeys, "a click on another row")
        try await select(.project(h.project.id), in: h)
        #expect(h.sidebarHasKeys, "a click back")

        commandDelete(in: h)
        await settle { h.store.projects.isEmpty }
        #expect(h.store.projects.isEmpty)
    }

    /// Cmd-1 to the tab that the sidebar selected gives its pane the keys,
    /// also when that tab shows already (UI review 0836).
    @Test(arguments: [false, true])
    func cmd_1_to_the_shown_tab_gives_its_pane_the_keys(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        let tabID = try #require(h.tabID)
        let pane = try #require(h.state.model.tab(tabID)?.splitRoot.allPanes().first)
        let view = SurfaceRegistry.shared.ensureView(of: pane)
        h.window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)
        #expect(h.sidebarHasKeys)

        h.state.selectTabByIndex(0, projectID: h.project.id)
        await settle { h.window.firstResponder === view }
        #expect(h.window.firstResponder === view)
        #expect(!FocusRestoration.sidebarKeepsKeys(over: pane.id, in: h.window))
    }

    /// Cmd-Delete on a tab selects the row after it, not a tab that the
    /// model picks, and the sidebar keeps the keys (UI review 0836: the
    /// first of four tabs went, and the last tab was selected).
    @Test(arguments: [false, true])
    func cmd_delete_selects_the_next_row(outlineSidebar: Bool) async throws {
        let h = try await makeHarness(outlineSidebar: outlineSidebar)
        defer { h.close() }
        for _ in 0 ..< 3 {
            _ = h.state.createTab(projectID: h.project.id, projects: h.store.projects, focus: false)
        }
        await settle { h.outline.numberOfRows >= 5 }
        let tabs = h.state.model.tabs(of: h.project.id).map(\.id)
        try #require(tabs.count == 4)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabs[0]), in: h)

        commandDelete(in: h)
        await settle { h.state.model.tab(tabs[0]) == nil }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(h.state.model.tab(tabs[0]) == nil)
        #expect(h.windowState.sidebar.selection == [.tab(projectID: h.project.id, tabID: tabs[1])])
        #expect(h.state.selectedTab(for: h.project.id, in: h.windowState)?.id == tabs[1])
        #expect(h.sidebarHasKeys)

        press(36, "\r", in: h)
        await settle { h.windowState.sidebar.renameTarget != nil }
        #expect(h.windowState.sidebar.renameTarget == .tab(tabs[1]), "Return renames the next row")
    }

    /// The keys act only while the sidebar has them: in a pane, Return and
    /// Cmd-Delete are the terminal's.
    @Test
    func the_keys_do_nothing_while_the_sidebar_does_not_have_them() async throws {
        let h = try await makeHarness(outlineSidebar: true)
        defer { h.close() }
        try await select(.project(h.project.id), in: h)
        h.window.makeFirstResponder(nil)

        commandDelete(in: h)
        press(36, "\r", in: h)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(h.store.projects.map(\.id) == [h.project.id])
        #expect(h.windowState.sidebar.renameTarget == nil)
    }
}
