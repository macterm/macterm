import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// Return and Cmd-Delete on the real sidebar (Ethan in UI review 0822 of
/// PR 1100). The sidebar is in a window that the test does not show. A
/// click is a mouse event to the window, and a key goes through
/// `NSApp.sendEvent`, so that the router's monitor and the responders see
/// it as they see a key of the user.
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

        /// The characters of the keys that came while a terminal that takes
        /// text had the keys.
        var typedInPane = ""

        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, (firstResponder as? GhosttyTerminalNSView)?.surface != nil {
                typedInPane += event.characters ?? ""
            }
            super.sendEvent(event)
        }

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

        func close() {
            router.uninstall()
            window.close()
        }

        var sidebarHasKeys: Bool { window.firstResponder === outline }

        var tabID: UUID? { state.model.tabs(of: project.id).first?.id }
    }

    /// The project "admin" with its first tab, in the sidebar of a window.
    private func makeHarness() async throws -> Harness {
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
        // Not 0: the rows refuse the keys in a window that does not show.
        window.alphaValue = 0.01
        window.orderFrontRegardless()
        let router = KeyRouter()
        let responder = SidebarKeyResponder(appState: state, projectStore: store)
        router.register(responder)
        router.install()
        // The footer's plus button comes a turn after the window, when the
        // accessory answers (`SidebarFooterAccessory`). The bar that it
        // comes in makes the rows' views again, so the outline view is the
        // one after it.
        await settle { Self.hasPlusButton(in: window.contentView) }
        await settle { Self.outline(in: window.contentView) != nil }
        let outline = try #require(Self.outline(in: window.contentView), "the sidebar has its rows")
        await settle { outline.numberOfRows >= 2 }
        return Harness(
            state: state, store: store, project: project, windowState: windowState, window: window,
            router: router, responder: responder, outline: outline
        )
    }

    private func settle(_ isDone: () -> Bool) async {
        for _ in 0 ..< 100 where !isDone() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func hasPlusButton(in view: NSView?) -> Bool {
        guard let view else { return false }
        if view is SidebarAddButton.PressButton, view.bounds.width > 0 { return true }
        return view.subviews.contains { hasPlusButton(in: $0) }
    }

    private static func outline(in view: NSView?) -> NSOutlineView? {
        guard let view else { return nil }
        if let outline = view as? NSOutlineView { return outline }
        return view.subviews.lazy.compactMap { outline(in: $0) }.first
    }

    /// A click on `row`. AppKit's click loop does not run in a window that
    /// is not on screen, so the test selects the row as that loop does
    /// (`selectRowIndexes`, which tells the delegate).
    private func click(row: Int, in h: Harness) {
        h.outline.selectRowIndexes([row], byExtendingSelection: false)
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

    /// Move Project Up and Move Project Down of the sidebar's menu move a
    /// project one place among its siblings (issue 0980). This applies at
    /// the top level and inside a project. Each item is off at the end of
    /// the level. The action goes through AppKit's `sendAction`, as a click
    /// on the item does.
    @Test
    func move_project_up_and_down_in_the_menu_move_one_place_among_siblings() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let bravo = try #require(h.store.create(name: "bravo", path: "/tmp"))
        let group = try #require(h.store.create(name: "group", path: "/tmp"))
        var inner: [String: UUID] = [:]
        for name in ["one", "two", "three"] {
            let project = try #require(h.store.create(name: name, path: "/tmp", parent: group.id))
            inner[name] = project.id
        }
        h.windowState.expandedRows.insert(group.id)
        await settle { h.outline.numberOfRows >= 8 }

        /// The menu of `id`'s row, as a right click with no other selection
        /// builds it; then the item `title` runs, when it is on.
        func run(_ title: String, on id: UUID) async throws -> Bool {
            h.windowState.sidebar.selection = [.project(id)]
            await settle {
                h.outline.selectedRowIndexes.count == 1
                    && (h.outline.item(atRow: h.outline.selectedRow) as? SidebarOutline.Entry)?.item == .project(id)
            }
            let menu = try #require(h.outline.menu)
            menu.delegate?.menuNeedsUpdate?(menu)
            let item = try #require(menu.items.first { $0.title == title }, "\(title) is in the menu")
            guard item.isEnabled else { return false }
            #expect(try NSApp.sendAction(#require(item.action), to: item.target, from: item))
            return true
        }
        func names(_ parent: UUID?) -> [String] {
            h.store.children(of: parent).map(\.name)
        }

        // The top level: admin, bravo, group.
        #expect(try await run("Move Project Up", on: bravo.id))
        await settle { names(nil) == ["bravo", "admin", "group"] }
        #expect(names(nil) == ["bravo", "admin", "group"])
        #expect(try await !run("Move Project Up", on: bravo.id), "off for the first project")
        #expect(try await !run("Move Project Down", on: group.id), "off for the last project")
        #expect(try await run("Move Project Down", on: bravo.id))
        await settle { names(nil) == ["admin", "bravo", "group"] }
        #expect(names(nil) == ["admin", "bravo", "group"])

        // Inside group: one, two, three.
        let one = try #require(inner["one"]), three = try #require(inner["three"])
        #expect(try await run("Move Project Down", on: one))
        await settle { names(group.id) == ["two", "one", "three"] }
        #expect(names(group.id) == ["two", "one", "three"])
        #expect(try await run("Move Project Up", on: three))
        await settle { names(group.id) == ["two", "three", "one"] }
        #expect(names(group.id) == ["two", "three", "one"])
        #expect(try await !run("Move Project Down", on: one), "off for the last project inside")
        #expect(names(nil) == ["admin", "bravo", "group"], "a move inside does not change the top level")
    }

    @Test
    func cmd_delete_on_a_clicked_project_row_removes_the_project() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        try await select(.project(h.project.id), in: h)
        #expect(h.sidebarHasKeys, "a click on the row gives the sidebar the keys")

        commandDelete(in: h)
        await settle { h.store.projects.isEmpty }
        #expect(h.store.projects.isEmpty)
    }

    @Test
    func a_click_on_a_tab_row_keeps_the_keys_in_the_sidebar() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let tabID = try #require(h.tabID)
        let paneID = try #require(h.state.model.tab(tabID)?.focusedPaneID)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)

        #expect(h.sidebarHasKeys)
        #expect(FocusRestoration.sidebarKeepsKeys(over: paneID, in: h.window), "the pane's render leaves the keys")
    }

    @Test
    func return_on_a_clicked_tab_row_renames_the_tab() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let tabID = try #require(h.tabID)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)

        press(36, "\r", in: h)
        await settle { h.windowState.sidebar.renameTarget != nil }
        #expect(h.windowState.sidebar.renameTarget == .tab(tabID))
    }

    @Test
    func cmd_delete_on_a_clicked_tab_row_closes_the_tab() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let tabID = try #require(h.tabID)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)

        commandDelete(in: h)
        await settle { h.state.model.tab(tabID) == nil }
        #expect(h.state.model.tab(tabID) == nil)
        #expect(h.store.projects.map(\.id) == [h.project.id], "the project stays")
    }

    @Test
    func delete_alone_removes_nothing() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        try await select(.project(h.project.id), in: h)

        press(51, "\u{7f}", in: h)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(h.store.projects.map(\.id) == [h.project.id])
    }

    @Test
    func cmd_shift_delete_removes_nothing() async throws {
        let h = try await makeHarness()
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
        let h = try await makeHarness()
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
    @Test
    func a_second_click_gives_the_keys_back() async throws {
        let h = try await makeHarness()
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
    @Test
    func the_hold_ends_when_the_selection_leaves_the_tab() async throws {
        let h = try await makeHarness()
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
    @Test
    func a_click_while_the_sidebar_has_the_keys_keeps_them() async throws {
        let h = try await makeHarness()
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
    @Test
    func cmd_1_to_the_shown_tab_gives_its_pane_the_keys() async throws {
        let h = try await makeHarness()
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
    @Test
    func cmd_delete_selects_the_next_row() async throws {
        let h = try await makeHarness()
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
        let h = try await makeHarness()
        defer { h.close() }
        try await select(.project(h.project.id), in: h)
        h.window.makeFirstResponder(nil)

        commandDelete(in: h)
        press(36, "\r", in: h)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(h.store.projects.map(\.id) == [h.project.id])
        #expect(h.windowState.sidebar.renameTarget == nil)
    }

    /// A view of the harness's tab that is in the window, as its pane is.
    private func showPane(in h: Harness) throws -> GhosttyTerminalNSView {
        let tabID = try #require(h.tabID)
        let pane = try #require(h.state.model.tab(tabID)?.splitRoot.allPanes().first)
        let view = SurfaceRegistry.shared.ensureView(of: pane)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        h.window.contentView?.addSubview(view)
        return view
    }

    private func enter(_ text: String, in h: Harness) {
        for character in text {
            press(0, String(character), in: h)
        }
    }

    /// Issue 1561: "text" and Return after a click on a project became the
    /// name of a project.
    @Test
    func text_on_a_project_row_goes_nowhere_and_its_return_renames_nothing() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let second = try #require(h.store.create(name: "infra", path: "/tmp"))
        await settle { h.outline.numberOfRows >= 3 }
        try await select(.project(h.project.id), in: h)

        enter("infra", in: h)
        press(36, "\r", in: h)
        press(48, "\t", in: h)
        press(36, "\r", in: h)
        commandDelete(in: h)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(h.windowState.sidebar.renameTarget == nil)
        #expect(h.windowState.sidebar.selection == [.project(h.project.id)], "text selects no other row")
        #expect(h.store.projects.map(\.id) == [h.project.id, second.id])
        #expect(h.sidebarHasKeys)
    }

    /// After that text, an arrow is for the rows again, also one that moves
    /// nothing.
    @Test
    func return_renames_again_after_an_arrow() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        try await select(.project(h.project.id), in: h)
        enter("a", in: h)
        press(36, "\r", in: h)
        #expect(h.windowState.sidebar.renameRequest == nil)

        press(126, "\u{F700}", [.function, .numericPad], in: h)
        press(36, "\r", in: h)
        await settle { h.windowState.sidebar.renameTarget != nil }
        #expect(h.windowState.sidebar.renameTarget == .project(h.project.id))
    }

    @Test
    func text_on_a_tab_row_gives_its_pane_the_keys() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let tabID = try #require(h.tabID)
        let view = try showPane(in: h)
        defer { view.removeFromSuperview() }
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)
        try #require(h.sidebarHasKeys)

        let key = try #require(keyEvent(0, "a", [], repeats: false, in: h))
        #expect(h.responder.handle(key) == .passThrough, "the pane gets the text from AppKit")
        #expect(h.window.firstResponder === view)
        press(36, "\r", in: h)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(h.windowState.sidebar.renameTarget == nil)
        #expect(h.window.firstResponder === view)
    }

    /// The pane of a tab can come some frames after the click.
    @Test
    func text_waits_for_the_pane_of_a_clicked_tab() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let tabID = try #require(h.tabID)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)

        enter("ls", in: h)
        press(36, "\r", in: h)
        #expect(h.sidebarHasKeys)
        let view = try showPane(in: h)
        defer { view.removeFromSuperview() }
        let window = try #require(h.window as? KeyWindow)
        await settle { window.typedInPane.count >= 3 }
        #expect(window.typedInPane == "ls\r", "the pane gets the text and its Return, in order")
        #expect(h.window.firstResponder === view)
        #expect(h.windowState.sidebar.renameTarget == nil)
    }

    /// Command-D before the pane of a clicked tab shows: the text is for that
    /// pane, never for the new one (issue 1598).
    @Test
    func text_that_waits_never_goes_to_the_pane_of_a_split() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let tabID = try #require(h.tabID)
        try await select(.project(h.project.id), in: h)
        try await select(.tab(projectID: h.project.id, tabID: tabID), in: h)
        let tab = try #require(h.state.model.tab(tabID))
        let source = try #require(tab.focusedPane)

        enter("ls", in: h)
        h.state.writer.paneSplit(tab: tabID, target: source.id, new: h.state.newSplitPane(of: source), direction: .horizontal)
        let new = try #require(tab.focusedPane)
        let view = SurfaceRegistry.shared.ensureView(of: new)
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        h.window.contentView?.addSubview(view)
        defer { view.removeFromSuperview() }
        try? await Task.sleep(for: .milliseconds(300))
        let window = try #require(h.window as? KeyWindow)
        #expect(new.id != source.id)
        #expect(window.typedInPane.isEmpty)
    }

    /// A wait that ends with no pane drops all of the text, and what the user
    /// types after it, so that no part of a command runs.
    @Test(arguments: ["no pane", "a chord", "another selection"])
    func text_with_no_pane_goes_nowhere(end: String) async throws {
        let h = try await makeHarness()
        defer { h.close() }
        let tabID = try #require(h.tabID)
        let row = SidebarItem.tab(projectID: h.project.id, tabID: tabID)
        try await select(.project(h.project.id), in: h)
        try await select(row, in: h)
        let outline = try #require(h.outline as? SidebarOutlineView)
        let typing = SidebarTyping(appState: h.state, wait: 0.1)

        let letter = try #require(keyEvent(0, "l", [], repeats: false, in: h))
        #expect(typing.type(letter, on: outline, in: h.window, of: h.windowState) == .handled)
        #expect(typing.keep(letter))
        switch end {
        case "a chord":
            let paste = try #require(keyEvent(9, "v", .command, repeats: false, in: h))
            #expect(!typing.keep(paste), "the chord acts")
        case "another selection":
            h.windowState.sidebar.selection = [.project(h.project.id)]
        default:
            break
        }
        await settle { outline.typedNowhereOn != nil }
        #expect(outline.typedNowhereOn == [row])
        #expect(!typing.keep(letter), "nothing waits")
        let view = try showPane(in: h)
        defer { view.removeFromSuperview() }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(h.window.firstResponder !== view)
    }

    @Test
    func only_characters_and_dead_keys_are_text() async throws {
        let h = try await makeHarness()
        defer { h.close() }
        func isText(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            try SidebarTyping.isText(#require(keyEvent(code, characters, flags, repeats: false, in: h)))
        }
        #expect(try isText(0, "a"))
        #expect(try isText(0, "A", .shift))
        #expect(try isText(49, " "))
        #expect(try isText(15, "ㄱ"))
        #expect(try isText(14, "", .option))
        #expect(try !isText(104, ""), "Kana")
        #expect(try !isText(36, "\r"))
        #expect(try !isText(48, "\t"))
        #expect(try !isText(53, "\u{1B}"))
        #expect(try !isText(51, "\u{7F}"))
        #expect(try !isText(125, "\u{F701}", [.function, .numericPad]))
        #expect(try !isText(0, "a", .command))
        #expect(try !isText(0, "\u{1}", .control))
    }
}
