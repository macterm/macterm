import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The first frames of a window at launch (issue 1325).
/// The windows write the one `Preferences.shared.sidebarWidth`, so the tests
/// run one at a time.
@MainActor
@Suite(.serialized)
struct MainWindowTests {
    /// A window whose sidebar was hidden at the quit gives its panes the
    /// whole width from its first size. A window that showed the sidebar
    /// until the restore closed it gave them a narrower size first, and the
    /// panes then reflowed to the wider one.
    @Test
    func a_window_whose_sidebar_was_hidden_never_gives_its_panes_a_narrower_size() async throws {
        let (sizes, content) = try await paneAreas(saved: [WindowSnapshot(sidebarVisible: false)])
        #expect(!sizes.isEmpty)
        #expect(sizes.allSatisfy { abs($0.width - content.width) < 1 }, "sizes \(sizes), content \(content)")
    }

    /// A new window shows its sidebar, so its panes are narrower than the
    /// window from the first size.
    @Test
    func a_new_window_shows_its_sidebar() async throws {
        let (sizes, content) = try await paneAreas(saved: [])
        let first = try #require(sizes.first)
        #expect(first.width < content.width - 100, "sizes \(sizes), content \(content)")
    }

    /// Only the launch window takes the saved sidebar. A window that the user
    /// opens before the restore ends shows its sidebar.
    @Test
    func a_window_the_user_opens_before_the_restore_does_not_take_the_saved_sidebar() {
        let state = TestModel.appState(guiStateStore: savedStore([
            WindowSnapshot(sidebarVisible: false, frame: "20 100 600 500 0 0 1440 870 "),
        ]))
        #expect(state.sidebarOfNextWindow?.visible == false)
        #expect(state.frameOfNextWindow == "20 100 600 500 0 0 1440 870 ")
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer {
            state.forgetWindowState(for: window)
            window.close()
        }
        _ = state.canonicalWindowState(for: window, proposed: WindowState())
        #expect(state.sidebarOfNextWindow == nil)
        #expect(state.frameOfNextWindow == nil)
    }

    /// The window shows first with its sidebar at the last quit: hidden, or
    /// shown at its saved width, with one plus button. The first frames had
    /// a sidebar at 144 pt with two plus buttons, which then closed or grew.
    /// The restore shows the window, before the hold's limit. The window is
    /// at alpha 1 here, off the screen, because the alpha is what the test
    /// reads.
    @Test(arguments: [false, true])
    func the_window_shows_first_with_the_sidebar_of_the_quit(visible: Bool) async throws {
        var saved = WindowSnapshot(sidebarVisible: visible)
        saved.sidebarWidth = 300
        let state = TestModel.appState(guiStateStore: savedStore([saved]))
        TestModel.project(state)
        state.paneAreas.schedule = { _, _ in }
        let window = hostedWindow(state, alpha: 1)
        defer { close(window, state) }
        let start = Date()
        window.orderFrontRegardless()
        var shown: [Sidebar] = []
        var firstShown: TimeInterval?
        while Date().timeIntervalSince(start) < 1.5 {
            if window.alphaValue > 0 {
                firstShown = firstShown ?? Date().timeIntervalSince(start)
                shown.append(sidebar(of: window))
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        let expected = Sidebar(collapsed: !visible, width: visible ? 300 : nil, plusButtons: visible ? 1 : 0)
        let shownAt = try #require(firstShown)
        #expect(shownAt < WindowAppearance.restoreHoldLimit, "shown at \(shownAt) s")
        #expect(shown.allSatisfy { $0 == expected }, "expected \(expected), shown \(Set(shown.map(\.description)))")
    }

    /// The launch window gets its saved frame when it attaches, before the
    /// restore, which waits for the server (issue 1447). The restore does
    /// not move it again: the user can have moved it since. The first launch
    /// after v1 has only v1's file.
    @Test(arguments: [false, true])
    func the_launch_window_has_its_saved_frame_before_the_restore(updatesFromV1: Bool) throws {
        let screen = try #require(NSScreen.main)
        let saved = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        saved.isReleasedWhenClosed = false
        saved.setFrame(NSRect(x: screen.visibleFrame.minX + 40, y: screen.visibleFrame.minY + 30, width: 640, height: 420), display: false)
        let snapshot = WindowSnapshot(frame: saved.frameDescriptor)
        let v1 = TestModel.folder("v1").appending(path: "workspaces_v3.json")
        if updatesFromV1 {
            try JSONEncoder().encode(V1TabsFile(version: 7, workspaces: [], windows: [snapshot])).write(to: v1)
        }
        let store = savedStore(updatesFromV1 ? [] : [snapshot])
        let state = TestModel.appState(v1TabsStore: V1TabsStore(fileURL: v1), guiStateStore: store)
        // Never ordered front: only its frame counts.
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer {
            state.forgetWindowState(for: window)
            window.close()
            saved.close()
        }
        let model = state.canonicalWindowState(for: window, proposed: WindowState())
        #expect(window.frame == saved.frame)
        #expect(model.frame == saved.frameDescriptor)

        let moved = window.frame.offsetBy(dx: 25, dy: 15)
        window.setFrame(moved, display: false)
        state.windowFrameDidChange(window)
        // The import writes the windows of v1 before the restore reads them.
        if updatesFromV1 { store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: [snapshot])) }
        state.restoreSelection(projects: [])
        state.restoreWindows(adopting: model)
        #expect(window.frame == moved)
    }

    /// The window has its saved frame as soon as its view is in it, before
    /// AppKit can show it, and a move before the show does not change it
    /// (issue 1428). The window is never ordered front.
    @Test
    func a_restored_window_has_its_saved_frame_before_it_shows() async throws {
        let visible = try #require(NSScreen.main).visibleFrame
        let saved = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        saved.isReleasedWhenClosed = false
        saved.keepOffTiling()
        saved.setFrame(NSRect(x: visible.minX + 40, y: visible.minY + 30, width: 900, height: 560), display: false)
        let state = TestModel.appState(guiStateStore: savedStore([WindowSnapshot(frame: saved.frameDescriptor)]))
        TestModel.project(state)
        let window = hostedWindow(state, alpha: 0)
        defer { close(window, state) }
        window.layoutIfNeeded()
        window.setFrameOrigin(NSPoint(x: saved.frame.minX + 90, y: saved.frame.minY + 60))
        #expect(!window.isVisible)
        #expect(window.frame == saved.frame)
        // The window registers a turn later. Closed before that, it would
        // register after its close.
        try await waitUntil { !state.windows.isEmpty }
    }

    /// A window that opened at its saved frame does not get it again when it
    /// registers: AppKit keeps its record of the first frame (issue 1428).
    @Test
    func a_window_that_opened_at_its_saved_frame_is_not_moved_again() throws {
        let visible = try #require(NSScreen.main).visibleFrame
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.keepOffTiling()
        window.setFrame(NSRect(x: visible.minX + 40, y: visible.minY + 30, width: 640, height: 420), display: false)
        let descriptor = window.frameDescriptor
        let state = TestModel.appState(guiStateStore: savedStore([WindowSnapshot(frame: descriptor)]))
        defer {
            state.forgetWindowState(for: window)
            window.close()
        }
        let fitted = window.frame.offsetBy(dx: 25, dy: 15)
        window.setFrame(fitted, display: false)
        let proposed = WindowState()
        proposed.openingFrame = descriptor
        let model = state.canonicalWindowState(for: window, proposed: proposed)
        #expect(model.frame == descriptor)
        #expect(window.frame == fitted)
    }

    /// The window stays hidden while its sidebar is in place and its project
    /// is not known yet (issue 1447). The restore shows it.
    @Test
    func the_window_stays_hidden_until_its_project_is_restored() async throws {
        let (window, state, project) = try await windowBeforeTheRestore(holdLimit: 20)
        defer { close(window, state) }
        #expect(window.alphaValue == 0)
        #expect(state.windows.first?.activeProjectID == nil)
        try state.restoreWindows(adopting: #require(state.windows.first))
        try await waitUntil { window.alphaValue > 0 }
        #expect(window.alphaValue == 1)
        #expect(state.windows.first?.activeProjectID == project)
    }

    /// A server that does not answer does not keep the window hidden.
    @Test
    func a_window_whose_restore_is_late_shows_at_the_limit() async throws {
        let (window, state, _) = try await windowBeforeTheRestore(holdLimit: 0.3)
        defer { close(window, state) }
        try await waitUntil { window.alphaValue > 0 }
        #expect(window.alphaValue == 1)
        #expect(!state.hasRestoredWindows)
    }

    /// The launch window with its sidebar in place, while the restore of the
    /// windows did not run: the test runs it, as a slow server does.
    private func windowBeforeTheRestore(holdLimit: TimeInterval) async throws -> (NSWindow, AppState, UUID) {
        let store = savedStore([])
        let state = TestModel.appState(guiStateStore: store)
        let project = TestModel.project(state, path: "", select: false)
        let saved = WindowSnapshot(activeProjectID: project.id, sidebarVisible: true)
        store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: [saved]))
        state.paneAreas.schedule = { _, _ in }
        // The window's own launch task then does nothing.
        state.restoreSelection(projects: [])
        let limit = WindowAppearance.restoreHoldLimit
        WindowAppearance.restoreHoldLimit = holdLimit
        defer { WindowAppearance.restoreHoldLimit = limit }
        let window = hostedWindow(state, alpha: 1)
        window.orderFrontRegardless()
        try await waitUntil { !state.windows.isEmpty && !WindowAppearance.isAwaitingSidebarWidthRestore(for: window) }
        return (window, state, project.id)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let start = Date()
        while !condition(), Date().timeIntervalSince(start) < 10 {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    /// A window that never opens does not stop the ones after it, and its
    /// saved state goes to no other window.
    @Test
    func a_restored_window_that_never_opens_does_not_stop_the_next_one() async throws {
        let saved = [300.0, 400, 200].map { width in
            var window = WindowSnapshot(sidebarVisible: false)
            window.sidebarWidth = width
            return window
        }
        let state = TestModel.appState(guiStateStore: savedStore(saved))
        var asked: [Double?] = []
        state.openNewWindow = { asked.append(state.sidebarOfNextWindow?.width) }
        defer { state.openNewWindow = nil }
        let first = WindowState()
        state.registerWindow(first)
        state.restoreSelection(projects: [])
        state.restoreWindows(adopting: first)
        try await waitUntil { asked.count == 2 }
        #expect(asked == [400, 200])
        let window = WindowState()
        state.registerWindow(window)
        #expect(window.sidebarWidth == 200)
        #expect(state.showsRestoredWindows)
    }

    /// A restored window is asked for only when the one before it registered,
    /// so each view is built with the sidebar of its own window. When the
    /// views of two windows were built at the same time, both had the width
    /// of the first one, and the second slid to it and then jumped.
    @Test
    func restored_windows_open_one_after_the_other_each_with_its_own_sidebar() async throws {
        let widths: [Double] = [300, 400, 200, 350]
        let saved = widths.map { width in
            var window = WindowSnapshot(sidebarVisible: false, frame: "\(Int(width)) 100 600 500 0 0 1440 870 ")
            window.sidebarWidth = width
            return window
        }
        let state = TestModel.appState(guiStateStore: savedStore(saved))
        var built: [Double?] = [state.sidebarOfNextWindow?.width]
        var frames = [state.frameOfNextWindow]
        state.openNewWindow = {
            built.append(state.sidebarOfNextWindow?.width)
            frames.append(state.frameOfNextWindow)
        }
        defer { state.openNewWindow = nil }
        let first = WindowState()
        state.registerWindow(first)
        state.restoreSelection(projects: [])
        state.restoreWindows(adopting: first)
        var windows = [first]
        for count in 2 ... widths.count {
            let start = Date()
            while built.count < count, Date().timeIntervalSince(start) < 10 {
                try await Task.sleep(for: .milliseconds(10))
            }
            // The next window waits for this one, longer than the wait
            // before a request.
            try await Task.sleep(for: .milliseconds(800))
            #expect(built.count == count)
            let window = WindowState()
            state.registerWindow(window)
            windows.append(window)
        }
        #expect(built == widths)
        #expect(frames == saved.map(\.frame))
        // The next window is the user's own.
        #expect(state.frameOfNextWindow == nil)
        #expect(windows.map(\.sidebarWidth) == widths)
        #expect(state.showsRestoredWindows)
    }

    /// `gui-state.json` is the one record of the sidebar (issue 1358). With
    /// an autosave name, AppKit applied the frames that another window saved
    /// under it, also over a hidden sidebar.
    @Test(arguments: [false, true])
    func the_split_view_has_no_autosave_after_the_restore(visible: Bool) async throws {
        let (window, state) = try await restoredWindow(WindowSnapshot(sidebarVisible: visible))
        defer { close(window, state) }
        let split = try #require(window.contentView?.firstSplitView)
        #expect(split.autosaveName == nil)
        #expect(sidebar(of: window).collapsed == !visible)
    }

    /// A window with no saved width gets the width of the last drag in any
    /// window, as before the split view lost its autosave.
    @Test
    func a_window_with_no_saved_width_gets_the_width_of_the_last_drag() async throws {
        let width = Preferences.shared.sidebarWidth
        Preferences.shared.sidebarWidth = 333
        defer { Preferences.shared.sidebarWidth = width }
        let (window, state) = try await restoredWindow(WindowSnapshot(sidebarVisible: true))
        defer { close(window, state) }
        #expect(sidebar(of: window).width == 333)
    }

    /// A sidebar that was hidden at the quit slides to its saved width from
    /// its first frame. The width of its view is the width that the slide
    /// goes to. Without the column's ideal width, the slide went to 144 pt,
    /// and then the sidebar jumped (UI review 1426).
    @Test
    func a_sidebar_hidden_at_the_quit_opens_at_its_saved_width() async throws {
        var saved = WindowSnapshot(sidebarVisible: false)
        saved.sidebarWidth = 300
        let (window, state) = try await restoredWindow(saved)
        defer { close(window, state) }
        // SwiftUI collapses its own column some frames after the restore.
        try await Task.sleep(for: .milliseconds(500))
        try #require(state.windows.first).sidebarVisible = true
        var widths: Set<CGFloat> = []
        let start = Date()
        while Date().timeIntervalSince(start) < 1.5 {
            if let width = sidebar(of: window).width { widths.insert(width) }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(widths == [300])
    }

    /// A window whose sidebar leaves little space for its panes comes back at
    /// its saved size, also behind the key window, and gives its panes one
    /// size (issue 1427).
    @Test(arguments: [false, true], [(560, 400, true), (560, 400, false), (480, 300, true), (480, 400, true)])
    func a_narrow_window_with_a_wide_sidebar_keeps_its_saved_size(
        behind: Bool, sizes: (width: Int, sidebar: Int, sidebarVisible: Bool)
    ) async throws {
        let screen = try #require(NSScreen.main).visibleFrame
        let sized = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        sized.isReleasedWhenClosed = false
        sized.setFrame(NSRect(x: screen.minX + 40, y: screen.minY + 30, width: CGFloat(sizes.width), height: 420), display: false)
        var saved = WindowSnapshot(sidebarVisible: sizes.sidebarVisible, frame: sized.frameDescriptor)
        saved.sidebarWidth = Double(sizes.sidebar)
        let key = WindowSnapshot(isKey: true, sidebarVisible: false)
        let state = TestModel.appState(guiStateStore: savedStore(behind ? [key, saved] : [saved]))
        TestModel.project(state)
        let count = behind ? 2 : 1
        var waits: [DispatchWorkItem] = []
        var paneWidths: [CGFloat] = []
        /// Each new size of a window asks for a settle.
        func notePaneWidth() {
            guard state.windows.count == count, let id = state.windows.last?.id,
                  let width = state.paneAreas.current(in: id)?.width, paneWidths.last != width
            else { return }
            paneWidths.append(width)
        }
        state.paneAreas.schedule = { _, work in
            waits.append(work)
            notePaneWidth()
        }
        let sidebarWidth = Preferences.shared.sidebarWidth
        var hosted: NSWindow?
        func open() {
            hosted = hostedWindow(state, alpha: 0)
            hosted?.orderFrontRegardless()
        }
        defer {
            waits.forEach { $0.cancel() }
            state.openNewWindow = nil
            if let hosted { close(hosted, state) }
            Preferences.shared.sidebarWidth = sidebarWidth
        }
        if behind {
            state.openNewWindow = open
            let first = WindowState()
            state.registerWindow(first)
            // With an area that settled, each size of the next window waits.
            state.paneAreas.report(sized.frame.size, project: nil, window: first.id) {}
            state.restoreSelection(projects: [])
            state.restoreWindows(adopting: first)
        } else {
            open()
        }
        try await waitUntil {
            notePaneWidth()
            return !paneWidths.isEmpty
        }
        try await waitUntil { hosted.map { !WindowAppearance.isAwaitingSidebarWidthRestore(for: $0) } == true }
        // A second size comes at the end of the hold.
        try await Task.sleep(for: .milliseconds(400))
        let window = try #require(hosted)
        #expect(window.frame.size == sized.frame.size)
        #expect(state.windows.last?.frame == window.frameDescriptor)
        #expect(sidebar(of: window).collapsed == !sizes.sidebarVisible)
        if sizes.sidebarVisible { #expect(sidebar(of: window).width == CGFloat(sizes.sidebar)) }
        #expect(paneWidths.count == 1, "pane widths \(paneWidths)")
    }

    /// The welcome view of a window with no project made a narrow window
    /// wider, for good (issue 1543).
    @Test(arguments: [(480, 400), (480, 300), (560, 400)])
    func a_narrow_window_with_no_project_keeps_its_size(width: Int, sidebarWidth: Int) async throws {
        let screen = try #require(NSScreen.main).visibleFrame
        let sized = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        sized.isReleasedWhenClosed = false
        sized.setFrame(NSRect(x: screen.minX + 40, y: screen.minY + 30, width: CGFloat(width), height: 420), display: false)
        var saved = WindowSnapshot(sidebarVisible: true, frame: sized.frameDescriptor)
        saved.sidebarWidth = Double(sidebarWidth)
        let state = TestModel.appState(guiStateStore: savedStore([saved]))
        state.paneAreas.schedule = { _, _ in }
        let defaultWidth = Preferences.shared.sidebarWidth
        let hasSeeded = Preferences.shared.hasSeededFirstRun
        // The first run gives the window a project.
        Preferences.shared.hasSeededFirstRun = true
        let window = hostedWindow(state, alpha: 0, makesAccessibilityElements: true)
        defer {
            close(window, state)
            Preferences.shared.sidebarWidth = defaultWidth
            Preferences.shared.hasSeededFirstRun = hasSeeded
        }
        window.orderFrontRegardless()
        try await waitUntil {
            state.hasRestoredWindows && !state.windows.isEmpty && !WindowAppearance.isAwaitingSidebarWidthRestore(for: window)
        }
        // The window got wider at a layout after the restore.
        try await Task.sleep(for: .milliseconds(400))
        #expect(state.windows.first?.activeProjectID == nil)
        let texts = window.contentView?.accessibilityElements.map(\.text) ?? []
        #expect(texts.contains("No project selected"), "\(texts)")
        #expect(window.frame.size == sized.frame.size)
        #expect(sidebar(of: window).width == CGFloat(sidebarWidth))
    }

    enum Shown: CaseIterable {
        case terminal
        case projectScreen
        case welcome
        case markdown
    }

    /// In a window that was too low for the rows of the sidebar, the layout
    /// of the rows never ended, and AppKit stopped the app (issue 1558). That
    /// is an exception in AppKit's own pass: without the fix, the test host
    /// stops here.
    @Test(arguments: Shown.allCases, [true, false])
    func a_window_can_be_very_low(shown: Shown, sidebarVisible: Bool) async throws {
        let (window, state) = try await restoredWindow(
            WindowSnapshot(sidebarVisible: sidebarVisible), makesAccessibilityElements: shown == .welcome
        )
        defer { close(window, state) }
        let model = try #require(state.windows.first)
        switch shown {
        case .terminal: break
        case .projectScreen: model.showsProjectScreen = true
        case .welcome:
            model.activeProjectID = nil
            func showsWelcome() -> Bool {
                window.contentView?.accessibilityElements.contains { $0.text == "No project selected" } ?? false
            }
            try await waitUntil { showsWelcome() }
            #expect(showsWelcome())
        case .markdown:
            let file = TestModel.folder("low").appending(path: "low.md")
            try String(repeating: "A line of text.\n\n", count: 100).write(to: file, atomically: true, encoding: .utf8)
            let project = try #require(model.activeProjectID)
            try #require(state.openMarkdown(file.path, projectID: project, newTab: true) != nil)
            try await waitUntil { contains(MarkdownView.self, in: window.contentView) }
            #expect(contains(MarkdownView.self, in: window.contentView))
        }
        for height in stride(from: 340, through: 100, by: -20) {
            window.setContentSize(NSSize(width: 1000, height: height))
            try await Task.sleep(for: .milliseconds(30))
        }
        if sidebarVisible { try expectTooLowForRows(window) }
        #expect(window.frame.height < 200)
        #expect(sidebar(of: window).collapsed == !sidebarVisible)
    }

    /// A user who quit with such a low window gets the app back.
    @Test(arguments: [true, false])
    func a_low_saved_window_opens(sidebarVisible: Bool) async throws {
        var saved = WindowSnapshot(sidebarVisible: sidebarVisible)
        saved.frame = "80 100 1000 115 0 0 1440 870 "
        let (window, state) = try await restoredWindow(saved)
        defer { close(window, state) }
        try await Task.sleep(for: .milliseconds(200))
        if sidebarVisible { try expectTooLowForRows(window) }
        #expect(window.frame.height < 200)
        #expect(sidebar(of: window).collapsed == !sidebarVisible)
    }

    /// The overlay sidebar has the same rows with other insets.
    @Test
    func the_overlay_sidebar_can_be_very_low() async throws {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let windowState = WindowState(activeProjectID: project.id)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 340),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        defer { window.close() }
        window.contentView = NSHostingView(
            rootView: SidebarOverlayPanel(
                width: 220, chromeHidden: false, presentation: windowState.sidebar, isInteractive: true,
                onResize: { _ in }, onResizeStateChanged: { _ in }
            )
            .environment(state)
            .environment(windowState)
            .environment(TestModel.projectStore(state))
        )
        window.orderFrontRegardless()
        for height in stride(from: 340, through: 100, by: -20) {
            window.setContentSize(NSSize(width: 400, height: height))
            try await Task.sleep(for: .milliseconds(30))
        }
        try expectTooLowForRows(window)
    }

    /// The title bar of a full screen changes the top inset (issue 1498).
    /// Also in a low window, the rows keep their place under it and their
    /// size. The window has place for the title bar: at its smallest height
    /// it would grow, which a full screen cannot do.
    @Test
    func the_rows_of_a_very_low_window_keep_their_place_when_the_title_bar_comes() async throws {
        let (window, state) = try await restoredWindow(WindowSnapshot(sidebarVisible: true))
        defer { close(window, state) }
        for _ in 0 ..< 6 {
            TestModel.project(state)
        }
        window.setContentSize(NSSize(width: 1000, height: 200))
        try await Task.sleep(for: .milliseconds(200))
        try expectTooLowForRows(window)
        let scroll = try #require(rowsScrollView(in: window.contentView))
        let clip = scroll.contentView
        let (top, size) = (scroll.contentInsets.top, scroll.frame.size)
        clip.scroll(to: NSPoint(x: 0, y: 10 - top))
        scroll.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(50))
        try #require(clip.bounds.minY + top == 10)
        for drop in [30, 0] as [CGFloat] {
            try #require(state.windows.first).titleBarDrop = drop
            try await waitUntil { scroll.contentInsets.top == top + drop }
            try await Task.sleep(for: .milliseconds(100))
            #expect(scroll.contentInsets.top == top + drop)
            #expect(clip.bounds.minY + scroll.contentInsets.top == 10)
            #expect(scroll.frame.size == size)
        }
    }

    /// The rows and their insets are higher than their scroll view.
    private func expectTooLowForRows(_ window: NSWindow) throws {
        let scroll = try #require(rowsScrollView(in: window.contentView))
        let rows = try #require(scroll.documentView).frame.height
        #expect(rows + scroll.contentInsets.top + scroll.contentInsets.bottom > scroll.frame.height)
    }

    private func rowsScrollView(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let scroll = view as? NSScrollView, scroll.identifier == SidebarOutline.scrollViewID { return scroll }
        return view.subviews.lazy.compactMap { self.rowsScrollView(in: $0) }.first
    }

    private func contains(_ type: NSView.Type, in view: NSView?) -> Bool {
        guard let view else { return false }
        return view.isKind(of: type) || view.subviews.contains { contains(type, in: $0) }
    }

    /// A launch with the pointer at the window's edge started a peek before
    /// the restore of the sidebar. SwiftUI then kept 140 pt as the width of
    /// the column, and the next peek stopped there (UI review 1461). The test
    /// sends no hover: whether SwiftUI gives a synthetic one to a view
    /// depends on the state of the Mac.
    @Test
    func no_peek_starts_before_the_sidebar_is_restored() async throws {
        var saved = WindowSnapshot(sidebarVisible: false)
        saved.sidebarWidth = 300
        let (window, state) = try await restoredWindow(saved)
        defer { close(window, state) }
        #expect(!WindowAppearance.allowsSidebarPeek(in: nil), "a window that is not attached")
        #expect(WindowAppearance.allowsSidebarPeek(in: window))

        WindowAppearance.forgetSidebarWidthRestore(for: window)
        WindowAppearance.armSidebarWidthRestore(for: window) { nil }
        #expect(!WindowAppearance.allowsSidebarPeek(in: window), "the restore waits")

        WindowAppearance.armSidebarWidthRestore(for: window) { .init(width: 300, visible: false) }
        #expect(WindowAppearance.allowsSidebarPeek(in: window), "the sidebar is restored")
    }

    /// A new window has the default width, also when its sidebar hides and
    /// shows again, and not the width of the last drag in another window.
    @Test
    func a_new_window_keeps_the_default_width_when_its_sidebar_opens_again() async throws {
        let width = Preferences.shared.sidebarWidth
        Preferences.shared.sidebarWidth = 400
        defer { Preferences.shared.sidebarWidth = width }
        let state = TestModel.appState(guiStateStore: savedStore([]))
        TestModel.project(state)
        state.paneAreas.schedule = { _, _ in }
        let first = WindowState()
        state.registerWindow(first)
        state.restoreWindows(adopting: first)
        #expect(state.sidebarOfNextWindow == .init(visible: true, width: Preferences.defaultSidebarWidth))
        let window = hostedWindow(state, alpha: 0)
        defer { close(window, state) }
        window.orderFrontRegardless()
        try await Task.sleep(for: .seconds(1))
        #expect(sidebar(of: window).width == CGFloat(Preferences.defaultSidebarWidth))
        let model = try #require(state.windows.last)
        model.sidebarVisible = false
        try await Task.sleep(for: .seconds(1))
        model.sidebarVisible = true
        var widths: Set<CGFloat> = []
        let start = Date()
        while Date().timeIntervalSince(start) < 1.5 {
            if let width = sidebar(of: window).width { widths.insert(width) }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(widths == [CGFloat(Preferences.defaultSidebarWidth)])
    }

    /// At launch the window has no pane when it first orders front, so
    /// AppKit gives its keys to its first key view. That was the sidebar's
    /// outline view, whose selected row showed in the accent color (UI review
    /// 1376), until `SidebarOutlineView.becomeFirstResponder` refused it. With
    /// the sidebar hidden, it is the sidebar button, with a focus ring (UI
    /// review 1399). The window says that it is key, because the test host
    /// is not the active app and AppKit draws the emphasis and the ring only
    /// in a key window.
    @Test(arguments: [true, false])
    func the_window_shows_first_with_no_view_that_has_the_keys(sidebarVisible: Bool) async throws {
        var saved = WindowSnapshot(sidebarVisible: sidebarVisible)
        saved.sidebarWidth = 300
        let state = TestModel.appState(guiStateStore: savedStore([saved]))
        // A project with no folder has no tab: no pane takes the keys.
        TestModel.project(state, path: "")
        state.paneAreas.schedule = { _, _ in }
        let window = hostedWindow(state, alpha: 1, makes: KeyWindow.self)
        defer { close(window, state) }
        let start = Date()
        window.makeKeyAndOrderFront(nil)
        // The test host is not the active app, so AppKit does not call
        // `becomeKey`.
        window.becomeKey()
        #expect(window.alphaValue == 0)
        if !sidebarVisible {
            // With keyboard navigation on, the sidebar button of the title
            // bar can have the keys (UI review 1399). The test host has
            // keyboard navigation off, so no button of its title bar takes
            // the keys: a view of the test in the title bar takes them.
            let button = KeyTakingView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
            try #require(window.contentView?.superview).addSubview(button)
            #expect(window.makeFirstResponder(button))
            #expect(window.alphaValue == 0, "the view took the keys while the window was hidden")
        }
        let chosen = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
        var keyViews: Set<String> = []
        var emphasizedRows = 0
        var shownFrames = 0
        var selectedRows = 0
        while Date().timeIntervalSince(start) < 1 {
            if window.alphaValue > 0 {
                shownFrames += 1
                if let view = window.firstResponder as? NSView { keyViews.insert(String(describing: type(of: view))) }
                window.contentView?.forEachDescendant(withClassName: "SidebarOutlineRowView") { view in
                    guard let row = view as? NSTableRowView, row.isSelected else { return }
                    selectedRows += 1
                    if row.isEmphasized { emphasizedRows += 1 }
                }
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(shownFrames > 0, "the window shows")
        if sidebarVisible { #expect(selectedRows > 0, "the sidebar shows the selected row of the project") }
        #expect(keyViews.isEmpty, "the keys were in \(chosen); a shown frame has them in \(keyViews)")
        #expect(emphasizedRows == 0, "a shown frame has an emphasized selected row")
    }

    /// A key of the user never goes to a sidebar that the user did not
    /// choose: an arrow opens the project screen of another project
    /// (issue 1536). AppKit gives the keys of a window to its first key view
    /// at each order front: at the launch, while the window is hidden, and
    /// when a hidden window comes back.
    @Test
    func a_key_does_not_open_another_project_from_a_sidebar_that_no_user_chose() async throws {
        let state = TestModel.appState(guiStateStore: savedStore([WindowSnapshot(sidebarVisible: true)]))
        // No folder, so no tab: no pane takes the keys.
        let north = TestModel.project(state, name: "north", path: "", select: false)
        let south = TestModel.project(state, name: "south", path: "")
        state.paneAreas.schedule = { _, _ in }
        let window = hostedWindow(state, alpha: 1, makes: KeyWindow.self)
        defer { close(window, state) }
        window.makeKeyAndOrderFront(nil)
        #expect(window.alphaValue == 0 && !(window.firstResponder is NSOutlineView), "the sidebar of a hidden window has the keys")
        // Tab, while the launch holds the window.
        window.selectNextKeyView(nil)
        #expect(window.alphaValue == 0 && !(window.firstResponder is NSOutlineView), "Tab gives the keys to a sidebar that does not show")
        let start = Date()
        while window.alphaValue == 0 || state.windows.isEmpty, Date().timeIntervalSince(start) < 5 {
            try await Task.sleep(for: .milliseconds(5))
        }
        window.orderOut(nil)
        // Which of these views AppKit picks depends on the Mac: in the VM it
        // was the scroll view or the clip view, which pass the keys on.
        var views: [NSView] = []
        window.contentView?.forEachDescendant(withClassName: "SidebarOutlineView") { outline in
            views = [outline, outline.enclosingScrollView?.contentView, outline.enclosingScrollView].compactMap(\.self)
        }
        #expect(views.count == 3)
        for view in views {
            window.makeFirstResponder(view)
            #expect(!(window.firstResponder is NSOutlineView), "\(type(of: view)) gives the rows the keys")
            window.makeFirstResponder(nil)
        }
        window.makeKeyAndOrderFront(nil)
        try window.sendEvent(keyDown("\u{F700}", 126, in: window))
        try await Task.sleep(for: .milliseconds(300))
        #expect(state.windows.first?.activeProjectID == south.id)

        // The keyboard still gets to the sidebar: Tab gives it the keys, and
        // an arrow then selects a row.
        window.selectNextKeyView(nil)
        #expect(window.firstResponder is NSOutlineView, "Tab gives the sidebar the keys")
        try window.sendEvent(keyDown("\u{F700}", 126, in: window))
        try await Task.sleep(for: .milliseconds(300))
        #expect(state.windows.first?.activeProjectID == north.id)
    }

    private func keyDown(_ character: String, _ code: UInt16, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: character,
            charactersIgnoringModifiers: character, isARepeat: false, keyCode: code
        ))
    }

    /// A view that takes the keys, as a button does with keyboard
    /// navigation on.
    private final class KeyTakingView: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    /// A window that says that it is key, as the window of a launch is.
    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    /// What a frame shows of the sidebar. The width counts only when the
    /// sidebar shows.
    private struct Sidebar: Equatable, CustomStringConvertible {
        var collapsed: Bool
        var width: CGFloat?
        var plusButtons: Int

        var description: String {
            "collapsed \(collapsed), width \(width.map { "\($0)" } ?? "-"), plus buttons \(plusButtons)"
        }
    }

    private func sidebar(of window: NSWindow) -> Sidebar {
        let item = window.contentView?.firstSplitView?.owningSplitViewController?.splitViewItems.first
        let collapsed = item?.isCollapsed ?? false
        var plusButtons = 0
        window.contentView?.forEachDescendant(withClassName: "PressButton") { button in
            if !button.isHiddenOrHasHiddenAncestor { plusButtons += 1 }
        }
        let width = collapsed ? nil : item.map { $0.viewController.view.frame.width.rounded() }
        return Sidebar(collapsed: collapsed, width: width, plusButtons: plusButtons)
    }

    /// A window that says it is in full screen, with its title bar in a window
    /// of its own, as AppKit makes it. The test moves that window. No test
    /// can go to a real full screen: it takes the user's desktop.
    private final class FullScreenWindow: NSWindow {
        var titleBar: NSWindow?

        override var styleMask: NSWindow.StyleMask {
            get { titleBar == nil ? super.styleMask : super.styleMask.union(.fullScreen) }
            set { super.styleMask = newValue }
        }

        override func standardWindowButton(_ button: NSWindow.ButtonType) -> NSButton? {
            guard let titleBar else { return super.standardWindowButton(button) }
            return titleBar.contentView?.subviews.first as? NSButton
        }
    }

    /// In full screen, the title bar comes down over the sidebar while the
    /// menu bar shows (issue 1498). The rows go down with it, and come back
    /// with it. The panes keep their size.
    @Test
    func the_sidebar_goes_down_with_the_title_bar_of_a_full_screen() async throws {
        let state = TestModel.appState(guiStateStore: savedStore([WindowSnapshot(sidebarVisible: true)]))
        TestModel.project(state)
        state.paneAreas.schedule = { _, _ in }
        let window = try #require(hostedWindow(state, alpha: 0, makes: FullScreenWindow.self) as? FullScreenWindow)
        defer { close(window, state) }
        window.orderFrontRegardless()
        func settle(_ isDone: () -> Bool) async throws {
            let start = Date()
            while !isDone(), Date().timeIntervalSince(start) < 5 {
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        func rowsTop() -> CGFloat? {
            rowsScrollView(in: window.contentView)?.contentInsets.top
        }
        try await settle { !state.windows.isEmpty && (rowsTop() ?? 0) > 0 }
        try await settle { !WindowAppearance.isAwaitingSidebarWidthRestore(for: window) }
        let top = try #require(rowsTop())
        let content = window.convertToScreen(window.contentLayoutRect)

        let titleBar = NSWindow(
            contentRect: NSRect(x: content.minX, y: content.maxY, width: content.width, height: 52),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        titleBar.isReleasedWhenClosed = false
        titleBar.contentView?.addSubview(NSButton(frame: NSRect(x: 19, y: 19, width: 14, height: 14)))
        window.titleBar = titleBar
        defer {
            window.titleBar = nil
            titleBar.close()
        }
        /// Puts the title bar `drop` points down over the content. The window
        /// can move when it says that it is in full screen.
        func lower(by drop: CGFloat) {
            let content = window.convertToScreen(window.contentLayoutRect)
            titleBar.setFrameOrigin(NSPoint(x: content.minX, y: content.maxY - drop))
        }
        #expect(WindowAppearance.titleBarDrop(in: window) == 0)

        lower(by: 30)
        try await settle { rowsTop() == top + 30 }
        #expect(rowsTop() == top + 30)

        lower(by: 0)
        try await settle { rowsTop() == top }
        #expect(
            rowsTop() == top,
            "window \(window.frame), title bar \(titleBar.frame), drop \(state.windows.map(\.titleBarDrop))"
        )

        // A window can go to full screen while the menu bar shows, and leave
        // it from there. The start of the exit puts the rows back.
        let delegate = try #require(window.delegate)
        lower(by: 30)
        try await settle { rowsTop() == top + 30 }
        delegate.windowWillExitFullScreen?(Notification(name: NSWindow.willExitFullScreenNotification, object: window))
        #expect(state.windows.map(\.titleBarDrop) == [0])
        // AppKit starts the full screen with a title bar that is not
        // transparent, so that the rows under it get their blur.
        #expect(window.titlebarAppearsTransparent)
        delegate.windowWillEnterFullScreen?(Notification(name: NSWindow.willEnterFullScreenNotification, object: window))
        if #available(macOS 26.0, *) { #expect(!window.titlebarAppearsTransparent) }
        await withCheckedContinuation { done in RunLoop.main.perform(inModes: [.default]) { done.resume() } }
        #expect(window.titlebarAppearsTransparent)
        delegate.windowDidEnterFullScreen?(Notification(name: NSWindow.didEnterFullScreenNotification, object: window))
        #expect(state.windows.map(\.titleBarDrop) == [30])
        delegate.windowDidExitFullScreen?(Notification(name: NSWindow.didExitFullScreenNotification, object: window))
        #expect(state.windows.map(\.titleBarDrop) == [0])

        // With the toolbar hidden, the title bar draws nothing.
        #expect(WindowAppearance.titleBarDrop(in: window) == 30)
        titleBar.contentView?.isHidden = true
        #expect(WindowAppearance.titleBarDrop(in: window) == 0)
    }

    /// The overlay sidebar goes down as a whole.
    @Test
    func the_overlay_sidebar_goes_down_with_the_title_bar_of_a_full_screen() async throws {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let windowState = WindowState(activeProjectID: project.id)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 500),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(
            rootView: SidebarOverlayPanel(
                width: 220, chromeHidden: false, presentation: windowState.sidebar, isInteractive: true,
                onResize: { _ in }, onResizeStateChanged: { _ in }
            )
            .environment(state)
            .environment(windowState)
            .environment(TestModel.projectStore(state))
        )
        func rowsFrame() -> NSRect? {
            window.contentView?.layoutSubtreeIfNeeded()
            return rowsScrollView(in: window.contentView).map { $0.convert($0.bounds, to: nil) }
        }
        let before = try #require(rowsFrame())
        windowState.titleBarDrop = 30
        let start = Date()
        while rowsFrame()?.maxY != before.maxY - 30, Date().timeIntervalSince(start) < 5 {
            try await Task.sleep(for: .milliseconds(5))
        }
        let after = try #require(rowsFrame())
        #expect(after.maxY == before.maxY - 30)
        #expect(after.minY == before.minY)
    }

    /// The first `MainWindow` of a launch, made as the scene makes it, in a
    /// window off the screen at `alpha`.
    private func hostedWindow(
        _ state: AppState, alpha: CGFloat, makes type: NSWindow.Type = NSWindow.self, makesAccessibilityElements: Bool = false
    ) -> NSWindow {
        let root = MainWindow(savedSidebar: state.sidebarOfNextWindow, savedFrame: state.frameOfNextWindow)
            .environment(state)
            .environment(TestModel.projectStore(state))
            .environment(\.accessibilityEnabled, makesAccessibilityElements)
        let window = type.init(
            contentRect: NSRect(x: -10000, y: -10000, width: 1000, height: 600),
            styleMask: [.titled, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = alpha
        window.keepOffTiling()
        window.contentViewController = NSHostingController(rootView: root)
        window.setContentSize(NSSize(width: 1000, height: 600))
        return window
    }

    /// The launch window of a `gui-state.json` with `saved`, after its
    /// sidebar is restored.
    private func restoredWindow(
        _ saved: WindowSnapshot, makesAccessibilityElements: Bool = false
    ) async throws -> (NSWindow, AppState) {
        let state = TestModel.appState(guiStateStore: savedStore([saved]))
        TestModel.project(state)
        state.paneAreas.schedule = { _, _ in }
        let window = hostedWindow(state, alpha: 0, makesAccessibilityElements: makesAccessibilityElements)
        window.orderFrontRegardless()
        let start = Date()
        while state.windows.isEmpty || WindowAppearance.isAwaitingSidebarWidthRestore(for: window),
              Date().timeIntervalSince(start) < 5
        {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!WindowAppearance.isAwaitingSidebarWidthRestore(for: window))
        return (window, state)
    }

    private func close(_ window: NSWindow, _ state: AppState) {
        WindowAppearance.forgetSidebarWidthRestore(for: window)
        state.forgetWindowState(for: window)
        window.close()
    }

    /// A `gui-state.json` in a folder of its own with the windows `saved`.
    private func savedStore(_ saved: [WindowSnapshot]) -> GUIStateStore {
        let store = GUIStateStore(fileURL: TestModel.folder("gui").appending(path: "gui-state.json"))
        if !saved.isEmpty { store.save(GUIStateFile(version: GUIStateStore.currentVersion, windows: saved)) }
        return store
    }

    /// Every pane-area size that the first `MainWindow` of a launch reports
    /// in its first second (and up to 5 s for its first size), and the content size of its window. `saved` is
    /// the windows of `gui-state.json`. The window is made as the scene makes
    /// it. The test runs none of the waits of `PaneAreas`: it reads each size
    /// that the window reports.
    private func paneAreas(saved: [WindowSnapshot]) async throws -> ([CGSize], CGSize) {
        let state = TestModel.appState(guiStateStore: savedStore(saved))
        TestModel.project(state)
        var waits: [DispatchWorkItem] = []
        state.paneAreas.schedule = { _, work in waits.append(work) }
        let window = hostedWindow(state, alpha: 0)
        defer {
            waits.forEach { $0.cancel() }
            close(window, state)
        }
        window.orderFrontRegardless()
        var sizes: [CGSize] = []
        let start = Date()
        while Date().timeIntervalSince(start) < 1 || (sizes.isEmpty && Date().timeIntervalSince(start) < 5) {
            if let id = state.windows.first?.id, let size = state.paneAreas.current(in: id), sizes.last != size {
                sizes.append(size)
            }
            try await Task.sleep(for: .milliseconds(2))
        }
        return (sizes, window.contentLayoutRect.size)
    }
}
