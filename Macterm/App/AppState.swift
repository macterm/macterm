import AppKit
import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "AppState")

/// Thread-safe ownership for block-based notification observers. `AppState`
/// installs observers on the main actor, while Swift deinitializers are
/// nonisolated; keeping the non-Sendable tokens behind this lock lets teardown
/// drain them without unsafe actor annotations on observable state.
private final class ObserverTokenStore: @unchecked Sendable {
    private typealias Entry = (center: NotificationCenter, token: NSObjectProtocol)

    private let lock = NSLock()
    private var entries: [Entry] = []

    func append(center: NotificationCenter, token: NSObjectProtocol) {
        lock.lock()
        defer { lock.unlock() }
        entries.append((center, token))
    }

    func append(contentsOf newEntries: [(center: NotificationCenter, token: NSObjectProtocol)]) {
        lock.lock()
        defer { lock.unlock() }
        entries.append(contentsOf: newEntries)
    }

    func removeAllObservers() {
        lock.lock()
        let drained = entries
        entries.removeAll()
        lock.unlock()

        for entry in drained {
            entry.center.removeObserver(entry.token)
        }
    }
}

@MainActor @Observable
final class AppState {
    var activeProjectID: UUID? {
        didSet {
            Preferences.shared.activeProjectID = activeProjectID
            // The server keeps the key window's selection (`select.set`), so
            // the CLI and a new window find it with no GUI state.
            if activeProjectID != oldValue, let activeProjectID { writer.selectSet(project: activeProjectID) }
            // Push into the key window too (#345). Most callers still set this
            // directly — CLI `project select`, notification navigation, a
            // cross-project tab move — and the window the user is looking at
            // has to follow, or it would keep rendering the old project while
            // everything else moved on.
            if let keyWindowID, let key = windows.first(where: { $0.id == keyWindowID }),
               key.activeProjectID != activeProjectID
            {
                key.activeProjectID = activeProjectID
                alignKeyWindowTab()
                persistWindows()
            }
        }
    }

    // MARK: - Windows (#345)

    /// Every open terminal window's own state, in the order of `WindowRegistry.windows`.
    ///
    /// `activeProjectID` above is the KEY window's project — a mirror, kept in
    /// step by `noteKeyWindow`. Views that render one specific window read
    /// that window's `WindowState` instead, or a background window would
    /// redraw itself as whatever the frontmost one is showing.
    var windows: [WindowState] { windowRegistry.windows }

    /// The window the user is in. Nil before the first window reports itself,
    /// and briefly while macOS has no key window (every window hidden).
    var keyWindowID: WindowState.ID? { windowRegistry.keyWindowID }

    /// The table of open windows (`WindowRegistry`).
    let windowRegistry = WindowRegistry()

    /// The real `AppDelegate`, handed over by the scene at launch.
    ///
    /// NOT `NSApp.delegate as? AppDelegate`: SwiftUI installs its OWN delegate
    /// — an internal class that happens to be called `AppDelegate` too — which
    /// forwards to ours, so that cast silently returns nil forever. It is
    /// silent because every use is an optional chain, which just no-ops.
    /// `@NSApplicationDelegateAdaptor` gives the scene the genuine instance,
    /// so pass it in rather than trying to find it.
    weak var appDelegate: AppDelegate?

    /// Opens another terminal window.
    ///
    /// Installed by the scene, because opening a `WindowGroup` window needs
    /// SwiftUI's `openWindow` environment action and command handlers are not
    /// views. Nil until the first window's view tree appears — a New Window
    /// invoked before then is dropped rather than crashing, and by then the
    /// app has a window anyway.
    var openNewWindow: (() -> Void)?

    /// Opens the Settings window, or fronts it when it is open.
    ///
    /// Installed by `MainWindow` for the same reason as `openNewWindow`: the
    /// `Settings` scene opens only through SwiftUI's `openSettings`
    /// environment action. Nil until the first window's view tree appears —
    /// a Settings invoked before then is dropped, as for `openNewWindow`.
    var openSettings: (() -> Void)?

    /// Windows the snapshot says were open, minus the one the scene opens for
    /// itself — a FIFO that `registerWindow` pops as each restored window
    /// arrives, so every window adopts its own entry in order. This used to be
    /// a single "next window" slot refilled by a timer per window, and the
    /// slot raced: a window the user opened during the restore burst took the
    /// entry meant for a restored one, and that one then opened on whatever
    /// was frontmost.
    private var pendingWindowRestores: [PendingWindow] = []

    /// The saved windows that AppKit never opened (`windowRestoreTimeout`).
    /// Each save keeps them, so that the next launch tries again.
    private var windowsThatNeverOpened: [PendingWindow] = []

    /// Whether the launch still opens saved windows
    /// (`AppDelegate.hidesInsteadOfClosing`).
    var opensMoreRestoredWindows: Bool { !pendingWindowRestores.isEmpty }

    /// The windows that the user asked for during the restore. They open at
    /// its end, so that none takes the entry of a restored window.
    private var newWindowsAfterRestore = 0

    private struct PendingWindow {
        var snapshot: WindowSnapshot
        /// The place of its entry in the saved list.
        var place: Int
    }

    /// What the snapshot said, held until `restoreWindows` runs. Kept apart
    /// from the FIFO because the scene's own window can register BEFORE the
    /// launch task — if the loaded list were the FIFO, that window would pop
    /// the first entry early and every later window would be off by one. It
    /// can also register after; see `windowAdoptedBeforeRegistration`.
    private var savedWindowSnapshots: [WindowSnapshot] = []

    /// The scene's own window, when `restoreWindows` gave it the entry of the
    /// saved key window before that window attached and registered. The launch task can
    /// run first. `registerWindow` then found no pending entry after the
    /// restore and took the window for one the user opened: it reset the
    /// saved sidebar width and visibility to the defaults, and the next save
    /// wrote the defaults over the snapshot (#552). The window already has
    /// its state, so `registerWindow` must not touch it.
    private weak var windowAdoptedBeforeRegistration: WindowState?

    /// The scene's own window, which took the entry of the saved key window.
    private weak var launchWindow: WindowState?

    /// The keys stay in the user's window while the other windows open.
    @ObservationIgnored let restoredWindowKeys = RestoredWindowKeys()

    /// The place of the entry that the launch window takes: the window that
    /// was key at the quit, so that the user can type in it from the start
    /// (issue 1493). With no key window, the first one.
    private static func launchEntry(of saved: [WindowSnapshot]) -> Int {
        saved.firstIndex { $0.isKey == true } ?? 0
    }

    /// Reopen the windows a previous run had, and point the first one at the
    /// project it was showing.
    ///
    /// Called by the first `MainWindow` to appear: the scene always opens one
    /// window by itself, so that one adopts the entry of the window that was
    /// key at the quit (`launchEntry`) and only the
    /// REST are opened. Opening all of them would leave a spare window on
    /// every launch.
    /// Set once `restoreWindows` has run — the moment a window's saved
    /// sidebar state is known. `WindowAppearance`'s restore waits for it.
    private(set) var hasRestoredWindows = false

    /// The sidebar of a window at the last quit: shown or hidden, and its
    /// width.
    struct SavedSidebar: Equatable {
        var visible: Bool
        var width: Double?
    }

    /// The sidebar at the last quit of the next window that opens: the saved
    /// key window for the launch window, then the next window that
    /// `restoreWindows` opens. A window that the user opens gets the values of
    /// `registerWindow` for a new window. Nil for one that the user opens
    /// before the restore ends. The window starts with it
    /// (`MainWindow.init`), so its first frame has that sidebar (issue
    /// 1325). The restore waits for the server, and a window that showed its
    /// sidebar at the default width until then gave its panes another size
    /// first. `gui-state.json` needs no server.
    var sidebarOfNextWindow: SavedSidebar? {
        if hasRestoredWindows, pendingWindowRestores.isEmpty {
            return SavedSidebar(visible: true, width: Preferences.defaultSidebarWidth)
        }
        return nextWindowSnapshot.map { SavedSidebar(visible: $0.sidebarVisible ?? true, width: $0.sidebarWidth) }
    }

    /// The frame at the last quit of the next window that opens. Nil when no
    /// saved window waits: the next window then gets the default frame.
    var frameOfNextWindow: String? { nextWindowSnapshot?.frame }

    /// The place in the saved list of the entry that the next window opens
    /// with. It finds its entry again when it registers after the restore
    /// gave up on it (issue 1534).
    var placeOfNextWindow: Int? {
        hasRestoredWindows ? pendingWindowRestores.first?.place : nil
    }

    private var nextWindowSnapshot: WindowSnapshot? {
        if hasRestoredWindows { return pendingWindowRestores.first?.snapshot }
        return windows.isEmpty ? launchWindowSnapshot : nil
    }

    private var launchWindowSnapshot: WindowSnapshot? {
        let saved = launchWindowSnapshots
        return saved.isEmpty ? nil : saved[Self.launchEntry(of: saved)]
    }

    /// The saved windows, read once from `gui-state.json` before the restore
    /// (`sidebarOfNextWindow`, `registerWindow`). The restore reads the file
    /// again. The first launch after v1 has no such file until the import,
    /// which needs the server: it reads v1's own file.
    @ObservationIgnored private lazy var launchWindowSnapshots: [WindowSnapshot] = {
        let gui = guiStateStore.load()
        return guiStateStore.existed ? gui?.windows ?? [] : v1TabsStore.load().windows
    }()

    /// The saved frame that the launch window got when it registered.
    @ObservationIgnored private var launchFrame: (window: UUID, frame: String)?

    /// Every window of the last run is open, or will not open: what the
    /// windows show is known.
    var showsRestoredWindows: Bool { hasRestoredWindows && pendingWindowRestores.isEmpty }

    /// Work parked by `performWhenRestored` until the launch restore is done.
    /// Ignored for observation: appending here is bookkeeping, not state a
    /// view renders.
    @ObservationIgnored private var deferredUntilRestored: [@MainActor () -> Void] = []

    /// Run `work` now if the launch restore has finished, else right after it
    /// does. For a request that reaches the app from outside during launch — a
    /// Finder service that launched it, say — acting immediately would have
    /// `restoreSelection` overwrite whatever the request selected a beat
    /// later; acting after `restoreWindows` is the first moment the request's
    /// effect sticks.
    func performWhenRestored(_ work: @escaping @MainActor () -> Void) {
        if hasRestoredWindows {
            work()
        } else {
            deferredUntilRestored.append(work)
        }
    }

    private func runDeferredUntilRestored() {
        let work = deferredUntilRestored
        deferredUntilRestored = []
        for item in work {
            item()
        }
    }

    func restoreWindows(adopting first: WindowState) {
        defer {
            // A saved selection of a hidden project with no tab is not
            // shown (issue 1362).
            leaveEmptyHiddenProjects()
            // The adopted window is in `renderingWindows` from here on.
            settleWindowSelections()
            // `restoreSelection` warmed the other tabs before the window
            // said that it shows the project screen.
            warmTabBehindProjectScreen(of: activeProjectID)
            hasRestoredWindows = true
            runDeferredUntilRestored()
            scratchTabCloser.start()
        }
        let saved = savedWindowSnapshots
        savedWindowSnapshots = []
        if !windows.contains(where: { $0.id == first.id }) {
            windowAdoptedBeforeRegistration = first
        }
        // This runs after `restoreSelection`, which is the first moment the
        // app knows which project to show — the window registered before that
        // and so still has none.
        if first.activeProjectID == nil { first.activeProjectID = activeProjectID }
        launchWindow = first
        guard !saved.isEmpty else { return }
        let launchIndex = Self.launchEntry(of: saved)
        let entry = saved[launchIndex]
        first.savedPlace = launchIndex
        first.activeProjectID = entry.activeProjectID ?? first.activeProjectID
        // After the project: a change of project clears the flag.
        first.showsProjectScreen = entry.showsProjectScreen ?? false
        if let width = entry.sidebarWidth { first.sidebarWidth = width }
        if let visible = entry.sidebarVisible { first.sidebarVisible = visible }
        if let visible = entry.projectMemoryPanelVisible { first.projectMemoryPanelVisible = visible }
        // After the project: making a project active opens its section, and
        // the saved set must win over that.
        if let expanded = entry.expandedProjectIDs { first.expandedRows = Set(expanded) }
        // Not when the window has it from `registerWindow`: the user can have
        // moved the window since, on a slow launch.
        if let frame = entry.frame, launchFrame?.window != first.id || launchFrame?.frame != frame {
            first.frame = frame
            applyRestoredFrame(of: first)
        }
        recordRestoredTab(entry.activeTabID, in: first)
        if keyWindowID == first.id {
            activeProjectID = first.activeProjectID
            alignKeyWindowTab()
        }
        guard saved.count > 1 else { return }
        // AppKit takes the order of Command-backtick from the windows on the
        // screen, a moment before or after the last one goes behind the key
        // window. With the entries before the key window last, both moments
        // give one cycle: front to back.
        let entries = saved.enumerated().map {
            PendingWindow(snapshot: $0.element, place: $0.offset)
        }
        pendingWindowRestores = Array(entries[(launchIndex + 1)...] + entries[..<launchIndex])
        logger.info("restoreWindows: reopening \(saved.count - 1, privacy: .public) extra window(s)")
        openNextRestoredWindow()
        closeLaunchWindowIfHidden()
    }

    /// The window that the user closed before the restore, when it was the
    /// only one, so it only hid.
    private weak var windowHiddenBeforeRestore: NSWindow?

    /// Other windows still open, so the hidden launch window closes for good.
    /// If it stayed, it would come back at the next launch.
    private func closeLaunchWindowIfHidden() {
        guard let window = windowHiddenBeforeRestore else { return }
        windowHiddenBeforeRestore = nil
        DispatchQueue.main.async { if !window.isVisible { window.close() } }
    }

    /// Ask for the window of the first pending entry. The next one is asked
    /// for when this one registered (`registerWindow`): a window's view is
    /// built with the first pending entry (`sidebarOfNextWindow`), and two
    /// views built at the same time both got the sidebar width of the first.
    ///
    /// Deferred: `restoreWindows` runs inside the launch task, and AppKit
    /// ignores an open-untitled request while it still handles the launch.
    private func openNextRestoredWindow() {
        let waiting = pendingWindowRestores.count
        guard waiting > 0 else {
            let count = newWindowsAfterRestore
            newWindowsAfterRestore = 0
            // A turn later: the last restored window gives the keys back first.
            if count > 0 { DispatchQueue.main.async { [weak self] in (0 ..< count).forEach { _ in self?.openWindow() } } }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.windowRestoreDelay) { [weak self] in
            guard let self, pendingWindowRestores.count == waiting else { return }
            openWindow()
            // An entry that still waits belongs to a window that AppKit never
            // opened. Take it out of the queue, or a window that the user
            // opens later would adopt a stale project and width.
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.windowRestoreTimeout) { [weak self] in
                guard let self, pendingWindowRestores.count == waiting else { return }
                logger.warning("restoreWindows: a window never opened, \(waiting - 1, privacy: .public) left")
                windowsThatNeverOpened.append(pendingWindowRestores.removeFirst())
                restoredWindowKeys.abandon()
                openNextRestoredWindow()
            }
        }
    }

    /// The wait before each request of `openNextRestoredWindow`.
    private static let windowRestoreDelay: TimeInterval = 0.6
    /// How long a requested window can take to register.
    private static let windowRestoreTimeout: TimeInterval = 3

    /// AppKit is about to show `nsWindow` for the first time. A window that
    /// the restore asked for opens without the keys.
    func windowWillFirstShow(_ nsWindow: NSWindow) {
        if !hasRestoredWindows { restoredWindowKeys.launchWindowOpens(nsWindow) }
        guard !pendingWindowRestores.isEmpty, windowAdoptedBeforeRegistration == nil else { return }
        restoredWindowKeys.begin(nsWindow, fallback: (keyWindow ?? launchWindow).flatMap { self.nsWindow(for: $0) })
    }

    /// Whether `nsWindow` shows a tab. nil while it is hidden or has no
    /// project yet (`RestoredWindowKeys`).
    private func showsPane(_ nsWindow: NSWindow) -> Bool? {
        guard hasRestoredWindows, nsWindow.alphaValue > 0, let window = windowRegistry.state(for: nsWindow) else { return nil }
        return window.activeProjectID.flatMap { selectedTab(for: $0, in: window) } != nil
    }

    /// Whether `nsWindow` has the project that it shows, and is behind the
    /// user's window when the restore opened it. Until then it stays hidden
    /// (`WindowAppearance.holdUntilRestored`).
    func canShow(_ nsWindow: NSWindow) -> Bool {
        hasRestoredWindows && !restoredWindowKeys.isOpening(nsWindow)
    }

    /// Deferred a turn: a window that just registered is mid-attach, and
    /// SwiftUI can still make it key.
    private func finishOpening(_ window: WindowState) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let nsWindow = nsWindow(for: window) else { return }
            if restoredWindowKeys.finish(nsWindow) {
                noteKeyWindow(window)
            } else {
                warmTabBehindProjectScreen(of: window.activeProjectID)
                // The user can close or minimize the launch window during the
                // restore. The window then goes behind the key window.
                let next = [windowInFront(of: window), keyWindow === window ? nil : keyWindow]
                    .compactMap { $0.flatMap { self.nsWindow(for: $0) } }
                    .first { $0.isVisible && $0.isOnActiveSpace }
                if let next, nsWindow.isOnActiveSpace {
                    nsWindow.order(.below, relativeTo: next.windowNumber)
                }
            }
            // Only now, so that it never shows in front of the user's window.
            WindowAppearance.contentRestored(in: nsWindow)
            restoredWindowKeys.giveKeys()
        }
    }

    /// The window that a restored window goes right behind. The first entry
    /// is at the back, as if the windows opened in the order of the list. So
    /// a window from before the launch window goes behind the first one after
    /// it, and any other window behind the launch window.
    func windowInFront(of window: WindowState) -> WindowState? {
        guard let launchWindow,
              let launch = windows.firstIndex(where: { $0 === launchWindow }),
              let index = windows.firstIndex(where: { $0 === window }), index != launch
        else { return nil }
        return index < launch ? windows.dropFirst(launch + 1).first ?? launchWindow : launchWindow
    }

    /// AppKit made `nsWindow` key. One that still opens behind the user's
    /// window gives the keys back, so the app does not follow it.
    func windowBecameKey(_ nsWindow: NSWindow, _ window: WindowState) {
        // The user brought it back.
        if windowHiddenBeforeRestore === nsWindow { windowHiddenBeforeRestore = nil }
        guard !restoredWindowKeys.isOpening(nsWindow) else { return }
        restoredWindowKeys.windowBecameKey(nsWindow)
        noteKeyWindow(window)
    }

    /// A window that the user, the CLI or Shortcuts asks for.
    func requestNewWindow() {
        guard pendingWindowRestores.isEmpty else {
            newWindowsAfterRestore += 1
            return
        }
        newPaneKeys.expectWindow(besides: NSApp.windows)
        openWindow()
    }

    private func openWindow() {
        guard let openNewWindow else {
            logger.warning("requestNewWindow: no scene handler installed yet")
            return
        }
        openNewWindow()
    }

    func requestSettings() {
        guard let openSettings else {
            logger.warning("requestSettings: no scene handler installed yet")
            return
        }
        openSettings()
    }

    /// One `WindowState` per real window, keyed by its `NSWindow`.
    ///
    /// SwiftUI instantiates a view — and its `@State` — more than once per
    /// window, so a view cannot own this identity: two instances would each
    /// bring their own `WindowState` for a single window. The `NSWindow` is
    /// the only thing that is genuinely one-per-window, so the first proposal
    /// for a given one wins and later instances adopt it (`WindowRegistry`).
    func canonicalWindowState(for nsWindow: NSWindow, proposed: WindowState) -> WindowState {
        let (state, isNew) = windowRegistry.adopt(proposed, for: nsWindow)
        if isNew { registerWindow(state) }
        return state
    }

    func forgetWindowState(for nsWindow: NSWindow) {
        guard let state = windowRegistry.forget(nsWindow) else { return }
        unregisterWindow(state)
    }

    /// The `NSWindow` a `WindowState` belongs to, if it has attached.
    func nsWindow(for window: WindowState) -> NSWindow? {
        windowRegistry.nsWindow(for: window)
    }

    /// The window the user is in, as a `WindowState`.
    var keyWindow: WindowState? { windowRegistry.keyWindow }

    /// The window an app-wide action should land in: the key one, else the
    /// first (a dialog or a toggle with no key window still has to go
    /// somewhere — see `dialogWindowID`).
    private var keyOrFirstWindow: WindowState? { windowRegistry.keyOrFirstWindow }

    /// A terminal window's view tree went away. The ONE teardown entry every
    /// per-window table hangs off — the state registry here, the delegate's
    /// window list, the adaptive tint, the sidebar-restore records — so a new
    /// table cannot be added without also being torn down here.
    func windowDidClose(_ nsWindow: NSWindow) {
        sidebarTabPreview.dismiss()
        // A window that closes during Edit Cards keeps its edits.
        if let window = windowRegistry.state(for: nsWindow) {
            endEditingCards(in: window)
            // The tabs that had this window's area, and the tab that it
            // showed, take the area of a window that stays. A quit lays out
            // nothing.
            if paneAreas.forget(window.id), !AppTerminationState.isTerminating {
                DispatchQueue.main.async { [weak self] in self?.layOutBackgroundTabs() }
            }
        }
        windowRegistry.state(for: nsWindow)?.forgetPalette()
        WindowAppearance.forgetSidebarWidthRestore(for: nsWindow)
        forgetWindowState(for: nsWindow)
        appDelegate?.forgetTerminalWindow(nsWindow)
    }

    /// The last visible window hides in place of a close
    /// (`AppDelegate.hidesInsteadOfClosing`). For the user it closed, so
    /// its palette keeps nothing.
    func windowWillHide(_ nsWindow: NSWindow) {
        windowRegistry.state(for: nsWindow)?.forgetPalette()
        if !hasRestoredWindows { windowHiddenBeforeRestore = nsWindow }
        DispatchQueue.main.async { [weak self] in self?.terminalWindowVisibilityChanged(nsWindow) }
    }

    /// Make `window` key — what a click on it does. Goes through AppKit AND
    /// `noteKeyWindow` directly: an inactive app (a CLI caller from another
    /// terminal, the e2e harness) posts no key notification, and the model
    /// has to follow either way.
    func focusWindow(_ window: WindowState) {
        if let nsWindow = nsWindow(for: window) {
            nsWindow.makeKeyAndOrderFront(nil)
        }
        noteKeyWindow(window)
    }

    /// Close a window — the named one, else the focused one. The last visible
    /// window hides instead; see `AppDelegate.closeTerminalWindow`.
    func closeWindow(_ window: WindowState?) {
        guard let appDelegate else { return }
        if let target = (window ?? keyWindow).flatMap({ nsWindow(for: $0) }) {
            appDelegate.closeTerminalWindow(target)
        } else {
            appDelegate.closeFocusedTerminalWindow()
        }
    }

    /// Bring a project on screen for something that happened TO it — a
    /// notification click, a CLI `pane focus` — rather than a selection the
    /// user made in a window.
    ///
    /// Prefers a window already showing the project and fronts that one.
    /// Setting `activeProjectID` alone would repoint the KEY window, tearing
    /// the user's own view away from what it was showing while an identical
    /// view sits one Space over. Only when no window shows the project does
    /// the key window take it.
    func revealProject(_ projectID: UUID) {
        // A hidden project with no tab has no screen (issue 1362).
        if let project = model.project(projectID), !windowCanShow(project) { return }
        guard let showing = windows.first(where: { $0.activeProjectID == projectID }) else {
            activeProjectID = projectID
            return
        }
        if keyWindowID != showing.id, let nsWindow = nsWindow(for: showing) {
            nsWindow.makeKeyAndOrderFront(nil)
        }
        // Becoming key mirrors the project; do it directly as well, for the
        // common caller that runs while the app is inactive and whose key
        // notification only lands once activation completes.
        noteKeyWindow(showing)
    }

    /// Seed a restored window's tab record from its snapshot entry. The pinned
    /// project is skipped: its selection is the project's own (restored
    /// via `pinnedActiveTabID`), and a per-window entry for it is read by
    /// nothing and maintained by nothing — see `selectedTab(for:in:)`.
    private func recordRestoredTab(_ tabID: UUID?, in window: WindowState) {
        guard let project = window.activeProjectID, hasWindowTabSelection(project), let tabID else { return }
        window.activeTabIDs[project] = tabID
    }

    func registerWindow(_ window: WindowState) {
        guard !windows.contains(where: { $0.id == window.id }) else { return }
        if window === windowAdoptedBeforeRegistration {
            // `restoreWindows` already gave it its entry. Never a pending entry,
            // and never the defaults of a new window.
            windowAdoptedBeforeRegistration = nil
        } else if let late = windowsThatNeverOpened.firstIndex(where: { $0.place == window.savedPlace }) {
            // It opened after all: its own entry, which the save then has
            // only through this window.
            restore(windowsThatNeverOpened.remove(at: late).snapshot, into: window)
            // The restore may hold it again, while the next one opens.
            // Otherwise it can have the keys, so it does not move.
            if let nsWindow = nsWindow(for: window), restoredWindowKeys.isOpening(nsWindow) {
                finishOpening(window)
            } else {
                warmTabBehindProjectScreen(of: window.activeProjectID)
            }
        } else if !pendingWindowRestores.isEmpty {
            // Consumed HERE, not at the request: a window registers a beat
            // after it is asked for (its NSWindow has to attach first), which
            // is why the request cannot hand it a payload directly.
            let pending = pendingWindowRestores.removeFirst()
            window.savedPlace = pending.place
            restore(pending.snapshot, into: window)
            finishOpening(window)
            openNextRestoredWindow()
        } else if hasRestoredWindows {
            // A window the user opened, not one being restored: the sidebar
            // comes up at the app's defaults — shown, at the default width.
            // `WindowState.init` seeds the width from `Preferences.sidebarWidth`,
            // which is whatever was LAST dragged in any window (a since-closed
            // one included); that suits the first window's launch fallback,
            // not a fresh window.
            window.sidebarWidth = Preferences.defaultSidebarWidth
            window.sidebarVisible = true
        } else if windows.isEmpty, let frame = launchWindowSnapshot?.frame {
            // The launch window, before the restore: it shows at its saved
            // frame, which needs no server (issue 1447).
            launchFrame = (window.id, frame)
            window.frame = frame
        }
        // A new window opens on whatever the user was last looking at, which
        // is both the useful default and what a single-window build did.
        // The project screen too, when the key window shows it.
        if window.activeProjectID == nil {
            window.activeProjectID = activeProjectID
            window.showsProjectScreen = keyWindow.map { $0.activeProjectID == activeProjectID && $0.showsProjectScreen } ?? false
        }
        // Listed before the frame moves: `setFrame` lays the window out at
        // once.
        windowRegistry.insert(window)
        // A restored window, or the scene's own window when `restoreWindows`
        // handed it its saved entry before it attached.
        applyRestoredFrame(of: window)
        // A restored window's saved selection, or the key window's, of a
        // hidden project with no tab is not shown (issue 1362).
        leaveEmptyHiddenProjects()
        settleWindowSelections()
        logger.debug("registerWindow: \(window.id, privacy: .public) count=\(self.windows.count)")
        persistWindows()
    }

    /// Give a window that the restore opened its saved entry.
    private func restore(_ restoring: WindowSnapshot, into window: WindowState) {
        if let project = restoring.activeProjectID {
            window.activeProjectID = project
            window.showsProjectScreen = restoring.showsProjectScreen ?? false
            recordRestoredTab(restoring.activeTabID, in: window)
        }
        if let width = restoring.sidebarWidth { window.sidebarWidth = width }
        if let visible = restoring.sidebarVisible { window.sidebarVisible = visible }
        if let visible = restoring.projectMemoryPanelVisible { window.projectMemoryPanelVisible = visible }
        if let expanded = restoring.expandedProjectIDs { window.expandedRows = Set(expanded) }
        if let frame = restoring.frame { window.frame = frame }
    }

    /// Put a restored window at the frame it was saved with. A no-op until
    /// the window has attached (and so always under tests); both callers run
    /// again once it has — `registerWindow` is called at attachment, and
    /// `restoreWindows` for a window that attached first. Also a no-op for a
    /// window that opened at this frame (`WindowState.openingFrame`).
    private func applyRestoredFrame(of window: WindowState) {
        guard let frame = window.frame, frame != window.openingFrame, let nsWindow = nsWindow(for: window) else { return }
        WindowAppearance.restoreFrame(frame, window: nsWindow)
    }

    /// A terminal window moved or resized: record the frame the next launch
    /// reopens it at. Full screen is skipped, so the windowed frame survives
    /// a quit made while full screen (macOS restores no full-screen state
    /// here, and a screen-sized frame is not one the user chose).
    func windowFrameDidChange(_ nsWindow: NSWindow) {
        guard !nsWindow.styleMask.contains(.fullScreen),
              let window = windowRegistry.state(for: nsWindow)
        else { return }
        let frame = nsWindow.frameDescriptor
        guard window.frame != frame else { return }
        window.frame = frame
        persistWindows()
    }

    func unregisterWindow(_ window: WindowState) {
        // Quit closes every window; each teardown used to unregister and
        // save, so the snapshot written by `persistForTermination` was
        // rewritten with one window fewer per close and a relaunch brought
        // back only one. During termination the list is frozen as the record
        // of what was open.
        guard !AppTerminationState.isTerminating else { return }
        windowRegistry.remove(window)
        if keyWindowID == window.id {
            // The user is always "in" some window while one exists. AppKit
            // usually makes another window key and reports it, but not while
            // the app is inactive — a headless harness never sees that report,
            // and every window then read as unfocused with the app-wide
            // mirrors stranded. Promote the first; the next real key event
            // corrects it.
            windowRegistry.setKeyWindowID(windows.first?.id)
            alignKeyWindowTab()
        }
        SurfaceRegistry.shared.releaseSurfaces(ofWindow: window.id)
        settleWindowSelections()
        logger.debug("unregisterWindow: \(window.id, privacy: .public) count=\(self.windows.count)")
        persistWindows()
    }

    /// Which window should present a confirmation dialog.
    ///
    /// The window the user is in, so a busy-close warning appears where they
    /// clicked rather than in every open window — each window's scene carries
    /// its own copy of those alerts, and an ungated binding presents in all of
    /// them (#345).
    ///
    /// Falls back to the first window when nothing is key, so a dialog is
    /// never staged with nowhere to appear — silently swallowing a
    /// confirmation would leave the action unfinished with no explanation.
    var dialogWindowID: WindowState.ID? {
        keyWindowID ?? windows.first?.id
    }

    /// Point the app-wide "frontmost project" at this window's.
    ///
    /// Everything that asks `activeProjectID` outside a specific window's view
    /// tree means "the one the user is working in" — the poll cadence, the
    /// remote foreground probe's frontmost-only rule, which project gets its
    /// shells warmed. Mirroring here is what keeps all of them right without
    /// threading a window through each.
    func noteKeyWindow(_ window: WindowState) {
        windowRegistry.setKeyWindowID(window.id)
        // A window can become key before it has a project — it registers from
        // `onAppear`, which runs before the launch task restores the
        // selection. Adopt in that direction rather than pushing nil outward,
        // or becoming key would wipe the restored project.
        if window.activeProjectID == nil {
            window.activeProjectID = activeProjectID
        } else if activeProjectID != window.activeProjectID {
            activeProjectID = window.activeProjectID
        }
        // The tab mirror hands over the same way: the project's active tab
        // becomes the one THIS window shows.
        alignKeyWindowTab()
        warmTabBehindProjectScreen(of: activeProjectID)
        // The user now looks at the focused pane of this window's tab.
        markActiveTabSeenOnActivation()
        // What's New that the launch had no window for.
        openPendingWhatsNew()
    }

    /// Point a window at a project, and the app with it when that window is
    /// the one the user is in.
    func selectProject(_ projectID: UUID?, in window: WindowState) {
        window.activeProjectID = projectID
        if keyWindowID == window.id {
            activeProjectID = projectID
            alignKeyWindowTab()
        } else {
            settleWindowSelections()
        }
        persistWindows()
    }

    // MARK: - Per-window tab selection (#345)

    /// The tab `window` has selected in `projectID`: its own record when that
    /// tab still exists, else the project's active tab. Two windows may
    /// select the same tab: each draws the same panes with a surface of its
    /// own (`SurfaceRegistry.surface(for:in:)`).
    ///
    /// The pinned project has no per-window selection: every window on it shows
    /// its active tab. Nothing maintains a map entry for it —
    /// `projectActiveTabDidChange`, `settleWindowSelections` and
    /// `alignKeyWindowTab` all skip the pinned project, and
    /// `selectTab(_:projectID:in:)` routes it through the project — so a record
    /// there could only ever be stale. One was: the restore paths seeded it
    /// from the snapshot, and this then rendered that tab no matter which
    /// pinned tab was active, so Cmd+T on a pinned tab created a tab the
    /// sidebar selected while the window kept showing the old one.
    ///
    /// A window that shows the project screen of `projectID` selects no tab.
    func selectedTab(for projectID: UUID, in window: WindowState) -> TerminalTab? {
        guard let project = model.project(projectID) else { return nil }
        if showsProjectScreen(project, in: window) { return nil }
        if hasWindowTabSelection(projectID),
           let id = window.activeTabIDs[projectID],
           let tab = model.tabs(of: projectID).first(where: { $0.id == id })
        {
            return tab
        }
        return model.activeTab(of: projectID)
    }

    /// Whether each window keeps its own tab selection in `projectID`. A
    /// project whose tabs are rows above the tree (`sidebar: top`, Pinned)
    /// has one selection for every window: its active tab.
    func hasWindowTabSelection(_ projectID: UUID) -> Bool {
        model.project(projectID)?.sidebar != .top
    }

    /// Whether `window` shows the project screen of `project`. Only a
    /// project of the tree has one: a flag restored over a pinned or scratch
    /// selection is ignored.
    private func showsProjectScreen(_ project: Project, in window: WindowState) -> Bool {
        window.showsProjectScreen && window.activeProjectID == project.id && project.isTreeProject
    }

    /// Show the project screen of `project` in `window` (the key window when
    /// nil), also when the project has tabs: what a click on a sidebar
    /// project row and CLI `project select` do. The project's tabs stay; a
    /// selection of one of them shows it. A palette project row shows the
    /// last tab (`showLastTab(of:)`).
    func showProjectScreen(_ project: Project, in window: WindowState?) {
        selectProject(project, in: window)
        guard let target = window ?? keyWindow, target.activeProjectID == project.id,
              model.project(project.id)?.isTreeProject == true, !target.showsProjectScreen
        else { return }
        target.showsProjectScreen = true
        settleWindowSelections()
        // `selectProject` warmed the other tabs while the window still had
        // this one.
        warmTabBehindProjectScreen(of: activeProjectID)
        persistWindows()
    }

    /// Show `project` in the key window at the tab that the window last
    /// showed there (`WindowState.activeTabIDs`), else the project's active
    /// tab: what a palette project row does. A project with no tabs shows
    /// `EmptyProjectView`. This is a function of its own and not a Bool
    /// parameter of `showProjectScreen`, because the sidebar row and CLI
    /// `project select` show the project screen.
    func showLastTab(of project: Project) {
        selectProject(project)
        guard let key = keyWindow, key.activeProjectID == project.id else { return }
        endProjectScreen(in: key)
        settleWindowSelections()
        claimLeadershipForKeyWindow()
    }

    /// Show the tab `tabID` of `project`: what a click on the tab's sidebar
    /// row and a palette tab row do. A pinned row goes through
    /// `selectPinnedTab`, which acts on the key window and rebuilds an
    /// unloaded record. Any other tab selects its project in `window` and
    /// then the tab. A tab that another window shows is selected here too:
    /// this window draws the same panes (`selectTab(_:projectID:in:)`).
    func showTab(_ tabID: UUID, of project: Project, in window: WindowState) {
        if pinnedRecord(tabID) != nil {
            selectPinnedTab(tabID)
            return
        }
        guard project.isSelectable else { return }
        selectProject(project, in: window)
        selectTab(tabID, projectID: project.id, in: window)
    }

    /// Whether the key window shows the project screen. A command that acts on
    /// the shown tab or pane (`AppCommand.actsOnShownTab`) then does nothing,
    /// as in a project with no tabs: the project's active tab is not on
    /// screen.
    var keyWindowShowsProjectScreen: Bool {
        guard let key = keyWindow, let projectID = key.activeProjectID, let project = model.project(projectID) else { return false }
        return showsProjectScreen(project, in: key)
    }

    /// A tab of the window's project is selected: the window shows it.
    private func endProjectScreen(in window: WindowState) {
        guard window.showsProjectScreen else { return }
        window.showsProjectScreen = false
        persistWindows()
    }

    /// The windows that draw tabs, in the order of `windows`: the registered windows,
    /// plus the scene's own window from the moment `restoreWindows` adopts it,
    /// not only once it registers. The launch task can give that window its
    /// project before the window attaches, and it draws its tab in that gap.
    var renderingWindows: [WindowState] {
        var candidates = windows
        if let adopted = windowAdoptedBeforeRegistration, !candidates.contains(where: { $0.id == adopted.id }) {
            candidates.append(adopted)
        }
        return candidates
    }

    /// Pin every window's tab selection, and let go of the surfaces that no
    /// window draws any more.
    ///
    /// A window with no record of its own for its project falls back to
    /// `ws.activeTab` — the KEY window's tab — so it silently followed the key
    /// window's every tab switch. A window that has landed on a tab keeps it
    /// until it selects another.
    ///
    /// Several windows may draw one pane. Each has its own surface, which is
    /// its own client of the session, so a surface that its window does not
    /// draw any more is a stray client: it is retired here. A pane keeps its
    /// last surface (a warm view), shown or not, and the surface that runs
    /// its plain ssh shell (`Pane.plainShellSurfaceID`). Idempotent and
    /// cheap: run it where a window's selection changes.
    private func settleWindowSelections() {
        var shown: [UUID: Set<UUID>] = [:]
        for window in renderingWindows {
            guard let projectID = window.activeProjectID, model.project(projectID) != nil else { continue }
            if hasWindowTabSelection(projectID) {
                let tabs = model.tabs(of: projectID)
                let valid = window.activeTabIDs[projectID].map { id in tabs.contains { $0.id == id } } ?? false
                if !valid, let current = model.activeTabID(of: projectID) {
                    window.activeTabIDs[projectID] = current
                }
            }
            let tab = selectedTab(for: projectID, in: window)
            for pane in tab?.splitRoot.allPanes() ?? [] {
                shown[window.id, default: []].insert(pane.id)
            }
            // What the window shows now, for the return from a hidden
            // project with no tab (issue 1362). Such a project is no place.
            if let project = model.project(projectID), tab != nil || project.isTreeProject {
                window.notePlace(WindowState.Place(projectID: projectID, tabID: tab?.id))
            }
        }
        let registry = SurfaceRegistry.shared
        for pane in allLivePanes() where registry.surfaces(of: pane).count > 1 {
            for surface in registry.surfaces(of: pane) where registry.surfaces(of: pane).count > 1 {
                guard let windowID = surface.windowID else { continue }
                // A plain ssh shell is its surface's: only the window, the
                // tab or the pane ends it, not a tab switch.
                if pane.plainShellSurfaceID == surface.id { continue }
                if shown[windowID]?.contains(pane.id) != true { registry.retire(surface) }
            }
        }
    }

    /// Whether a window opened before `window` shows the tab that `window`
    /// shows. Two windows on one tab draw the same panes; this marks the later
    /// one, for `window list`.
    func showsTabOfEarlierWindow(_ window: WindowState) -> Bool {
        guard let projectID = window.activeProjectID,
              let tab = selectedTab(for: projectID, in: window)
        else { return false }
        for other in windows {
            if other.id == window.id { return false }
            if other.activeProjectID == projectID, selectedTab(for: projectID, in: other)?.id == tab.id {
                return true
            }
        }
        return false
    }

    /// Whether `window` draws tabs now. A window that closed can keep its
    /// SwiftUI view alive; it must draw nothing, or each pane would make a
    /// surface and a client of the session for it.
    func windowDraws(_ window: WindowState) -> Bool {
        renderingWindows.contains { $0.id == window.id }
    }

    /// The size `pane` is drawn at in the window the user is working in: the
    /// view in the key window, else a visible one, else any.
    func displayedSize(of pane: Pane) -> CGSize {
        SurfaceRegistry.shared.contentView(of: pane)?.bounds.size ?? .zero
    }

    /// Select a tab in a specific window.
    ///
    /// The key window's selection is the project's `activeTabID` (the mirror's
    /// hook `projectActiveTabDidChange` then records it in the window's own
    /// map); any other window records its choice directly. Selecting a tab
    /// another window shows is fine — this window draws the same panes with
    /// surfaces of its own.
    func selectTab(_ tabID: UUID, projectID: UUID, in window: WindowState) {
        if keyWindowID == window.id || !hasWindowTabSelection(projectID) {
            selectTab(tabID, projectID: projectID)
            return
        }
        guard model.tabs(of: projectID).contains(where: { $0.id == tabID }) else { return }
        if window.activeProjectID == projectID { endProjectScreen(in: window) }
        window.activeTabIDs[projectID] = tabID
        settleWindowSelections()
        persistWindows()
    }

    /// Make the project's active tab the one the key window has selected.
    ///
    /// Called whenever the key window or its project changes. The window's
    /// own recorded choice wins when it still exists; a window with no record
    /// adopts the project's current tab. Either way the two agree afterwards,
    /// so keyboard actions land in the tab on screen in the key window.
    ///
    /// The settle and the claim run on EVERY key change, also for a key
    /// window on the pinned project, which has no selection of its own to
    /// align.
    ///
    /// A key window on the project screen keeps its record too: the
    /// project's active tab is then the tab that the screen replaced, which
    /// Recent Tab and the CLI act on. The window draws no tab
    /// (`selectedTab(for:in:)`).
    private func alignKeyWindowTab() {
        if let key = keyWindow, let projectID = key.activeProjectID,
           model.project(projectID) != nil, hasWindowTabSelection(projectID)
        {
            if let chosen = key.activeTabIDs[projectID], model.tabs(of: projectID).contains(where: { $0.id == chosen }) {
                if model.activeTabID(of: projectID) != chosen { writer.tabPeek(chosen, in: projectID) }
            } else if let current = model.activeTabID(of: projectID) {
                key.activeTabIDs[projectID] = current
            }
        }
        settleWindowSelections()
        claimLeadershipForKeyWindow()
    }

    /// Leadership follows the KEY WINDOW's tab, all of it (#345).
    ///
    /// The session decides who leads and says so in its `lead` message
    /// (`PaneSurface.lead`). The app keeps one rule: the key window's surfaces
    /// claim. Bringing a window to the front is the user saying "this is the
    /// view I'm working in", so every session of the tab it shows is claimed
    /// at once. Runs on every key-window and key-tab change, when a surface
    /// gets its first size (a surface with no size refuses the claim), and
    /// when the session tells a client of ours its first `lead` after an
    /// attach, or that it leads (`.terminalSessionLead`). A client from
    /// outside the model that takes leadership by typing keeps it until one
    /// of these.
    func claimLeadershipForKeyWindow() {
        guard let key = keyWindow, let projectID = key.activeProjectID,
              let tab = selectedTab(for: projectID, in: key)
        else { return }
        claimLeadership(forPanesIn: tab, in: key.id)
    }

    /// Claim for each pane's surface of a tab in window `windowID`. Each
    /// surface claims its own session.
    private func claimLeadership(forPanesIn tab: TerminalTab, in windowID: UUID?) {
        let host = Self.host(windowID)
        for pane in tab.splitRoot.allPanes() {
            claimSessionLeadership(SurfaceRegistry.shared.surface(for: pane, in: host))
        }
    }

    /// The mirror's hook: a project's active tab changed by any writer — `createTab`,
    /// `closeTab` picking a neighbour, cycling, the CLI — so the window it is
    /// the mirror of records the change. The key window when it is on the
    /// project; otherwise the first window that is, so a `tab select
    /// --project` for a background project still moves the window showing it.
    private func projectActiveTabDidChange(_ projectID: UUID) {
        guard hasWindowTabSelection(projectID) else { return }
        let onProject = windows.filter { $0.activeProjectID == projectID }
        guard let target = onProject.first(where: { $0.id == keyWindowID }) ?? onProject.first else { return }
        if let tab = model.activeTabID(of: projectID) {
            target.activeTabIDs[projectID] = tab
            // A selected tab ends the project screen: it is what shows now.
            endProjectScreen(in: target)
        } else {
            target.activeTabIDs.removeValue(forKey: projectID)
        }
        settleWindowSelections()
        if target.id == keyWindowID { claimLeadershipForKeyWindow() }
    }

    /// A window's sidebar width, open sections or Project Insights panel
    /// changed; get it into the snapshot.
    func noteWindowChanged() {
        persistWindows()
    }

    /// Presentation state that belongs to one window but is driven from
    /// app-wide code — hotkeys, palette commands, the CLI. Each is a mirror of
    /// the key window's `WindowState`, the same shape as `activeProjectID`:
    /// views render their own window's copy, and these resolve to the window
    /// the user is in. Before any window exists a write is dropped, which is
    /// fine — there is nothing to show it in.
    var sidebarVisible: Bool {
        get { keyOrFirstWindow?.sidebarVisible ?? true }
        set { keyOrFirstWindow?.sidebarVisible = newValue }
    }

    /// The key window's Project Insights panel (Toggle Project Insights,
    /// the CLI). Each window has its own (`WindowState.projectMemoryPanelVisible`).
    var projectMemoryPanelVisible: Bool {
        get { keyOrFirstWindow?.projectMemoryPanelVisible ?? false }
        set { keyOrFirstWindow?.projectMemoryPanelVisible = newValue }
    }

    /// Whether a window shows the panel for `projectID`. The Git read after
    /// a command runs only then (`ProjectMemory.panelShows`).
    func insightsPanelShows(_ projectID: UUID) -> Bool {
        windows.contains { $0.activeProjectID == projectID && ProjectMemory.showsPanel(in: $0) }
    }

    var isCommandPaletteVisible: Bool {
        get { keyOrFirstWindow?.isCommandPaletteVisible ?? false }
        set {
            guard let window = keyOrFirstWindow else { return }
            if newValue { recordPaletteTarget(in: window) }
            window.isCommandPaletteVisible = newValue
        }
    }

    /// The palette is about to show in `window`: record the items that its
    /// commands act on before it takes the focus (`commandTarget(store:)`),
    /// and close the sidebar's tab preview, which must not show over the
    /// palette (issue 1377).
    private func recordPaletteTarget(in window: WindowState) {
        guard !window.isCommandPaletteVisible else { return }
        window.paletteTarget = liveCommandTarget(in: window)
        sidebarTabPreview.dismiss()
    }

    /// The key window's palette text (`WindowState.paletteQuery`).
    var commandPaletteQuery: String {
        get { keyOrFirstWindow?.paletteQuery ?? "" }
        set { keyOrFirstWindow?.paletteQuery = newValue }
    }

    /// The palette's screen shows a failed listing with Retry, so ⌘R is
    /// Retry (`PaletteResponder`).
    var paletteShowsRetry: Bool {
        keyOrFirstWindow?.paletteStack.last?.scope.failure?.retryable == true
    }

    /// Show the palette on `scope` alone. This replaces the screens that
    /// were up or that the last close kept. A different screen starts from
    /// its own text (`PaletteScope.initialQuery`: empty for a search),
    /// because text typed for one search means nothing to another.
    func openCommandPalette(scope: PaletteScopeID) {
        guard let window = keyOrFirstWindow else { return }
        if window.paletteScope != scope || window.paletteStack.count > 1 {
            window.showPaletteScope(scope)
            window.paletteQuery = window.paletteStack.last?.scope.initialQuery ?? ""
            window.paletteSelection = nil
        }
        recordPaletteTarget(in: window)
        window.isCommandPaletteVisible = true
    }

    /// Opens the palette on `path`, root first, with the breadcrumb of
    /// each screen (`WindowState.showPalettePath`). The text is the last
    /// screen's own text, and no row is selected.
    func openCommandPalette(path: [PaletteScopeID]) {
        guard let window = keyOrFirstWindow, !path.isEmpty else { return }
        window.showPalettePath(path)
        window.paletteQuery = window.paletteStack.last?.scope.initialQuery ?? ""
        window.paletteSelection = nil
        recordPaletteTarget(in: window)
        window.isCommandPaletteVisible = true
    }

    /// An extension's chord (`PaletteHotkeys`): toggles the palette on its
    /// root like a built-in screen's chord.
    func openCustomPalette(id: String) {
        customPalettes.reloadIfChanged()
        guard let target = customPalettes.rootTarget(id: id) else { return }
        toggleCommandPalette(scope: .custom(target))
    }

    /// A screen's own chord: shows the palette on `scope`, or closes it when
    /// that screen is already up — what ⌘P is to the root.
    func toggleCommandPalette(scope: PaletteScopeID) {
        if isCommandPaletteVisible, keyOrFirstWindow?.paletteScope == scope {
            isCommandPaletteVisible = false
        } else {
            openCommandPalette(scope: scope)
        }
    }

    /// Presents the password editor sheet in the window the user is in.
    func presentPasswordEditor(_ request: PasswordEditorRequest) {
        keyOrFirstWindow?.passwordEditor = request
    }

    private var windowPersistTask: Task<Void, Never>?

    /// Persist the window list after it changes.
    ///
    /// Opening, closing or repointing a window is not otherwise a project
    /// mutation, so nothing else would write it — the list only reached disk
    /// when some unrelated change happened to save. Gated on the launch
    /// restore having run, or the windows registering during startup would
    /// save over the very list they are about to be restored from.
    ///
    /// Debounced, because one caller is a geometry hook that fires on every
    /// frame of a sidebar drag, and another is the `activeProjectID` mirror,
    /// which runs on every project switch — each save is a synchronous JSON
    /// encode and atomic file write on the main thread. Quit does not depend
    /// on this: `persistForTermination` saves synchronously.
    func persistWindows() {
        guard hasRestoredSelection else { return }
        windowPersistTask?.cancel()
        windowPersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.persistState()
        }
    }

    /// The link to the model on the Mac server (design/010). The views read
    /// `model`, and every change goes through `writer`.
    @ObservationIgnored
    let modelConnection: ModelConnection
    /// The projects, their tabs and their panes, as the server has them.
    var model: ModelMirror { modelConnection.mirror }
    /// The one way to change the model: requests to the server.
    @ObservationIgnored
    let writer: ModelWriter

    /// Ordered pinned-tab records — the sidebar's pinned section. A record
    /// whose id matches a live tab of the pinned project (alias `pinned`)
    /// is loaded; the rest are unloaded (their sessions died) and rebuild
    /// from their declaration on selection. All mutation goes through
    /// `AppState+PinnedTabs.swift`.
    var pinnedRecords: [PinnedTabRecord] = []

    /// `pinned.yaml` I/O. Shares the project-file directory, so a test's
    /// injected `ProjectFileStore` tempdir isolates this file too.
    @ObservationIgnored
    var pinnedLayoutStore: PinnedLayoutStore

    /// The exact text of our own last `pinned.yaml` write — the baseline that
    /// detects external edits at the next write (see
    /// `writePinnedLayout`). nil = never written this run.
    @ObservationIgnored
    var pinnedLayoutLastWrittenText: String?

    /// Membership (record ids, in order) as of the last `pinned.yaml` write,
    /// so `persistState` only rewrites the file when the pinned SET changed
    /// — not on every model save. nil = no baseline yet, which also stops
    /// a pre-restore save from clobbering the user's file with an empty list.
    @ObservationIgnored
    var pinnedMembershipStamp: [UUID]?

    /// Auto-writes to `pinned.yaml` are paused because the on-disk file is
    /// unparseable (or lost its `path: <pinned>` marker) — overwriting would
    /// destroy the user's mid-edit work. Cleared when a later read parses.
    var pinnedLayoutSuspended = false

    /// Each pinned pane's last-seen foreground name, so the poll can tell
    /// when a pinned tab started or stopped a process — the trigger that
    /// re-captures its declaration (and rewrites `pinned.yaml`, debounced)
    /// so the respawn recipe tracks what's actually running, not just what
    /// ran at pin time.
    @ObservationIgnored
    var pinnedForegroundStamp: [UUID: String?] = [:]
    /// What the panes of pinned tabs and widgets ran at the last read
    /// (`AppState+Capture`), by pane.
    @ObservationIgnored
    var captureReadings: [UUID: CapturedReading] = [:]

    /// The debounced declaration-refresh write (see
    /// `notePinnedForegroundChangesIfNeeded`).
    @ObservationIgnored
    var pinnedDeclarationPersistWork: DispatchWorkItem?

    /// Gives a background pane its view off-screen (the incubator): a shell
    /// starts, or a document reads its file. A seam so unit tests of the
    /// eager pinned-tab launch never create real ghostty surfaces (and thus
    /// never spawn shells) inside the test host.
    ///
    /// The pane's view starts at the size that its tab has in the pane area
    /// of a window (`backgroundPaneSize`), not at the incubator's own size.
    @ObservationIgnored
    lazy var incubatePane: (Pane) -> Void = { [weak self] pane in
        SurfaceIncubator.shared.warm(pane, size: self?.backgroundPaneSize(of: pane))
    }

    /// The one dialog awaiting the user — a staged confirmation or a notice.
    /// Set through `present`, cleared through `confirmPendingDialog` /
    /// `dismissPendingDialog` (see `AppState+Dialogs`); presented by the one
    /// `PendingDialogAlert` per scene.
    var pendingDialog: PendingDialog?
    var postPaletteAction: (() -> Void)?
    private(set) var hasRestoredSelection = false
    /// Whether this launch started the pinned tabs. They start one time: a
    /// second start trusts a session list that does not have the sessions
    /// of the first start's new panes yet, and makes those panes again.
    @ObservationIgnored
    var hasStartedPinnedTabs = false

    /// Whether the start of the pinned tabs at launch is over. Until then,
    /// a window keeps a saved selection of the pinned project with rows
    /// that do not run yet: the start gives it its tabs
    /// (`leaveEmptyHiddenProjects(atLaunch:)`).
    @ObservationIgnored
    var hasFinishedStartingPinnedTabs = false

    /// Most-recent-first stack of project IDs. Persisted to UserDefaults.
    @ObservationIgnored
    private var projectRecency = RecencyStack<UUID>(limit: 50)
    private let recencyKey = "macterm.projectRecency"

    /// See `LayoutFileService.version`.
    var layoutFilesVersion: Int { layoutFiles.version }

    func noteLayoutFilesChanged() {
        layoutFiles.noteChanged()
    }

    /// The transient confirmation showing in `ToastOverlay`, if any. Only for
    /// outcomes that leave no visible trace — a success, or a keybind that
    /// had nothing to act on (`AppCommand.unavailableNotice`) — failures
    /// still raise a dialog, which a toast must never replace. The one
    /// exception is the updater: a failed update check or download is a toast
    /// (`UpdateToast`), because it asks for no decision.
    private(set) var activeToast: Toast?

    /// Install Server on Host… of a project's sidebar menu, after the user
    /// declined the server on that host (0057). The consent sheet asks again,
    /// on a terminal window. New panes there then get sessions.
    func installRemoteServer(on destination: String) {
        Task {
            var failure: Error?
            do {
                try await RemoteHosts.shared.installServer(destination)
            } catch {
                failure = error
            }
            showInstallNotice(on: destination, failure: failure)
        }
    }

    /// The notice of an install that ended. An install that a pane or a connect
    /// started shows only its failure (`RemoteHosts.onInstallFailed`): after a
    /// success, the pane shows its session or its file.
    func showInstallNotice(on destination: String, failure: Error?) {
        guard let toast = Self.installToast(on: destination, failure: failure) else { return }
        presentToast(toast.title, subtitle: toast.subtitle)
    }

    /// nil after a No or a Cancel, which are the user's own answers and not
    /// failures (issue 1414).
    static func installToast(on destination: String, failure: Error?) -> Toast? {
        guard let failure else {
            return Toast(
                title: String(localized: "Macterm installed its server on \(destination)"),
                subtitle: String(localized: "Sessions in new panes keep running when the connection stops.")
            )
        }
        guard let sentence = ServerInstallNotice.sentence(for: failure) else { return nil }
        return Toast(title: ServerInstallNotice.title(on: destination), subtitle: sentence)
    }

    /// Show `toast`, replacing any toast already up (the newest outcome is the
    /// one worth reading).
    func presentToast(_ title: String, subtitle: String? = nil, action: Toast.Action? = nil) {
        activeToast = Toast(title: title, subtitle: subtitle, action: action)
    }

    /// Dismiss the toast with `id` — a no-op if it was already replaced by a
    /// newer one, so a stale auto-dismiss can't cut the new toast short.
    func dismissToast(_ id: UUID) {
        guard activeToast?.id == id else { return }
        activeToast = nil
    }

    /// The Recent Tab cycle and the switcher's previews (#344).
    let tabCycler = TabCycler()

    /// Keeps the keys of a window while the field of a rename opens.
    @ObservationIgnored
    let renameKeys = RenameKeyHold()

    /// Keeps the keys for a new pane until its view has them.
    @ObservationIgnored
    let newPaneKeys = NewPaneKeys()

    /// The preview of a sidebar tab under the pointer (issue 0972).
    @ObservationIgnored
    lazy var sidebarTabPreview = SidebarTabPreview(tabCycler: tabCycler) { [weak self] in self }

    /// The pane area of each window, and when a new one settles, for the
    /// tabs that no window shows (`BackgroundTabLayout`).
    @ObservationIgnored
    lazy var paneAreas: PaneAreas = {
        let areas = PaneAreas()
        areas.isLayingOut = { [weak self] id in
            // The scene's own window draws before it attaches. Its sidebar
            // and its frame come after that.
            if self?.windowAdoptedBeforeRegistration?.id == id { return true }
            guard let self, let window = windows.first(where: { $0.id == id }),
                  let nsWindow = nsWindow(for: window)
            else { return false }
            return nsWindow.inLiveResize || WindowAppearance.isRestoringSidebarWidth(for: nsWindow)
        }
        areas.counts = { [weak self] id in
            guard let self, let window = windows.first(where: { $0.id == id }) else { return true }
            // Not minimized, and not hidden in place of a close.
            return nsWindow(for: window)?.isVisible ?? true
        }
        return areas
    }()

    /// Lays out one tab that no window shows at its size in a pane area, and
    /// returns the panes that got a new size. A seam so tests count the
    /// layouts without a surface.
    @ObservationIgnored
    var layOutBackgroundTab: (TerminalTab, CGSize) -> [Pane] = { tab, size in BackgroundTabLayout.layOut(tab, in: size) }

    /// Closes the scratch tabs that nobody used (Settings → General).
    @ObservationIgnored
    private(set) lazy var scratchTabCloser = ScratchTabCloser(appState: self)

    var isTabCycling: Bool { tabCycler.isCycling }

    /// The tab IDs the current cycle walks, most-recent-first, and where in
    /// that list the gesture currently sits — what the tab switcher overlay
    /// (#344) renders. Empty when no cycle is in flight.
    var tabCycleTabIDs: [UUID] { tabCycler.order }
    var tabCycleSelection: Int { tabCycler.index }
    var panePreviews: [UUID: PanePreview] { tabCycler.panePreviews }
    var paneContainerAspect: CGFloat? { tabCycler.paneContainerAspect }
    var isLivePreviewing: Bool { tabCycler.isLivePreviewing }

    /// The v1 snapshot, `workspaces_v3.json`: read once by the import
    /// (design/010 §8), never written.
    let v1TabsStore: V1TabsStore
    /// v1's `projects.json`: read once by the import, never written.
    @ObservationIgnored
    let v1ProjectsURL: URL
    /// `gui-state.json`: what only a window needs (design/010 §2).
    @ObservationIgnored
    let guiStateStore: GUIStateStore

    /// Whether the model could not be read: the server has no model, or a
    /// model that it cannot write. The first-run seed must not mistake an
    /// unread model for a fresh install, and nothing is ended on it.
    var snapshotLoadFailed: Bool { model.data == nil || model.readonly || guiStateStore.loadFailed }

    /// A `.retry` sweep is planned (`scheduleReconnectRetry`).
    @ObservationIgnored
    private var reconnectRetryPlanned = false
    /// The v1 sessions that this launch keeps. Tests hand in their own.
    @ObservationIgnored
    var keptV1Sessions = KeptV1Sessions.shared
    /// This launch could not import the v1 files (`importV1Files`).
    @ObservationIgnored
    var v1ImportFailed = false
    /// See `endIdleV1Sessions`.
    @ObservationIgnored
    var v1SessionsEnded = OnceFlag.preferences
    private var autoTileObserver: Any?

    /// Re-reads each pane's foreground process so tab names track the running
    /// command (`hx`, `btop`, …). This polls like tmux's `automatic-rename`,
    /// rather than relying on terminal title escapes: with shell integration
    /// (Starship/ghostty) the OSC title is prompt/cwd churn, not the command,
    /// and a program may never emit a usable title at all (a layout-spawned or
    /// eager-warmed pane, a process that sets no title). A poll catches every
    /// case — manual launches, layout restores, quits — within one interval,
    /// regardless of titles.
    ///
    /// The cadence is adaptive (`PollCadence`): 250ms only while something is
    /// moving (recent tab switch / keystroke / OSC title / execution
    /// transition, or a running command with the app frontmost), 1s when the
    /// app is active but idle, 2s when inactive with a window still visible,
    /// and fully stopped when nothing is on screen. Each interesting moment
    /// fires `notePollEvent()`, which resumes instantly — so title liveness is
    /// event-bounded, not interval-bounded, and an idle app costs nothing.
    @ObservationIgnored
    private var pollTimer: Timer?
    /// The delay `pollTimer` was scheduled with, so `reschedulePoll` can skip
    /// tearing down and rebuilding an identical timer — `.terminalPollEvent`
    /// fires often under a busy workload (every keystroke, output transition,
    /// OSC title), and each fire recomputed the same cadence and churned a new
    /// `Timer` + RunLoop registration for no behavior change.
    @ObservationIgnored
    private var pollTimerDelay: TimeInterval?

    @ObservationIgnored
    private var pollCadence = PollCadence()

    /// Whether the previous tick saw any `.running` pane; feeds
    /// `PollCadence.Context.isAnyPaneBusy` so a running command holds the
    /// fast cadence while the app is frontmost.
    @ObservationIgnored
    private var lastPollSawBusyPane = false

    @ObservationIgnored
    private var pollEventObservers: [Any] = []

    /// False stops the poll. No timer runs, and an event does not poll.
    /// Tests set it (`TestModel.appState`): the state's own tab move posts a
    /// poll event, and the poll then runs inside the test's call.
    @ObservationIgnored
    var pollsPanes = true {
        didSet {
            guard !pollsPanes else { return }
            pollTimer?.invalidate()
            pollTimer = nil
            pollTimerDelay = nil
        }
    }

    /// Every block-based observer token paired with the center it was added to,
    /// so `deinit` can remove them from the correct center.
    private let observerTokens = ObserverTokenStore()

    /// Injectable for tests (`PollCadence.Context` inputs). `NSApp` is nil
    /// while the SwiftUI `App` struct (and thus AppState) is constructed —
    /// before `NSApplicationMain` — so both closures must not force-unwrap:
    /// "no app yet" reads as inactive/invisible, which parks the poll until
    /// the first activation/occlusion event fires.
    @ObservationIgnored
    var isAppActive: () -> Bool = { NSApp?.isActive ?? false }

    /// Whether the key window draws a view of the pane now. Only the selected
    /// tab of a window is in the view tree, so a background tab's pane is in
    /// no window. This is a fact of the views, not of the model: when the
    /// terminal window is not key, a tab selection changes only the window's
    /// own choice, and the project's `activeTab` can name a tab that is not
    /// on screen.
    @ObservationIgnored
    var paneIsInKeyWindow: (Pane) -> Bool = { SurfaceRegistry.shared.view(of: $0)?.window?.isKeyWindow == true }

    /// Whether a new tab / split starts in the focused pane's cwd rather than
    /// the project directory (`Preferences.terminalNewTabFolder` and
    /// `terminalNewSplitFolder`), read from the loaded config. Injectable so tests drive both answers without
    /// a loaded config.
    @ObservationIgnored
    var newTabInheritsWorkingDirectory: () -> Bool = { GhosttyApp.shared.tabInheritsWorkingDirectory }
    @ObservationIgnored
    var newSplitInheritsWorkingDirectory: () -> Bool = { GhosttyApp.shared.splitInheritsWorkingDirectory }
    /// Settings → General → Opening Text Files, read when a file opens. Injectable
    /// so tests drive both placements without touching shared preferences.
    @ObservationIgnored
    var textFilePlacement: () -> TextFilePlacement = { Preferences.shared.textFilePlacement }

    /// Settings → General → Opening Text Files → Open Markdown files in a Markdown pane,
    /// read when Finder, Files or a ⌘-click opens a file. Injectable for the same reason.
    @ObservationIgnored
    var previewsMarkdownFiles: () -> Bool = { Preferences.shared.previewMarkdownFiles }

    /// What What's New keeps across launches (`WhatsNew.Store`). Observed:
    /// the bar of What's New goes away when the user ends the sessions.
    var whatsNewStore = WhatsNew.Store.live()

    /// The import of this launch found the files of v1: the launch is the
    /// update to v2, never a fresh install (`AppState.isFreshInstall`).
    @ObservationIgnored
    var importedV1Files = false

    /// This launch seeded the first run (`seedFirstRunIfNeeded`): a fresh
    /// install, which What's New does not open at (`WhatsNew.launchAction`).
    @ObservationIgnored
    var seededFreshInstall = false

    /// The launch had to open What's New and had no window. The first
    /// window that becomes key opens it (`openPendingWhatsNew`).
    @ObservationIgnored
    var opensWhatsNewAtKeyWindow = false

    /// The pinned tabs that showed only What's New at the last save. One
    /// that leaves the model loses its record (`forgetClosedWhatsNewRecords`).
    @ObservationIgnored
    var liveWhatsNewPinnedTabIDs: Set<UUID> = []

    /// The v1 sessions on remote hosts (`V1HostSessions`), read from the v1
    /// files the first time that What's New asks. Tests set it.
    @ObservationIgnored
    var v1HostSessionHosts: [V1HostSessions.Host]?

    /// Runs the end of the v1 host sessions. Tests hand in their own.
    @ObservationIgnored
    var endV1HostSessionsRun: V1HostSessions.Run = V1HostSessions.liveRun

    /// Whether Launch Services opens a clicked file with this app — the one
    /// case a click keeps its line. Injectable for the same reason.
    @ObservationIgnored
    var opensTextFileHere: (URL) -> Bool = { TextFileOpening.isDefaultApp(for: $0) }
    /// Opens a clicked file with its default app. Injectable for the same
    /// reason.
    @ObservationIgnored
    var openWithDefaultApp: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Writes the Dock badge (`AppState+BellBadge.swift`). Injectable so tests
    /// read the label without the hosting app's Dock tile. The default is the
    /// ONE AppKit write, `BellBadge.apply`.
    @ObservationIgnored
    var dockBadgeWriter: (String?) -> Void = { BellBadge.apply($0) }
    /// The label last handed to `dockBadgeWriter`, so a sync that changes
    /// nothing costs no AppKit round-trip (the badge is re-derived on every
    /// structural save). Written only by `syncDockBadge`.
    @ObservationIgnored
    var dockBadgeLabel: String?

    /// Any on-screen window counts — including the quick terminal's
    /// non-activating panel. The surface incubator's window is ordered out and
    /// never becomes visible, so it never keeps polling alive.
    @ObservationIgnored
    var isAnyWindowVisible: () -> Bool = {
        (NSApp?.windows ?? []).contains { $0.isVisible && $0.occlusionState.contains(.visible) }
    }

    /// The session paths of the panes. Injectable so tests can observe
    /// session kills without a real server.
    @ObservationIgnored
    var sessionClient: SessionClient = .live

    /// What a pane runs, from the shell of its session, for Save and Apply Layout. A
    /// test reads no process table.
    @ObservationIgnored
    var readLocalShell: (pid_t, MactermProtocol.TerminalState?) -> LayoutPaneReading? = {
        LayoutPaneReading.local(shell: $0, state: $1)
    }

    /// The projects whose Apply Layout reads the panes now.
    @ObservationIgnored
    private var applyingLayouts: Set<UUID> = []

    func isApplyingLayout(_ projectID: UUID) -> Bool {
        applyingLayouts.contains(projectID)
    }

    /// What the staged apply could not read in a pane that it closes, which
    /// its question and the CLI say. nil when it could read each one.
    @ObservationIgnored
    private(set) var layoutApplyUnread: UnreadPanes?

    /// Whether the panes of a host are plain ssh shells (`RemoteHost.isPlain`),
    /// which have no session to ask. A seam for a test.
    @ObservationIgnored
    var isPlainHost: (_ destination: String) -> Bool = { RemoteHosts.shared.hosts[$0]?.isPlain == true }

    /// The quick terminal's split state once this AppState has adopted it
    /// (`adoptQuickTerminal`) — the one whose tab the snapshot carries and
    /// whose sessions the reaper spares. Resolved lazily to the panel's
    /// singleton, or handed in at init by tests so a restore never writes
    /// into the shared one. See `AppState+QuickTerminal.swift`.
    @ObservationIgnored
    var adoptedQuickTerminal: QuickTerminalSplitState?

    /// Terminals on the desktop, in creation order. See
    /// `AppState+DesktopWidgets.swift`.
    var desktopWidgets: [DesktopWidget] = []

    /// The one desktop widget unlocked for editing, if any. In memory only:
    /// every widget launches locked.
    var editingDesktopWidgetID: UUID?

    /// The windows that draw `desktopWidgets`; nil under tests, which assert
    /// on the model alone.
    @ObservationIgnored
    weak var desktopWidgetPresenter: (any DesktopWidgetPresenting)?

    /// The screens widgets may sit on, the primary display (the one with
    /// the menu bar, `NSScreen.screens[0]`) first — where new widgets go and
    /// what `widgets.yaml` means by no `display:`. Injectable so placement
    /// tests don't depend on the machine's displays.
    @ObservationIgnored
    var desktopScreens: () -> [DesktopScreen] = {
        NSScreen.screens.map {
            DesktopScreen(name: $0.localizedName, visibleFrame: $0.visibleFrame, resolution: $0.frame.size)
        }
    }

    /// Where the system's own desktop widgets are, so ours line up with and
    /// never cover them (`NativeDesktopWidgets`). Injectable: tests must not
    /// see the machine's real widgets.
    @ObservationIgnored
    var nativeDesktopWidgetFrames: () -> [CGRect] = { NativeDesktopWidgets.frames() }

    /// `~/.config/macterm/widgets.yaml` (`AppState+DesktopWidgets`).
    @ObservationIgnored
    let widgetLayoutStore: WidgetLayoutStore
    /// The installed extensions and their palettes
    /// (`~/.config/macterm/extensions/`). Macterm reads them again when the
    /// palette opens.
    let customPalettes: CustomPaletteStore
    /// The arrangement of the cards, `~/.config/macterm/cards.yaml`
    /// (`CardLayout`).
    let cardLayout: CardLayout
    /// The last rows and the runs of each extension card in each
    /// project (`ExtensionCardRuns`).
    let cardRuns = ExtensionCardRuns()
    /// The palettes anyone can install, read from Macterm's repository for
    /// Settings → Extensions (`PaletteRegistry`); here so its hourly cache
    /// outlives the Settings window.
    let paletteRegistry = PaletteRegistry()
    /// Applies the extension updates that need no question. The app starts
    /// it after the launch restore. Tests and benchmarks never do.
    @ObservationIgnored
    private(set) lazy var extensionAutoUpdater = ExtensionAutoUpdater(
        registry: paletteRegistry,
        store: customPalettes
    ) { [weak self] names in
        let title = names.count == 1 ? String(localized: "Extension updated") : String(localized: "Extensions updated")
        self?.presentToast(title, subtitle: names.joined(separator: ", "))
    }

    /// The exact text of our last `widgets.yaml` write — anything else on
    /// disk is an edit to absorb before the next write.
    @ObservationIgnored
    var widgetLayoutLastWrittenText: String?

    /// Auto-writes paused because `widgets.yaml` doesn't parse.
    @ObservationIgnored
    var widgetLayoutSuspended = false

    /// The widgets our last `widgets.yaml` write listed — the only ones an
    /// entry can have been removed FROM. A widget created since that write
    /// is unknown to the file on disk, not removed by the user.
    @ObservationIgnored
    var widgetLayoutLastWrittenIDs: Set<UUID> = []

    /// Widgets whose `widgets.yaml` entry the user removed while Macterm ran:
    /// still alive — a half-saved file must never kill a shell — but left out
    /// of every write, so the next launch removes them as the file says.
    @ObservationIgnored
    var unlistedDesktopWidgetIDs: Set<UUID> = []

    /// Restored widgets not drawn yet: they wait for zmx to say whether their
    /// sessions survived, so a dead one respawns from its recipe instead of
    /// a surface reattaching to an empty shell first.
    @ObservationIgnored
    var pendingDesktopWidgetMaterialize: Set<UUID> = []

    /// Refresh policy for the session listing behind `outdatedSessions`:
    /// refresh on session lifecycle events plus a 30s reconcile TTL — never
    /// per tick.
    @ObservationIgnored
    private var zmxRefreshGate = ZmxRefreshGate()

    /// Drops overlapping session listings so a slow one can't pile up
    /// behind the poll.
    @ObservationIgnored
    private var zmxRefreshInFlight = false

    /// The local sessions that run an older build than the app
    /// (`SessionBuild`), from the last listing. A tab with one shows a
    /// badge, and Restart Session ends them (`AppState+SessionRestart`).
    var outdatedSessions: Set<String> = []

    /// Central project-file store (`~/.config/macterm/projects`). Injectable
    /// so tests never read or write the user's real directory.
    /// The project layout files.
    @ObservationIgnored
    let layoutFiles: LayoutFileService

    /// The retired app-wide panel value, read once at the restore
    /// (`Preferences.takeLegacyProjectMemoryPanelVisible`). Injectable so a
    /// test does not share the preference with tests that run beside it.
    @ObservationIgnored
    private let legacyPanelVisible: () -> Bool
    var projectFiles: ProjectFileStore { layoutFiles.projectFiles }

    init(
        modelConnection: ModelConnection,
        v1TabsStore: V1TabsStore = V1TabsStore(),
        guiStateStore: GUIStateStore = GUIStateStore(),
        v1ProjectsURL: URL = FileStorage.fileURL(filename: "projects.json"),
        projectFiles: ProjectFileStore = ProjectFileStore(),
        paletteHotkeys: PaletteHotkeys = .shared,
        quickTerminal: QuickTerminalSplitState? = nil,
        legacyPanelVisible: @escaping () -> Bool = { Preferences.shared.takeLegacyProjectMemoryPanelVisible() }
    ) {
        self.modelConnection = modelConnection
        writer = ModelWriter(connection: modelConnection)
        self.v1TabsStore = v1TabsStore
        self.guiStateStore = guiStateStore
        self.v1ProjectsURL = v1ProjectsURL
        self.legacyPanelVisible = legacyPanelVisible
        layoutFiles = LayoutFileService(projectFiles: projectFiles)
        pinnedLayoutStore = PinnedLayoutStore(directoryURL: projectFiles.configDirectoryURL)
        widgetLayoutStore = WidgetLayoutStore(directoryURL: projectFiles.configDirectoryURL)
        customPalettes = CustomPaletteStore(configDirectoryURL: projectFiles.configDirectoryURL, hotkeys: paletteHotkeys)
        cardLayout = CardLayout(store: CardLayoutStore(directoryURL: projectFiles.configDirectoryURL))
        if let quickTerminal { adoptQuickTerminal(quickTerminal) }
        writer.onFocusedPane = { [newPaneKeys] pane in
            if pane.sessionName != nil { newPaneKeys.expect(pane: pane.id) }
        }
        restoredWindowKeys.showsPane = { [weak self] in self?.showsPane($0) }
        writer.onError = { [weak self] reason in
            self?.presentToast(String(localized: "The change did not apply"), subtitle: reason)
        }
        model.onActiveTabChanged = { [weak self] projectID in self?.projectActiveTabDidChange(projectID) }
        model.onPanesRemoved = { [weak self] panes, records in self?.panesLeftModel(panes, records: records) }
        model.onProjectsRemoved = { [weak self] ids in self?.projectsLeftModel(ids) }
        model.onTabsMoved = { [weak self] moves in self?.tabsMovedInModel(moves) }
        model.onForeignTabListChanged = { [weak self] projects in self?.tabListChangedByAnotherClient(projects) }
        model.onProjectsMoved = { [weak self] moves in self?.projectsMovedInModel(moves) }
        model.onTabsChanged = { [weak self] ids in self?.layOutBackgroundTabs(ids: ids) }
        model.onProjectsEmptied = { [weak self] _ in self?.leaveEmptyHiddenProjects() }
        modelConnection.onInstall = { [weak self] state in self?.modelDidInstall(state) }
        let autoTileToken = NotificationCenter.default.addObserver(
            forName: .autoTilingEnabledDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebalanceAllTabsIfEnabled() }
        }
        autoTileObserver = autoTileToken
        observerTokens.append(center: NotificationCenter.default, token: autoTileToken)
        let restored = (Preferences.defaults.stringArray(forKey: recencyKey) ?? [])
            .compactMap { UUID(uuidString: $0) }
        projectRecency = RecencyStack<UUID>(limit: 50, items: restored)

        let center = NotificationCenter.default
        let systemCenter = NSWorkspace.shared.notificationCenter
        let onEvent: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.notePollEvent() }
        }
        // A minimized window's pane area does not count
        // (`PaneAreas.counts`), so the tabs that no window shows follow.
        let onVisibility: @Sendable (Notification) -> Void = { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated { self?.terminalWindowVisibilityChanged(window) }
        }
        let tokens: [(NotificationCenter, NSObjectProtocol)] = [
            (center, center.addObserver(forName: .terminalPollEvent, object: nil, queue: .main, using: onEvent)),
            (center, center.addObserver(forName: .terminalSurfaceSized, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.claimLeadershipForKeyWindow() }
            }),
            (center, center.addObserver(forName: .terminalSessionLead, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.claimLeadershipForKeyWindow() }
            }),
            (center, center.addObserver(
                forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Coming to the front is both a poll event and the user
                    // looking at whatever tab is showing (`AppState+BellBadge`).
                    self?.markActiveTabSeenOnActivation()
                    self?.notePollEvent()
                }
            }),
            (center, center.addObserver(
                forName: NSApplication.didResignActiveNotification, object: nil, queue: .main, using: onEvent
            )),
            (center, center.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main, using: onEvent
            )),
            (center, center.addObserver(
                forName: NSWindow.didMiniaturizeNotification, object: nil, queue: .main, using: onVisibility
            )),
            (center, center.addObserver(
                forName: NSWindow.didDeminiaturizeNotification, object: nil, queue: .main, using: onVisibility
            )),
            // Wake is on NSWorkspace's own center, not the default one. A
            // timer whose fire date passed during sleep also fires once on
            // wake; `noteEvent` coalescing absorbs the double tick.
            (systemCenter, systemCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.notePollEvent()
                    self?.scratchTabCloser.evaluate()
                }
            }),
            (center, center.addObserver(
                forName: .zmxSessionsChanged, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.zmxRefreshGate.noteSessionLifecycle()
                    self?.notePollEvent()
                }
            }),
            // The Dock badge (`BellBadge`) is derived state: derived again when
            // a pane's attention flags change.
            (center, center.addObserver(
                forName: .paneAttentionDidChange, object: nil, queue: .main
            ) { [weak self] note in
                guard let paneID = note.object as? UUID else { return }
                MainActor.assumeIsolated { self?.paneAttentionDidChange(paneID: paneID) }
            }),
        ]
        pollEventObservers = tokens.map(\.1)
        observerTokens.append(contentsOf: tokens.map { (center: $0.0, token: $0.1) })
        pollNow()
    }

    deinit {
        // Remove every block-based observer from the center each was added to.
        // Production runs one app-lifetime instance, but tests build fresh
        // AppStates — without this, their observers accumulate on the shared
        // centers and dead instances' blocks keep firing into a nil weak self.
        // The poll timer self-cleans: it's non-repeating with a `[weak self]`
        // closure, so a dead instance's timer fires once into nil and stops.
        observerTokens.removeAllObservers()
    }

    // MARK: - Poll scheduling

    /// An instant-resume trigger for the poll (see `PollCadence.noteEvent`).
    func notePollEvent() {
        guard pollsPanes else { return }
        if pollCadence.noteEvent(at: Date()) {
            pollNow()
        } else {
            // Coalesced — but the mode may still have shortened (idle → fast
            // right after a tick), so re-arm at the new cadence.
            reschedulePoll()
        }
    }

    private func pollNow() {
        guard pollsPanes else { return }
        // Before the work: the refresh publishes execution-state transitions
        // that fire `notePollEvent`, and the fresh poll timestamp turns those
        // into coalesced no-ops instead of recursive polls.
        pollCadence.notePolled(at: Date())
        refreshOutdatedSessionsIfDue()
        settleAllPanes()
        reschedulePoll()
    }

    /// List the sessions when the gate says so (session lifecycle event, or
    /// the 30s reconcile TTL), and keep the ones of an older build. A failed
    /// listing keeps the last answer: nothing is known.
    private func refreshOutdatedSessionsIfDue() {
        guard !zmxRefreshInFlight, sessionClient.isBundled() else { return }
        guard zmxRefreshGate.shouldRefresh(now: Date()) else { return }
        zmxRefreshInFlight = true
        Task { [weak self, sessionClient] in
            let sessions = await sessionClient.listSessions()
            let outdated = sessions.map { SessionBuild.outdatedNames(in: $0, app: .bundled) }
            await MainActor.run {
                self?.zmxRefreshInFlight = false
                if let outdated, self?.outdatedSessions != outdated { self?.outdatedSessions = outdated }
            }
        }
    }

    private func reschedulePoll() {
        let context = PollCadence.Context(
            isAppActive: isAppActive(),
            isAnyWindowVisible: isAnyWindowVisible(),
            isAnyPaneBusy: lastPollSawBusyPane
        )
        guard let delay = pollCadence.nextDelay(at: Date(), context: context) else {
            pollTimer?.invalidate()
            pollTimer = nil
            pollTimerDelay = nil
            return
        }
        // A running timer with the same cadence needs no change — rebuilding it
        // (invalidate + new Timer + RunLoop.add) on every `.terminalPollEvent`
        // is pure churn under a busy workload. Only rebuild when the delay
        // actually changed (or no timer is scheduled). The one-shot timer
        // clears `pollTimer` when it fires, so a nil timer here always rebuilds.
        if let existing = pollTimer, existing.isValid, pollTimerDelay == delay { return }
        pollTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollNow() }
        }
        timer.tolerance = delay * 0.1
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        pollTimerDelay = delay
    }

    /// Settle the quiet runs of every pane, and mark seen what the key window
    /// shows. The foreground needs no poll: each pane's session reports it
    /// (`Pane.applyForeground`).
    func settleAllPanes() {
        var sawBusyPane = false
        for (projectID, tab) in model.allTabs {
            for pane in tab.splitRoot.allPanes() {
                if pane.executionState == .running { sawBusyPane = true }
                markSeenIfActive(paneID: pane.id, projectID: projectID)
            }
        }
        lastPollSawBusyPane = sawBusyPane
        // A pinned pane's foreground changing (a command started or ended) is
        // the cue to re-capture its tab's declaration, so the respawn recipe
        // tracks what the tab is actually doing — not just what it did at pin
        // time. Cheap in steady state: a name compare per pinned pane.
        notePinnedForegroundChangesIfNeeded()
    }

    private func recordProjectVisit(_ projectID: UUID) {
        projectRecency.push(projectID)
        Preferences.defaults.set(projectRecency.items.map(\.uuidString), forKey: recencyKey)
    }

    /// Recently-visited projects, filtered to only those still present in the store.
    func recentProjects(from projects: [Project], limit: Int = 5) -> [Project] {
        let valid = Set(projects.map(\.id))
        let byID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        return projectRecency.top(limit, in: valid).compactMap { byID[$0] }
    }

    /// The auto-tiling preference changed: the server takes it as the
    /// default `rebalance` of a request, and every tab is made even.
    private func rebalanceAllTabsIfEnabled() {
        writer.modelOptions(autoTiling: Preferences.shared.autoTilingEnabled)
        guard Preferences.shared.autoTilingEnabled else { return }
        for (_, tab) in model.allTabs {
            writer.tabRebalance(tab.id)
        }
        persistState()
    }

    // MARK: - The model on the server

    /// After each `state.subscribe`: the first at launch, and the one after
    /// each new connection. The first launch with no import imports v1's
    /// files (design/010 §8).
    private func modelDidInstall(_ state: MactermProtocol.StateSubscribe.Result) {
        // A close made while the app was not connected comes in no batch
        // (issue 1362).
        leaveEmptyHiddenProjects()
        writer.modelOptions(autoTiling: Preferences.shared.autoTilingEnabled)
        guard let data = state.model, !state.readonly, !data.importedV1 else { return }
        importV1Files()
    }

    /// The panes that left the model, in any request of any client: their
    /// surfaces go (the closing ghost first), and a remote pane's session
    /// ends over its host's link, because the server has no link to a host
    /// (design/010 §5). The server ends a local pane's session itself, but
    /// it does not know a v1 session: the app ends that one.
    private func panesLeftModel(_ panes: [Pane], records: [MactermProtocol.PaneRemoved]) {
        let gone = Dictionary(panes.map { (model.wire($0.id), $0) }, uniquingKeysWith: { first, _ in first })
        for record in records where record.host != nil {
            gone[record.id]?.killPersistentSession(using: sessionClient)
        }
        endV1Sessions(of: panes)
        if tabCycler.forgetPreviews(of: panes) || sidebarTabPreview.involves(panes) { sidebarTabPreview.dismiss() }
        for pane in panes {
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }
    }

    // MARK: - Restore / Save

    /// The launch restore, in its one order: the GUI state, then the
    /// first-run seed, then the pinned tabs. The seed adds a pinned record,
    /// so the pinned tabs start after it (`hasStartedPinnedTabs`).
    /// Returns the start of the pinned tabs, for the tests.
    @discardableResult
    func restoreAtLaunch(projectStore: ProjectStore) -> Task<Void, Never> {
        restoreSelection(projects: projectStore.projects)
        seedFirstRunIfNeeded(projectStore: projectStore)
        return Task { await materializeRestoredPinnedTabs() }
    }

    func restoreSelection(projects: [Project]) {
        logger.info("restoreSelection: \(projects.count, privacy: .public) projects")
        hasRestoredSelection = true
        let v1 = keepBusyV1Sessions()
        let gui = guiStateStore.load()
        // The retired value is read (and removed) only when a window can
        // take it.
        let windows = gui?.windows ?? []
        savedWindowSnapshots = windows.isEmpty
            ? []
            : WindowSnapshot.adoptingLegacyPanelVisibility(windows, legacyVisible: legacyPanelVisible())
        lastSavedWindows = windows.isEmpty ? nil : savedWindowSnapshots
        // Pinned tabs: records first, then the launch reconcile against
        // `pinned.yaml` (the file is authoritative for membership — see
        // AppState+PinnedTabs). Tabs whose sessions died rebuild from their
        // declaration, async, after the server says which sessions survived.
        restorePinnedState(gui?.pinned ?? [])
        scratchTabCloser.restore(gui?.scratchTabsUnusedSince)
        reconcilePinnedLayoutAtLaunch(projects: projects)
        // The quick terminal is a hidden project of the model.
        restoreQuickTerminal()
        // `widgets.yaml` decides which widgets exist.
        let restoredWidgets = restoreDesktopWidgets(gui?.desktopWidgets ?? [])
        reconcileWidgetLayoutAtLaunch()
        Task { await materializeRestoredDesktopWidgets(restoredWidgets) }
        if let id = Preferences.shared.activeProjectID, let project = model.project(id), project.isSelectable {
            // A project of the top or the bottom section shows only while
            // it has a tab, or rows that the launch starts (issue 1362).
            if windowCanShow(project) {
                activeProjectID = id
                if project.isTreeProject { recordProjectVisit(id) }
                markActiveTabSeen(projectID: id)
                warmFocusedProject()
            }
        }
        // A model that did not read gives no names: nothing is ended (an
        // empty claim set would mark every live session an orphan).
        guard !snapshotLoadFailed else { return }
        if let v1 { endIdleV1Sessions(v1) }
        sweepLocalOrphans()
        sweepUnclaimedV1Sessions()
    }

    /// The windows of the last save that had any: a save while no window
    /// is registered (launch, quit), or before the launch window has its
    /// entry, keeps them.
    @ObservationIgnored
    private var lastSavedWindows: [WindowSnapshot]?

    /// Writes what only the GUI keeps (`gui-state.json`), and gives the
    /// server the live folder of each pane (`pane.set`), so that a pane
    /// whose session is gone (a restart of the Mac) starts its new shell
    /// where the user was. Every change ends here, so it is also where the
    /// windows' surfaces follow the model.
    func persistState() {
        settleWindowSelections()
        // Any change can have made a tab inside the pinned project (CLI `tab
        // new`, a pane separated into it, a merge): it gets a record.
        syncPinnedRecordsWithModel()
        syncPaneFolders()
        // A closed or unloaded tab takes its bell out of the count with it.
        syncDockBadge()
        // Before the restore, and with no model, the GUI state is not known:
        // a write would lose it.
        guard hasRestoredSelection, model.data != nil else { return }
        let snapshots = windowSnapshots()
        lastSavedWindows = snapshots
        guiStateStore.save(GUIStateFile(
            version: GUIStateStore.currentVersion,
            windows: snapshots,
            pinned: pinnedRecords.map { PinnedRecordState(id: $0.id, declaration: $0.declaration, originProjectID: $0.originProjectID) },
            desktopWidgets: desktopWidgetStates(),
            scratchTabsUnusedSince: scratchTabCloser.saved
        ))
    }

    /// The windows for the next launch: the open ones, and the saved ones that
    /// this launch did not open yet, in the saved order. Without them, a quit, a crash or a kill
    /// during a launch loses those windows (issue 1517).
    private func windowSnapshots() -> [WindowSnapshot]? {
        // The launch window has no saved entry yet, or it has one and is not
        // in the list.
        if !savedWindowSnapshots.isEmpty || windowAdoptedBeforeRegistration != nil { return lastSavedWindows }
        let unopened = (windowsThatNeverOpened + pendingWindowRestores).sorted { $0.place < $1.place }
        guard !(windows.isEmpty && unopened.isEmpty) else { return lastSavedWindows }
        var snapshots = windows.map { snapshot(of: $0) }
        var places = windows.map(\.savedPlace)
        for window in unopened {
            let index = WindowRegistry.index(forSavedPlace: window.place, among: places)
            snapshots.insert(window.snapshot, at: index)
            places.insert(window.place, at: index)
        }
        // The user closed each open window: the next one to open is in front.
        if windows.isEmpty, let next = pendingWindowRestores.first, let index = places.firstIndex(of: next.place) {
            snapshots[index].isKey = true
        }
        return snapshots
    }

    private func snapshot(of window: WindowState) -> WindowSnapshot {
        WindowSnapshot(
            activeProjectID: window.activeProjectID,
            sidebarWidth: window.sidebarWidth,
            // No window is key in a launch behind another app: the launch
            // window was in front at the last quit.
            isKey: window.id == (keyWindowID ?? launchWindow?.id),
            // On the project screen: the tab that the screen replaced.
            activeTabID: window.activeProjectID.flatMap {
                selectedTab(for: $0, in: window)?.id ?? window.activeTabIDs[$0]
            },
            sidebarVisible: window.sidebarVisible,
            projectMemoryPanelVisible: window.projectMemoryPanelVisible,
            frame: window.frame,
            expandedProjectIDs: window.expandedRows.sorted { $0.uuidString < $1.uuidString },
            showsProjectScreen: window.showsProjectScreen ? true : nil
        )
    }

    /// Gives the server each pane's folder where it differs from the
    /// model's: the live folder of a local pane (OSC 7, else the kernel's
    /// cwd of its foreground), and the host folder of a remote pane.
    private func syncPaneFolders() {
        for (_, tab) in model.allTabs {
            for pane in tab.splitRoot.allPanes() {
                guard let value = model.paneValue(pane.id) else { continue }
                if pane.isRemote {
                    let live = SurfaceRegistry.shared.view(of: pane)?.currentPwd.flatMap { HostCommands.isSafeHostFolder($0) ? $0 : nil }
                    if let folder = live ?? pane.hostSessionDirectory, folder != value.hostSessionDir {
                        writer.paneSet(pane.id, hostSessionDirectory: folder)
                    }
                } else if let live = SurfaceRegistry.shared.view(of: pane)?.currentPwd ?? ProcessInspector
                    .foregroundWorkingDirectory(forPane: pane),
                    live != value.cwd
                {
                    writer.paneSet(pane.id, cwd: live)
                }
            }
        }
    }

    // MARK: - Project

    /// Select a project in a specific window (#345). Everything after the
    /// selection itself is app-wide — warming shells, sweeping orphans,
    /// reconnecting remote panes — because those follow the project the user
    /// is now in, whichever window that is.
    func selectProject(_ project: Project, in window: WindowState?) {
        // Only the key window moves the app-wide mirror; a selection made in a
        // background window must not repoint polling at it.
        if window == nil || keyWindowID == window?.id {
            // The didSet of `activeProjectID` moves the key window to the
            // project, aligns its tab and settles the windows' surfaces.
            selectProject(project)
        } else {
            window?.activeProjectID = project.id
            recordProjectVisit(project.id)
            // The window now selects a tab of this project.
            settleWindowSelections()
        }
    }

    /// Show any project that a window can select: the pinned project has
    /// its own path (`selectPinnedProject`); every other project is a plain
    /// selection. Intents use it (design/010 §11).
    func select(project: Project) {
        guard project.isSelectable else { return }
        if project.sidebar == .top {
            selectPinnedProject()
        } else {
            selectProject(project)
        }
    }

    func selectProject(_ project: Project) {
        logger.debug("selectProject: \(project.name, privacy: .public)")
        activeProjectID = project.id
        if project.isTreeProject { recordProjectVisit(project.id) }
        markActiveTabSeen(projectID: project.id)
        reconnectDroppedRemotePanes(trigger: .projectSelected)
        warmFocusedProject()
        // A project selection changes no tab selection (the poll's usual
        // wake signal), so bump it directly.
        notePollEvent()
    }

    /// Start the shells for every tab of the focused project, not just the
    /// active one — so a multi-tab project (e.g. from a declarative layout) has
    /// all its processes running on open. Other projects stay lazy. The active
    /// tab is created by SwiftUI as usual, unless the project screen hides it;
    /// the rest are warmed off-screen via `SurfaceIncubator`.
    func warmFocusedProject() {
        guard let projectID = activeProjectID else { return }
        warmStaggered(Self.panesToWarm(
            tabs: model.tabs(of: projectID),
            activeTabID: tabBehindProjectScreen(of: projectID) == nil ? model.activeTabID(of: projectID) : nil
        ))
    }

    /// The active tab of a project, when a window shows the
    /// project screen in its place and no window draws it. With no window at
    /// all it is nil: the launch warms before the window comes, and that
    /// window can draw the tab at its real size.
    private func tabBehindProjectScreen(of projectID: UUID?) -> TerminalTab? {
        guard let projectID, let project = model.project(projectID),
              let tab = model.activeTab(of: projectID),
              renderingWindows.contains(where: { showsProjectScreen(project, in: $0) }),
              !isShown(tab, in: projectID)
        else { return nil }
        return tab
    }

    /// Give the tab behind the project screen its view off-screen, as the
    /// project's other tabs have (`warmFocusedProject`), so that its sidebar
    /// row has a preview (issue 1296). Every change of the key window and
    /// every restored window calls it, so it takes only the panes with no view.
    private func warmTabBehindProjectScreen(of projectID: UUID?) {
        guard let tab = tabBehindProjectScreen(of: projectID) else { return }
        warmStaggered(tab.splitRoot.allPanes().filter { SurfaceRegistry.shared.contentView(of: $0) == nil })
    }

    /// Every incubated pane gets the rendered pane's exit classifier, whether
    /// warmed at project selection, pinned restore, or CLI creation. Read its
    /// project at exit time: a tab may have moved since it was warmed.
    /// A pane that shows a document gets its view, so the previews have its
    /// picture, and has no shell to start.
    private func warmPane(_ pane: Pane) {
        incubatePane(pane)
        SurfaceRegistry.shared.surfaces(of: pane)[0].terminal?.nsView?.onProcessExit = { [weak self, weak pane] in
            guard let self, let pane else { return }
            self.handleProcessExit(pane.id, projectID: pane.projectID)
        }
    }

    /// Start panes' shells off-screen, staggered 125ms apart: each warm is a
    /// login shell (PAM, rc files) and — when restoring — a `zmx attach`
    /// reattaching a daemon, and firing them all in one tick multiplies
    /// launch pressure with pane count (cmux hit a relaunch memory/PAM storm
    /// doing exactly this). The warm is idempotent, so a pane the user views
    /// before its slot just spawns early via SwiftUI and the delayed warm
    /// no-ops. All paths use `warmPane` so never-viewed shells still close
    /// their panes (or unload pinned tabs) when they exit.
    ///
    /// At a launch they wait for the pane area (`holdWarmsUntilPaneArea`).
    func warmStaggered(_ panes: [Pane]) {
        if let held = heldWarms {
            heldWarms = held + panes.filter { pane in !held.contains { $0 === pane } }
            return
        }
        for (index, pane) in panes.enumerated() {
            if index == 0 {
                warmPane(pane)
                continue
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.125 * Double(index)) { [weak self, weak pane] in
                guard let self, let pane else { return }
                self.warmPane(pane)
            }
        }
    }

    /// The panes of `warmStaggered` that wait for the pane areas of the
    /// restored windows. Nil when none waits.
    @ObservationIgnored
    private var heldWarms: [Pane]?

    /// The longest wait of `holdWarmsUntilPaneArea`.
    static let paneAreaTimeout: TimeInterval = 5

    /// The launch calls it before its restore: the panes that no window
    /// draws start when each restored window settled its pane area, so they
    /// attach to their sessions at the size that they keep.
    ///
    /// An attach at another size, and the change to the real size after it,
    /// wrap the session's lines two times. Rows of the scrollback then come
    /// into the screen: a screen that the program cleared starts with the end
    /// of an old line (UI review 1314). A window has another width until its
    /// sidebar has its saved one.
    ///
    /// After `timeout` the panes start with the areas that are there: a
    /// window that draws nothing gives none.
    func holdWarmsUntilPaneArea(timeout: TimeInterval = paneAreaTimeout) {
        guard heldWarms == nil else { return }
        heldWarms = []
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            self?.releaseHeldWarms()
        }
    }

    /// A window settled its pane area: start the panes that wait, unless
    /// another restored window did not settle yet.
    func releaseHeldWarmsWhenSettled() {
        guard showsRestoredWindows, windows.allSatisfy({ paneAreas.isSettled($0.id) }) else { return }
        releaseHeldWarms()
    }

    /// Start the panes that waited, but not those that closed since.
    private func releaseHeldWarms() {
        guard let held = heldWarms else { return }
        heldWarms = nil
        let live = Set(model.allTabs.flatMap { $0.tab.splitRoot.allPanes().map(\.id) })
        warmStaggered(held.filter { live.contains($0.id) })
    }

    /// Every new pane comes here, with or without the focus (issue 1286): a
    /// pane that no window draws gets its view off-screen, so its shell
    /// starts and its tab has a picture for the previews. The focus does not
    /// show a tab of another project, or a background tab of a split.
    ///
    /// Let SwiftUI start visible children at their actual split size, not the
    /// incubator's oversized grid. An ordered-out owner's SwiftUI tree still
    /// mounts new children (covered by the hidden-window E2E). Zoom is different:
    /// the recursive split view does not mount the hidden child at all.
    func warmIfUnrendered(_ pane: Pane, in tab: TerminalTab) {
        let hiddenByZoom = tab.zoomedPaneID.map { $0 != pane.id } ?? false
        if hiddenByZoom || !isShown(tab, in: pane.projectID) {
            warmPane(pane)
        }
    }

    /// The new panes of a tab that exists already (a split, a grid, a
    /// Markdown pane), each through `warmIfUnrendered`. When no window draws
    /// the tab, its other panes that have no view start too (issue 1296): the
    /// first tab of a project that was only added waits for a window
    /// (`projectAdded`), but the user gave a command for it, and a tab with a
    /// pane without a view has no preview.
    func warmNewPanes(_ panes: [Pane], in tab: TerminalTab) {
        for pane in panes {
            warmIfUnrendered(pane, in: tab)
        }
        guard let projectID = model.projectID(ofTab: tab.id), !isShown(tab, in: projectID) else { return }
        let new = Set(panes.map(\.id))
        warmStaggered(tab.splitRoot.allPanes().filter {
            !new.contains($0.id) && SurfaceRegistry.shared.contentView(of: $0) == nil
        })
    }

    /// Whether a window draws `tab` now.
    func isShown(_ tab: TerminalTab, in projectID: UUID) -> Bool {
        renderingWindows.contains {
            $0.activeProjectID == projectID && selectedTab(for: projectID, in: $0)?.id == tab.id
        }
    }

    /// Panes whose shells should be eagerly started: every pane in every tab
    /// except the active tab (SwiftUI starts the active tab's panes when it
    /// renders them). Pure, so it's unit-testable without surfaces.
    static func panesToWarm(tabs: [TerminalTab], activeTabID: UUID?) -> [Pane] {
        tabs
            .filter { $0.id != activeTabID }
            .flatMap { $0.splitRoot.allPanes() }
    }

    // MARK: - Remote reconnect (#281)

    /// What woke the reconnect sweep. The host's backoff gates every
    /// trigger, except `.hostAnswered`, which clears it.
    enum ReconnectTrigger: String {
        case wake
        case activate
        case projectSelected
        case network
        /// A login brought a host's link back (`.remoteHostDidConnect`).
        case hostConnected
        /// A roaming link heard its host after a gap
        /// (`.remoteHostDidAnswer`). The host's lost panes try now, with no
        /// backoff (`RemoteReconnectPolicy.clear`).
        case hostAnswered
        /// A pane became lost: its link stopped, or a try failed
        /// (`.remoteLinkDidStop`).
        case linkStopped
        /// The next sweep while lost panes remain (`reconnectRetryInterval`).
        case retry
    }

    /// How often the sweep runs again while the active project has a lost
    /// pane and the app is active. Each host's backoff gates its tries.
    static let reconnectRetryInterval: TimeInterval = 5

    /// Let the active project's lost remote panes connect again: panes whose
    /// connection stopped while their session lives on the host. Each host
    /// (`RemoteHost.reconnect`) wakes its lost panes after its backoff, and
    /// the attach replays the session's screen. These tries never ask the
    /// user anything: a login that needs an answer waits for a key in the
    /// pane.
    ///
    /// The triggers (system wake, a network change, app activation, project
    /// selection, a pane that became lost) run a sweep, and while a lost pane
    /// remains, the sweep runs again every `reconnectRetryInterval` while the
    /// app is active. The host's backoff (`RemoteReconnectPolicy`, one for
    /// each host) tries an unreachable host at most once a minute. Active
    /// project only; other projects reconnect via `.projectSelected` when
    /// opened. A key in a lost pane connects at once, with no backoff.
    /// `destination`: only the panes of this host (`.hostConnected`,
    /// `.hostAnswered`). A host that answers again (`.hostAnswered`) clears
    /// its backoff: it is one event for each heal, so it adds no load while
    /// the host is down.
    func reconnectDroppedRemotePanes(trigger: ReconnectTrigger, destination: String? = nil) {
        guard Preferences.shared.reconnectRemotePanes else { return }
        guard !AppTerminationState.isTerminating else { return }
        // A login may ask, and its sheet brings the app to the front. A wake
        // or a network change while the user is in another app waits for the
        // activation, which is a trigger too.
        // A host's own event (a login, a roaming link that hears the host after a gap) is
        // about that host and asks nothing more: it runs at once.
        let runsWhileInactive: Set<ReconnectTrigger> = [.activate, .projectSelected, .hostConnected, .hostAnswered]
        guard runsWhileInactive.contains(trigger) || NSApp.isActive else { return }
        guard let projectID = activeProjectID else { return }
        let lost = Self.lostDestinations(model.tabs(of: projectID).flatMap { $0.splitRoot.allPanes() }, destination: destination)
        guard !lost.isEmpty else { return }
        scheduleReconnectRetry()
        logger.info("reconnect(\(trigger.rawValue, privacy: .public)): \(lost.count, privacy: .public) host(s) with lost panes")
        RemoteHosts.shared.reconnect(lost, answered: trigger == .hostAnswered)
    }

    /// The hosts of the lost panes. `destination`: only this host. Pure.
    static func lostDestinations(_ panes: [Pane], destination: String?) -> Set<String> {
        var destinations: Set<String> = []
        for pane in panes where pane.isDisconnected {
            guard let host = pane.remoteDestination else { continue }
            if let destination, host != destination { continue }
            destinations.insert(host)
        }
        return destinations
    }

    /// One sweep later, unless one is already planned.
    private func scheduleReconnectRetry() {
        guard !reconnectRetryPlanned else { return }
        reconnectRetryPlanned = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.reconnectRetryInterval) { [weak self] in
            MainActor.assumeIsolated {
                self?.reconnectRetryPlanned = false
                self?.reconnectDroppedRemotePanes(trigger: .retry)
            }
        }
    }

    // MARK: - The v1 sessions

    /// The v1 local zmx sessions at a launch, by the names of the panes.
    private struct V1SessionsAtLaunch {
        /// Each local session name that the model had before the restore.
        var names: Set<String>
        /// The ones with a program in front.
        var busy: Set<String>
    }

    /// Keeps the v1 sessions that have a program in front (an ssh, a build,
    /// an agent), so that the update does not stop the program: their panes
    /// attach to them (`PaneLink.Transport.v1`). Before anything in the
    /// restore, because a pane picks its link with its first surface, and
    /// the pinned tabs and the widgets ask which sessions run. nil when no v1
    /// session is left (`v1SessionsEnded`), and when the v1 files were not
    /// imported: then the model does not have the panes of the v1 sessions.
    private func keepBusyV1Sessions() -> V1SessionsAtLaunch? {
        guard !v1SessionsEnded.read(), !v1ImportFailed else { return nil }
        let names = localSessionNames()
        let busy = sessionClient.v1SessionsToKeep(names)
        if !busy.isEmpty { logger.info("Keeping \(busy.count, privacy: .public) v1 session(s)") }
        keptV1Sessions.keep(busy)
        return V1SessionsAtLaunch(names: names, busy: busy)
    }

    /// Ends the other v1 local zmx sessions that the panes name (design/008
    /// §4, Q3 A). Each of these panes opens a new v2 session of the same
    /// name, with a new shell in its saved folder, so a v1 session left
    /// running would be a hidden shell until a reboot. A busy one whose pane
    /// the restore removed ends too. Only these names: a v1 session that no
    /// pane names ends in `sweepUnclaimedV1Sessions`. Remote sessions stay:
    /// `localSessionNames` leaves them out. The flag is set only when none of
    /// them is left. Otherwise the next launch does this again, and ends a
    /// kept session whose program ended.
    private func endIdleV1Sessions(_ v1: V1SessionsAtLaunch) {
        let kept = v1.busy.intersection(localSessionNames())
        let flag = v1SessionsEnded
        Task { [sessionClient] in
            guard await sessionClient.endV1Sessions(v1.names.subtracting(kept).sorted()), kept.isEmpty else { return }
            await MainActor.run { flag.write() }
        }
    }

    /// Ends the v1 sessions of the local panes that left the model. If the
    /// app does not end it, the program of a closed pane runs on with no
    /// pane. While the flag is not set, it tries the name of each local
    /// pane: a pane whose link stopped at an unknown `list` shows a v2
    /// session, and its v1 daemon can still run (`PaneLink`). `V1Sessions.end`
    /// matches only a v1 daemon, so a v2 session is safe. The kept set is
    /// read before the surfaces go, because the end of a link changes it.
    private func endV1Sessions(of panes: [Pane]) {
        let kept = keptV1Sessions
        let local = panes.filter { !$0.isRemote }.compactMap(\.sessionName)
        let names = v1SessionsEnded.read() ? local.filter(kept.names.contains) : local
        guard !names.isEmpty else { return }
        names.forEach(kept.remove)
        Task { [sessionClient] in
            if await !sessionClient.endV1Sessions(names.sorted()) {
                logger.error("A v1 session of a closed pane still runs; the launch sweep tries again")
            }
        }
    }

    /// Ends each v1 session of this app that no pane names. This covers a
    /// close while the app did not run (`pane close`) and an end that
    /// failed. It runs at each launch and does not read the flag, because a
    /// kept pane can close after the flag is set. It also ends the v1
    /// sessions of a return to v1, because the import runs only once. A v1
    /// app at another path is not found (`V1Sessions.mactermSession`). The
    /// claims are read after the scan, as in `sweepLocalOrphans`. Nothing
    /// ends when the v1 files were not imported, because then no pane names
    /// them.
    private func sweepUnclaimedV1Sessions() {
        guard !v1ImportFailed else { return }
        Task { [sessionClient, weak self] in
            guard let running = await sessionClient.v1SessionNames(), !running.isEmpty else { return }
            guard let claimed = await MainActor.run(body: { self?.claimedSessionNames() }) else { return }
            let unclaimed = running.subtracting(claimed)
            guard !unclaimed.isEmpty else { return }
            logger.info("Ending \(unclaimed.count, privacy: .public) v1 session(s) that no pane names")
            if await !sessionClient.endV1Sessions(unclaimed.sorted()) {
                logger.error("v1 session(s) that no pane names still run; the next launch tries again")
            }
        }
    }

    /// The local sessions that run, or nil when the server did not say. A v1
    /// session that this launch keeps runs too, and the server does not know
    /// it. Empty with no bundled server: nothing survived the quit.
    func runningSessionNames() async -> Set<String>? {
        guard sessionClient.isBundled() else { return [] }
        guard let sessions = await sessionClient.listSessions() else { return nil }
        return Set(sessions.filter(\.isRunning).map(\.name)).union(keptV1Sessions.names)
    }

    /// Ends the local sessions that no pane claims and no client shows, once
    /// at launch: the leftovers of a crash, or of a close whose kill did not
    /// reach the server (`ZmxReaper.localOrphans`). The claims are read after
    /// the listing, so a pane made in between is never judged against an
    /// older set. A failed listing ends nothing.
    private func sweepLocalOrphans() {
        Task { [sessionClient, weak self] in
            guard let sessions = await sessionClient.listSessions() else { return }
            guard let known = await MainActor.run(body: { self?.claimedSessionNames() }) else { return }
            let orphans = ZmxReaper.localOrphans(in: sessions, known: known)
            guard !orphans.isEmpty else { return }
            logger.info("Ending \(orphans.count, privacy: .public) orphan local session(s)")
            for name in orphans {
                await sessionClient.killSession(name)
            }
        }
    }

    /// The once-flag of `endIdleV1Sessions`: `Preferences.endedV1Sessions`.
    /// Tests hand in their own, so that two tests never share it.
    struct OnceFlag {
        var read: @MainActor () -> Bool
        var write: @MainActor () -> Void

        /// A hermetic run (tests, the benchmark, e2e, the smoke check)
        /// shares the real defaults domain, because cfprefsd ignores `HOME`.
        /// It reads the flag as set and never writes it, so it ends no v1
        /// session and cannot stop the real first launch from ending them.
        /// The e2e test of the update reads it as not set at each launch
        /// (`BenchmarkControl.handlesV1Sessions`).
        static let preferences = OnceFlag(
            read: { PasswordVault.isHermetic ? !BenchmarkControl.handlesV1Sessions : Preferences.shared.endedV1Sessions },
            write: { if !PasswordVault.isHermetic { Preferences.shared.endedV1Sessions = true } }
        )
    }

    // MARK: - Session claims

    /// Every session name a pane of the model claims, in every project: the
    /// pinned tabs, the quick terminal's and the widgets' panes included
    /// (design/010 §11). The orphan sweep and the v1 sweep spare these.
    private func claimedSessionNames() -> Set<String> {
        Set(allLivePanes().compactMap(\.sessionName))
    }

    /// The claimed names of LOCAL sessions: `claimedSessionNames` without the
    /// panes of remote projects. A remote project whose host is this Mac
    /// runs its daemon here too, and `endIdleV1Sessions` must not end it.
    private func localSessionNames() -> Set<String> {
        Set(allLivePanes().filter { !$0.isRemote }.compactMap(\.sessionName))
    }

    /// Every pane attached to a session, across ALL projects (pinned
    /// included). Panes of the model only: a window's extra surfaces are not
    /// panes.
    private func allLivePanes() -> [Pane] {
        model.allTabs.flatMap { $0.tab.splitRoot.allPanes() }
    }

    /// The remote pane that shows `session` (`RemoteHosts`, 0057). Its
    /// surfaces are its clients.
    func remotePane(session: String) -> Pane? {
        allLivePanes().first { $0.isRemote && $0.sessionName == session }
    }

    /// The pane of the model that shows the local session `session`: a pane
    /// of a project, the pinned tabs, the quick terminal or a widget.
    func localPane(session: String) -> Pane? {
        allLivePanes().first { !$0.isRemote && $0.sessionName == session }
    }

    /// Every client of a session that Macterm knows of: the surfaces of the
    /// live panes, a second window's surfaces included. The first surfaces
    /// come first. A count of what the model knows, never of what the session has.
    private func allClients() -> [PaneSurface] {
        let panes = allLivePanes()
        let all = panes.map { SurfaceRegistry.shared.surfaces(of: $0) }
        return all.map { $0[0] } + all.flatMap { $0.dropFirst() }
    }

    // MARK: - Clients of a session and leadership (#345)

    /// Every client of `sessionName`, first surfaces first.
    func clients(of sessionName: String) -> [PaneSurface] {
        allClients().filter { $0.pane.sessionName == sessionName }
    }

    /// Whether another window of Macterm leads `pane`'s session while this
    /// window's surface does not: the pane is in use there, at its size. A
    /// client outside Macterm does not count. A window that shows another tab
    /// now does not count either: it can keep the pane's last surface
    /// (`settleWindowSelections`), as the launch window does when the project
    /// that was active is not its own (issue 1518).
    /// A pane that this window never drew has no surface here, and a check
    /// for the notice must not make one.
    func isLedFromAnotherWindow(_ pane: Pane, window windowID: UUID) -> Bool {
        if let own = SurfaceRegistry.shared.existingSurface(for: pane, in: .window(windowID)), own.isLeader {
            return false
        }
        guard let session = pane.sessionName else { return false }
        return clients(of: session).contains { client in
            guard client.isLeader, client.windowID != windowID,
                  let other = renderingWindows.first(where: { $0.id == client.windowID }),
                  let tab = other.activeProjectID.flatMap({ selectedTab(for: $0, in: other) })
            else { return false }
            return tab.splitRoot.allPanes().contains { $0.id == client.pane.id }
        }
    }

    /// The surface that stands for a pane where one answer is needed (the CLI):
    /// the one in the window opened first, else the first surface. The same
    /// answer however the key window changes.
    private func referenceSurface(of pane: Pane) -> PaneSurface {
        for window in windows {
            if let surface = SurfaceRegistry.shared.existingSurface(for: pane, in: .window(window.id)) {
                return surface
            }
        }
        return SurfaceRegistry.shared.surfaces(of: pane)[0]
    }

    /// Whether `pane` drives its session's pty size, as its reference surface
    /// does.
    func isLeader(_ pane: Pane) -> Bool {
        referenceSurface(of: pane).isLeader
    }

    /// Every client grouped by session name, from ONE traversal.
    func sessionAttachments() -> [String: [PaneSurface]] {
        var attachments: [String: [PaneSurface]] = [:]
        for surface in allClients() {
            guard let session = surface.pane.sessionName else { continue }
            attachments[session, default: []].append(surface)
        }
        return attachments
    }

    /// Ask the session to make `surface` its leader, because the user moved
    /// to it. The session moves leadership by itself only on typed input, so
    /// it would leave the pty sized for the view the user just left.
    ///
    /// **Sent only while the session has not said that this client leads,**
    /// and once until the session answers (`PaneSurface.claimSent`). The
    /// claim is a message on the pane's channel, never input, so it clears
    /// no selection. A surface that has no size yet (an off-screen tab, the
    /// incubator) refuses it; its first size claims again
    /// (`.terminalSurfaceSized`).
    ///
    /// **Synchronous, not debounced.** The session drops a non-leader's mouse
    /// reports and control keys (it forwards a non-leader's input only on
    /// `isUserInput`), and `mouseDown` reports focus BEFORE it forwards the
    /// click, so the claim reaches the session ahead of the click.
    func claimSessionLeadership(_ surface: PaneSurface) {
        guard let session = surface.pane.sessionName, surface.lead != true, !surface.claimSent else { return }
        if case let .window(windowID) = surface.host, holdsClaims(windowID) { return }
        // Set first: an answer that comes before `sendClaim` returns clears it.
        surface.claimSent = true
        let delivered = sendClaim(surface)
        if !delivered { surface.claimSent = false }
        logger.debug(
            "claim \(session, privacy: .public) by \(surface.id, privacy: .public) delivered=\(delivered, privacy: .public)"
        )
    }

    /// Whether the surfaces of window `windowID` hold their claims: until
    /// the window's pane area settles for the first time, and while its
    /// sidebar waits for its saved width (issue 1219). A new window first
    /// lays out with the sidebar at the width of its content, and a hidden
    /// sidebar closes with an animation, so its panes have another size for
    /// a moment. A claim then would resize the pty two times. The window
    /// claims when its area settles (`AppState.paneAreaChanged`). A seam for
    /// tests.
    @ObservationIgnored
    lazy var holdsClaims: (UUID) -> Bool = { [weak self] windowID in
        guard let self else { return false }
        if paneAreas.current(in: windowID) != nil, !paneAreas.isSettled(windowID) { return true }
        guard let window = windows.first(where: { $0.id == windowID }), let nsWindow = nsWindow(for: window)
        else { return false }
        return WindowAppearance.isRestoringSidebarWidth(for: nsWindow)
    }

    /// Window `windowID` stopped holding its claims (`holdsClaims`). As the
    /// key window, it claims the panes of its tab now, at the size that
    /// settled.
    func windowStoppedHoldingClaims(_ windowID: UUID) {
        guard windowID == keyWindowID else { return }
        claimLeadershipForKeyWindow()
    }

    /// `claimSessionLeadership` for the callers with no window in hand.
    func claimSessionLeadership(_ pane: Pane) {
        claimSessionLeadership(SurfaceRegistry.shared.preferredSurface(of: pane))
    }

    /// Sends the leadership claim on the surface's channel, reporting whether
    /// it could. A seam so tests observe claims without a live surface.
    @ObservationIgnored
    var sendClaim: (PaneSurface) -> Bool = { $0.terminal?.nsView?.sendLeadershipClaim() ?? false }

    /// The host of a window id, for the callers that pass nil for the
    /// surface that no window draws.
    static func host(_ windowID: UUID?) -> SurfaceHost {
        windowID.map(SurfaceHost.window) ?? .incubator
    }

    /// The panes of `tab` whose surface in window `windowID` is not driving
    /// its session's size, by the session's `lead`: the ones the UI blurs in
    /// that window. Without a window it reads each pane's first surface.
    func nonLeaderPaneIDs(in tab: TerminalTab, window windowID: UUID? = nil) -> Set<UUID> {
        let host = Self.host(windowID)
        return Set(tab.splitRoot.allPanes().filter { !SurfaceRegistry.shared.surface(for: $0, in: host).isLeader }.map(\.id))
    }

    /// Whether closing `closing` is worth stopping the user over: a pane
    /// that closes leaves the model, and the server ends its session and
    /// whatever runs in it.
    ///
    /// This is the ONE busy-close predicate. Every path that ends sessions —
    /// pane close, tab close, project remove, the sidebar's bulk
    /// remove, the CLI's `busy` refusal and the Close Tab intent — asks
    /// `judgeClose`, which gives this predicate the hosts' answers for plain
    /// shells.
    ///
    /// `plainAnswers` holds the verdicts that the hosts of plain shells gave
    /// (`askPlainShells`), by pane id. They replace the surface's reading.
    func closeNeedsConfirmation(_ closing: [Pane], plainAnswers: [UUID: Bool] = [:]) -> Bool {
        closing.contains { plainAnswers[$0.id] ?? paneNeedsConfirmClose($0) }
    }

    /// Judges the close of `closing` and gives the verdict to `decide`.
    /// With no plain shell (a host with no server, 0494) and no text that
    /// waits, `decide` runs at once. Else the verdict waits for the hosts
    /// (`askPlainShells`).
    /// `target` names the request: a second request for a target that is
    /// still judged does nothing.
    ///
    /// A close never overtakes the text that the user typed before it (issue
    /// 1536): it waits until the shell has it. When the shell does not get it
    /// in `typedTextLimit`, nothing closes, and the next request does not wait.
    func judgeClose(_ closing: [Pane], target: String, _ decide: @escaping @MainActor (Bool) -> Void) {
        for pane in closing {
            newPaneKeys.sendTextBeforeClose(of: pane.id)
        }
        let typed = closing.filter { paneCanHoldTypedText($0) || newPaneKeys.holdsText(for: $0.id) }
        guard !typed.isEmpty else { return judgeCloseNow(closing, target: target, decide) }
        guard closesBeingJudged.insert(target).inserted else { return }
        for pane in typed {
            pane.closeWaitsForText = true
        }
        Task {
            var isSent = false
            let sending = Task {
                for pane in typed {
                    while newPaneKeys.holdsText(for: pane.id), !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    await typedTextSent(pane)
                }
                isSent = true
            }
            let start = ContinuousClock.now
            while !isSent, start.duration(to: .now) < typedTextLimit {
                try? await Task.sleep(for: .milliseconds(10))
            }
            sending.cancel()
            closesBeingJudged.remove(target)
            for pane in typed {
                pane.closeWaitsForText = false
                pane.typedAt = nil
            }
            guard isSent else {
                logger.info("close of \(target, privacy: .public): the shell did not get the typed text")
                return
            }
            judgeCloseNow(closing, target: target, decide)
        }
    }

    private func judgeCloseNow(_ closing: [Pane], target: String, _ decide: @escaping @MainActor (Bool) -> Void) {
        let plain = plainShellsToAsk(closing)
        guard !plain.isEmpty else {
            decide(closeNeedsConfirmation(closing))
            return
        }
        guard closesBeingJudged.insert(target).inserted else { return }
        askPlainShells(plain, stopAtBusy: true) { [weak self] answers in
            guard let self else { return }
            closesBeingJudged.remove(target)
            decide(closeNeedsConfirmation(closing, plainAnswers: answers))
        }
    }

    /// The verdict of `judgeClose` for a caller that can wait: the CLI and
    /// the Close Tab intent. It never stores a verdict: each call asks the
    /// hosts again.
    func judgeClose(_ closing: [Pane]) async -> Bool {
        let plain = plainShellsToAsk(closing)
        guard !plain.isEmpty else { return closeNeedsConfirmation(closing) }
        let answers = await withCheckedContinuation { continuation in
            askPlainShells(plain, stopAtBusy: true) { continuation.resume(returning: $0) }
        }
        return closeNeedsConfirmation(closing, plainAnswers: answers)
    }

    /// The panes of `panes` that would end a running program, each by the
    /// same verdict as `judgeClose`, without the retention of pinned tabs:
    /// the rows of the quit dialog.
    func panesThatNeedConfirmClose(_ panes: [Pane]) async -> [Pane] {
        let plain = plainShellsToJudge(panes)
        var answers: [UUID: Bool] = [:]
        if !plain.isEmpty {
            answers = await withCheckedContinuation { continuation in
                askPlainShells(plain, stopAtBusy: false) { continuation.resume(returning: $0) }
            }
        }
        return panes.filter { answers[$0.id] ?? paneNeedsConfirmClose($0) }
    }

    /// The plain shells of `closing` whose verdict counts.
    private func plainShellsToAsk(_ closing: [Pane]) -> [Pane] {
        plainShellsToJudge(closing)
    }

    /// The plain shells of `panes` whose host must answer. Only
    /// `confirm-close-surface = true` asks a host: for `false` and `always`
    /// the surface's reading is the verdict (`ConfirmCloseSurface`).
    private func plainShellsToJudge(_ panes: [Pane]) -> [Pane] {
        guard confirmCloseSurface().judgesPaneState else { return [] }
        return panes.filter(paneRunsPlainShell)
    }

    /// Asks the host of each plain shell in `plain` whether the shell is
    /// idle, all at the same time, and gives the answers to `done` once:
    /// after the last answer, after `plainShellAnswerTimeout`, or, with
    /// `stopAtBusy`, at the first busy answer. A pane with no answer is not
    /// in the result, so it gets the surface's reading, which warns.
    private func askPlainShells(
        _ plain: [Pane],
        stopAtBusy: Bool,
        _ done: @escaping @MainActor ([UUID: Bool]) -> Void
    ) {
        let judgement = CloseJudgement(waiting: Set(plain.map(\.id)))
        let finish: @MainActor () -> Void = {
            guard !judgement.isDone else { return }
            judgement.isDone = true
            judgement.deadline?.cancel()
            done(judgement.answers)
        }
        let ask = askPlainShellNeedsConfirmClose
        let timeout = plainShellAnswerTimeout
        for pane in plain {
            Task { @MainActor in
                let answer = await ask(pane, timeout)
                judgement.record(answer, for: pane.id)
                if (stopAtBusy && answer == true) || judgement.waiting.isEmpty { finish() }
            }
        }
        judgement.deadline = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            finish()
        }
    }

    /// The targets of `judgeClose` that wait for typed text or a host.
    @ObservationIgnored
    private var closesBeingJudged: Set<String> = []

    private func panes(inProjects projectIDs: [UUID], tabs: [(tabID: UUID, projectID: UUID)]) -> [Pane] {
        var closing = projectIDs.flatMap(panes(inProject:))
        for tab in tabs {
            guard let tab = model.tabs(of: tab.projectID).first(where: { $0.id == tab.tabID }) else { continue }
            closing += tab.splitRoot.allPanes()
        }
        return closing
    }

    /// Every pane of project `projectID`. Empty for an unknown project.
    func panes(inProject projectID: UUID) -> [Pane] {
        model.tabs(of: projectID).flatMap { $0.splitRoot.allPanes() }
    }

    /// The shells of the local panes of a project, and those of every other
    /// project, for the Ports card. A pane that no window drew since the
    /// launch has no link, so its shell comes from the server's list of
    /// sessions. Nil when that list did not come and no shell of the project
    /// is known: its ports are then unknown, not none.
    func paneShells(ofProject projectID: UUID) async -> PortReader.Shells? {
        let panes = model.allTabs.flatMap { owner, tab in
            tab.splitRoot.allPanes().filter { !$0.isRemote && $0.sessionName != nil }
                .map { (isOwn: owner == projectID, session: $0.sessionName, shell: ProcessInspector.rootPID(forPane: $0)) }
        }
        var listed: [SessionInfo]? = []
        if panes.contains(where: { $0.shell == nil }), sessionClient.runsSessions() {
            listed = await sessionClient.listSessions()
        }
        var shells = PortReader.Shells()
        for pane in panes {
            let shell = pane.shell ?? listed?.first { $0.isRunning && $0.name == pane.session }?.shellPID
            guard let shell else { continue }
            if pane.isOwn { shells.own.append(shell) } else { shells.others.insert(shell) }
        }
        if listed == nil, shells.own.isEmpty, panes.contains(where: \.isOwn) { return nil }
        return shells
    }

    /// The sessions of the project's panes on `destination`, which its Ports
    /// card sends to that host's server.
    func paneSessions(ofProject projectID: UUID, on destination: String) -> [String] {
        model.allTabs.filter { $0.0 == projectID }.flatMap { _, tab in
            tab.splitRoot.allPanes().filter { $0.remoteDestination == destination }.compactMap(\.sessionName)
        }
    }

    /// The per-pane half of the verdict — `Pane.needsConfirmClose` in
    /// production. A seam because that property short-circuits on a
    /// missing surface, and no pane in a windowless test ever builds one, so
    /// without it the tab- and project-level guards could only be tested
    /// against an always-idle pane.
    @ObservationIgnored
    var paneNeedsConfirmClose: (Pane) -> Bool = { $0.needsConfirmClose }

    /// The user's `confirm-close-surface` (`GhosttyApp.confirmCloseSurface`),
    /// read at each close. A seam, as `paneNeedsConfirmClose`.
    @ObservationIgnored
    var confirmCloseSurface: () -> ConfirmCloseSurface = { GhosttyApp.shared.confirmCloseSurface }

    /// Whether the pane runs a plain shell (`Pane.runsPlainShell`). A seam,
    /// as `paneNeedsConfirmClose`.
    @ObservationIgnored
    var paneRunsPlainShell: (Pane) -> Bool = { $0.runsPlainShell }

    /// The host's verdict for a plain shell's pane
    /// (`Pane.plainShellNeedsConfirmClose`). nil when it runs none. A seam,
    /// as `paneNeedsConfirmClose`.
    @ObservationIgnored
    var askPlainShellNeedsConfirmClose: (Pane, Duration) async -> Bool? = {
        await $0.plainShellNeedsConfirmClose(timeout: $1)
    }

    /// How long a close waits for the hosts of plain shells, in total. Over
    /// a connection that is up, `ps` answers in well under a second.
    @ObservationIgnored
    var plainShellAnswerTimeout: Duration = .seconds(2)

    /// `Pane.canHoldTypedText` and `Pane.typedTextSent`. Seams, as
    /// `paneNeedsConfirmClose`.
    @ObservationIgnored
    var paneCanHoldTypedText: (Pane) -> Bool = { $0.canHoldTypedText }
    @ObservationIgnored
    var typedTextSent: (Pane) async -> Void = { await $0.typedTextSent() }

    /// More than `PaneSession.shellStartWait`, after which a session sends
    /// the text to a shell that gave no sign.
    @ObservationIgnored
    var typedTextLimit: Duration = .seconds(4)

    /// Shows the folder panel, adds the selected directory as a new project,
    /// and selects it: the Select in Finder row of the New Project screen
    /// and New Project Inside. Returns the project, nil if cancelled. With `parent` (New Project Inside), the
    /// panel starts in the folder of `parent` when it is a local folder, and
    /// the new project goes at the end of the projects inside `parent`.
    @discardableResult
    func newProjectFromFolderPanel(store: ProjectStore, inside parent: Project? = nil) -> Project? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = String(localized: "Select a project folder")
        if let parent, parent.hasFolder, !parent.isRemote {
            panel.directoryURL = URL(filePath: parent.path, directoryHint: .isDirectory)
        }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        // Always create: picking a folder that already backs a project makes a
        // second, independent project for it, not a jump to the existing one.
        guard let project = store.create(
            name: url.lastPathComponent,
            path: url.path(percentEncoded: false),
            parent: parent?.id
        )
        else { return nil }
        selectProject(project)
        return project
    }

    /// A project per directory, in order, with the last one selected in
    /// `window` (the key window's selection when nil) — what the Finder
    /// service, Open With and a folder dropped on the sidebar all do. Always
    /// creates, like the folder picker: a directory is not an identity, and a
    /// second project on the same folder is a legitimate ask.
    @discardableResult
    func openProjects(atPaths paths: [String], store: ProjectStore, in window: WindowState? = nil) -> Project? {
        var selected: Project?
        for path in paths {
            selected = store.create(name: (path as NSString).lastPathComponent, path: path) ?? selected
        }
        if let selected { selectProject(selected, in: window) }
        return selected
    }

    /// Rename a project from its sidebar row (the inline edit). A name that
    /// `Project.nameRefusal` refuses (a `>`, a reserved name) gets a notice
    /// and the old name stays, as `project rename` refuses it with a
    /// `bad_request`. The field has closed by the time the name arrives, so
    /// the notice is the one place left to say why.
    func renameProject(_ projectID: UUID, to name: String, store: ProjectStore) {
        if let message = applyProjectRename(projectID, to: name, store: store) {
            present(.notice(
                .refusedProjectName,
                title: String(localized: "Cannot rename project"),
                message: message
            ))
        }
    }

    /// The one check and write of a project rename in the GUI (the sidebar
    /// row and the palette's Rename Project). Returns why `name` is
    /// refused, and then changes nothing. Returns nil when the rename is
    /// done or when the name does not change. An unchanged name writes
    /// nothing.
    func applyProjectRename(_ projectID: UUID, to name: String, store: ProjectStore) -> String? {
        if let message = Project.nameRefusal(for: name) { return message }
        guard store.projects.first(where: { $0.id == projectID })?.name != name else { return nil }
        store.rename(id: projectID, to: name)
        return nil
    }

    /// Point every window showing `projectID` at nothing.
    ///
    /// Removal ends the project's shells. A window left showing it would
    /// render a project that no longer exists. The key window follows
    /// through the `activeProjectID` mirror like any other.
    private func vacateWindows(showing projectID: UUID) {
        for window in windows where window.activeProjectID == projectID {
            window.activeProjectID = nil
        }
        if activeProjectID == projectID { activeProjectID = nil }
        settleWindowSelections()
    }

    /// The mirror's hook: projects left the model, by the app's own Remove
    /// or by another client (`project remove` of the CLI). Every removal
    /// comes through here, so each window lets go of a removed project in
    /// the same way, and a removed project's memory never outlives it.
    private func projectsLeftModel(_ projectIDs: [UUID]) {
        let gone = Set(projectIDs)
        for window in windows {
            window.expandedRows.subtract(gone)
            window.sidebar.selection = window.sidebar.selection.filter { item in
                switch item {
                case let .project(id): !gone.contains(id)
                case let .tab(projectID, _): !gone.contains(projectID)
                }
            }
        }
        for projectID in projectIDs {
            vacateWindows(showing: projectID)
            if ProjectMemory.isSupported { ProjectMemory.shared.forget(projectID) }
        }
        persistWindows()
    }

    /// `project.remove`, without the GUI save — so a bulk removal can
    /// persist once for the whole batch. The server ends the sessions of the
    /// project's panes, and refuses a project that is not `removable`
    /// (Pinned, Scratch Tabs, the quick terminal). The windows let go of the
    /// project in the mirror's hook (`projectsLeftModel`).
    private func removeProjectWithoutSaving(_ projectID: UUID) {
        guard let project = model.project(projectID), project.removable else { return }
        logger.debug("removeProject: \(projectID, privacy: .public)")
        writer.projectRemove(projectID)
    }

    func removeProject(_ projectID: UUID) {
        removeProjectWithoutSaving(projectID)
        persistState()
    }

    /// Remove several projects at once — the bulk sidebar delete. The
    /// deepest go first: the server refuses a project that holds projects.
    /// Saves once for the batch.
    func removeProjects(_ projectIDs: [UUID]) {
        guard !projectIDs.isEmpty else { return }
        for id in projectIDs.reversed() {
            removeProjectWithoutSaving(id)
        }
        persistState()
    }

    /// Remove the project `projectID`, its tabs and every project inside
    /// it, at any depth (design 013 §3). It asks only when a process runs
    /// in one of their panes, as Close Tab does: `judgeClose`, so ghostty's
    /// `confirm-close-surface` decides (`false` never asks, `always` always
    /// asks). An idle project goes with no question, also with tabs and
    /// nested projects (Ethan, 2026-12-06). The question has the count of
    /// tabs and of nested projects: Cancel or Remove.
    func requestRemoveProject(
        _ projectID: UUID,
        store: ProjectStore,
        willRemove: @escaping @MainActor () -> Void = {}
    ) {
        guard let project = store.row(projectID) else { return }
        let removed = projectsRemoved(with: [projectID], store: store)
        let tabs = removed.reduce(0) { $0 + model.tabs(of: $1).count }
        let nested = removed.count - 1
        let removal: @MainActor () -> Void = { [weak self] in
            guard let self, store.row(projectID) != nil else { return }
            willRemove()
            removeProject(projectID, store: store)
        }
        judgeClose(panes(inProjects: removed, tabs: []), target: "project:\(projectID)") { [weak self] busy in
            guard let self else { return }
            guard busy else {
                removal()
                return
            }
            // No count of nested projects when there is none.
            let message = nested > 0
                ? String(localized: "This project contains \(tabs) tabs and \(nested) nested projects. A process is still running.")
                : String(localized: "This project contains \(tabs) tabs. A process is still running.")
            present(PendingDialog(
                kind: .removeProject(projectID),
                title: String(localized: "Remove the project “\(SidebarTree.pathName(of: project, in: store))”?"),
                message: message,
                confirmTitle: String(localized: "Remove"),
                onConfirm: removal
            ))
        }
    }

    /// Remove the project `projectID` and every project inside it: their
    /// tabs, their sessions and their rows.
    func removeProject(_ projectID: UUID, store: ProjectStore) {
        guard store.row(projectID) != nil else { return }
        removeProjects(projectsRemoved(with: [projectID], store: store))
    }

    /// The projects that a removal of `selected` removes: each selected
    /// project and every project inside it, once each.
    func projectsRemoved(with selected: [UUID], store: ProjectStore) -> [UUID] {
        var seen = Set<UUID>()
        return selected.flatMap { [$0] + store.descendants(of: $0).map(\.id) }.filter { seen.insert($0).inserted }
    }

    /// Remove (design 013 §2.4): the one engine behind the Remove command,
    /// the sidebar's bulk Remove and every single Close Tab and Remove
    /// Project of an item. A pinned tab unloads (`closeTab`): its record
    /// stays. A selected project goes with everything inside it, so a
    /// project inside a selected project, and a tab of a project that goes,
    /// are not counted or removed twice. When a process runs, one tab or one
    /// project gets its own question (`requestCloseTab`,
    /// `requestRemoveProject`), and a set gets one question for all
    /// (`requestRemoveSelection`).
    func requestRemove(_ items: [SidebarItem], store: ProjectStore, willRemove: @escaping @MainActor () -> Void = {}) {
        var selected: [UUID] = []
        var tabs: [(tabID: UUID, projectID: UUID)] = []
        for item in items {
            switch item {
            case let .project(id):
                // Pinned and Scratch Tabs are not projects of the tree.
                if store.row(id) != nil, model.project(id).map({ $0.removable && $0.isTreeProject }) == true, !selected.contains(id) {
                    selected.append(id)
                }
            case let .tab(projectID, tabID):
                tabs.append((tabID: tabID, projectID: projectID))
            }
        }
        let selectedSet = Set(selected)
        let tops = selected.filter { selectedSet.isDisjoint(with: store.ancestors(of: $0)) }
        let removed = Set(projectsRemoved(with: tops, store: store))
        let tabsToClose = tabs.filter { !removed.contains($0.projectID) }
        guard !tops.isEmpty || !tabsToClose.isEmpty else { return }
        // One selected row gets its own question. More rows get the question
        // of a set, whose words count the rows that the user selected, as
        // the title of the action does, also when a row goes with another
        // (a project and its own tab).
        if selected.count + tabs.count == 1 {
            if let tab = tabsToClose.first {
                requestCloseTab(tab.tabID, projectID: tab.projectID, willClose: willRemove)
            } else {
                requestRemoveProject(tops[0], store: store, willRemove: willRemove)
            }
        } else {
            let kind = SetRemoval(projects: selected.count, tabs: tabs.count)
            requestRemoveSelection(projectIDs: tops, tabs: tabsToClose, store: store, kind: kind) { [weak self] in
                guard let self else { return }
                willRemove()
                closeTabs(tabsToClose)
                for id in tops {
                    removeProject(id, store: store)
                }
                for window in windows {
                    window.sidebar.selection.subtract(items)
                }
            }
        }
    }

    /// The question of a set of rows (`requestRemove`): run `removal` (the
    /// caller's close of `tabs` and removal of the `selected` projects) now,
    /// or after one question for the whole set. It asks only when a process
    /// runs in a pane that goes (`judgeClose`, as `requestRemoveProject`;
    /// Ethan, 2026-12-06). An idle set goes at once. A selected project goes
    /// with everything inside it, as a single Remove does, so the question
    /// has the counts when a selected project holds tabs or nested projects.
    /// The question uses the verb of the action (`SetRemoval`): Close for
    /// tabs, Remove for projects and for a mixed set.
    func requestRemoveSelection(
        projectIDs selected: [UUID],
        tabs: [(tabID: UUID, projectID: UUID)],
        store: ProjectStore,
        kind: SetRemoval,
        removal: @escaping @MainActor () -> Void
    ) {
        let removed = projectsRemoved(with: selected, store: store)
        let tabsInProjects = removed.reduce(0) { $0 + model.tabs(of: $1).count }
        // Every tab that goes, once: a selected tab of a project that goes is
        // one of that project's tabs. A pinned tab does not go (its record
        // stays).
        let removedSet = Set(removed)
        let tabCount = tabsInProjects + tabs.count(where: {
            !removedSet.contains($0.projectID) && $0.projectID != pinnedProjectID
        })
        let selectedSet = Set(selected)
        let nested = removed.count(where: { !selectedSet.isDisjoint(with: store.ancestors(of: $0)) })
        judgeClose(panes(inProjects: removed, tabs: tabs), target: "selection") { [weak self] busy in
            guard let self else { return }
            guard busy else {
                removal()
                return
            }
            present(PendingDialog(
                kind: .removeSelection,
                title: kind.title,
                message: kind.message(tabs: tabCount, nested: nested, holdsTabs: tabsInProjects > 0 || nested > 0),
                confirmTitle: kind.confirmTitle,
                onConfirm: removal
            ))
        }
    }

    /// A set of rows that goes in one question, and the words of that
    /// question. Tabs close and projects are removed, as the actions say
    /// (Ethan, ui-review 0649). A mixed set says Remove.
    enum SetRemoval: Equatable {
        case tabs(Int)
        case projects(Int)
        case items(Int)

        init(projects: Int, tabs: Int) {
            self = switch (projects, tabs) {
            case (0, _): .tabs(tabs)
            case (_, 0): .projects(projects)
            default: .items(projects + tabs)
            }
        }

        var title: String {
            switch self {
            case let .tabs(count): String(localized: "Close \(count) Tabs?")
            case let .projects(count): String(localized: "Remove \(count) Projects?")
            case let .items(count): String(localized: "Remove \(count) Items?")
            }
        }

        var confirmTitle: String {
            if case .tabs = self { return String(localized: "Close") }
            return String(localized: "Remove")
        }

        /// The question asks only when a process runs. It has the counts when
        /// the projects of the set hold tabs or nested projects (no count of
        /// nested projects when there is none).
        func message(tabs: Int, nested: Int, holdsTabs: Bool) -> String {
            switch self {
            case .tabs:
                String(localized: "A process is still running in one of the tabs. Closing them ends every process in them.")
            case .projects where holdsTabs && nested > 0:
                String(localized: """
                The selected projects contain \(tabs) tabs and \(nested) nested projects. \
                A process is still running.
                """)
            case .projects where holdsTabs:
                String(localized: "The selected projects contain \(tabs) tabs. A process is still running.")
            case .items where holdsTabs && nested > 0:
                String(localized: """
                The selected items contain \(tabs) tabs and \(nested) nested projects. \
                A process is still running.
                """)
            case .items where holdsTabs:
                String(localized: "The selected items contain \(tabs) tabs. A process is still running.")
            case .projects,
                 .items:
                String(localized: """
                A process is still running in one of the selected items. \
                Removing them ends every process in their tabs.
                """)
            }
        }
    }

    // MARK: - Tabs

    /// A `command` starts in the new tab's pane (`PaneStartCommand`).
    /// Returns the new tab's ID, nil when the project is not in the model,
    /// holds its one tab already (`singleTab`), or the server refused.
    /// `focus: false` preserves any existing selection and history.
    /// A pane that no window draws gets its view off-screen, so its shell
    /// starts without a visit, with or without the focus (issue 1286).
    /// `warms: false` is only for the first tab of a new project: the shells
    /// of a project start when a window selects it, or when a command makes a
    /// pane in that tab (`warmNewPanes`), and a remote project connects to
    /// its host only then.
    @discardableResult
    func createTab(
        projectID: UUID,
        projectPath: String,
        sessionSlug: String? = nil,
        command: PaneStartCommand? = nil,
        env: [String: String]? = nil,
        focus: Bool = true,
        warms: Bool = true
    ) -> UUID? {
        guard model.project(projectID) != nil else { return nil }
        let pane = Pane(projectPath: projectPath, projectID: projectID, sessionSlug: sessionSlug, start: command, env: env)
        guard let tab = writer.tabCreate(in: projectID, root: .pane(pane), focus: focus) else { return nil }
        // The focus does not show the tab: it can be in a project that no
        // window shows (issue 1286).
        for pane in tab.splitRoot.allPanes() where warms {
            warmIfUnrendered(pane, in: tab)
        }
        logger.debug("createTab: project=\(projectID, privacy: .public) tabs=\(self.model.tabs(of: projectID).count, privacy: .public)")
        persistState()
        return tab.id
    }

    /// Creates a tab in the directory `tab-inherit-working-directory` selects.
    /// Active pane falls back to the project path when no local cwd is available.
    /// A project with no folder falls back to home.
    @discardableResult
    func createTab(
        projectID: UUID,
        projects: [Project],
        command: PaneStartCommand? = nil,
        env: [String: String]? = nil,
        focus: Bool = true
    ) -> UUID? {
        guard let projectDirectory = configuredProjectDirectory(projectID: projectID, projects: projects) else {
            return nil
        }
        let activePaneDirectory = focusedPane(for: projectID)?.liveLocalWorkingDirectory()
        // A brand-new tab has no source pane to inherit from, so an
        // unusable active-pane cwd (nil) lands in the project directory.
        let newTabDirectory = NewTerminalWorkingDirectory(inherits: newTabInheritsWorkingDirectory()).resolveNewTerminalDirectory(
            projectDirectory: projectDirectory,
            activePaneDirectory: activePaneDirectory
        ) ?? projectDirectory
        return createTab(
            projectID: projectID,
            projects: projects,
            workingDirectory: newTabDirectory,
            command: command,
            env: env,
            focus: focus
        )
    }

    /// Creates a tab in an explicit `workingDirectory`: the `cwd:` of an
    /// extension's action (a git worktree), a folder of the Files screen, or
    /// the recorded folder of a Project Insights suggestion.
    @discardableResult
    func createTab(
        projectID: UUID,
        projects: [Project],
        workingDirectory: String,
        command: PaneStartCommand? = nil,
        env: [String: String]? = nil,
        focus: Bool = true
    ) -> UUID? {
        guard let projectDirectory = configuredProjectDirectory(projectID: projectID, projects: projects) else {
            return nil
        }
        // The cwd is user-selectable, but zmx session grouping remains project-scoped.
        let projectSessionSlug = (projectDirectory as NSString).lastPathComponent
        return createTab(
            projectID: projectID,
            projectPath: workingDirectory,
            sessionSlug: projectSessionSlug,
            command: command,
            env: env,
            focus: focus
        )
    }

    /// The configured project root. A project with no folder (Pinned,
    /// Scratch Tabs, a project of a dev build) starts its tabs in home.
    func configuredProjectDirectory(projectID: UUID, projects: [Project]) -> String? {
        guard let project = projects.first(where: { $0.id == projectID }) ?? model.project(projectID) else { return nil }
        return project.hasFolder ? project.path : ProjectPath.currentHome
    }

    /// The teardown half of `closeTab`, without the GUI save — so a bulk
    /// close can persist once for the whole batch.
    private func closeTabWithoutSaving(_ tabID: UUID, projectID: UUID) {
        // Closing a tab that has a pinned record is an unload, not a
        // removal: sessions end, the record (and its pinned.yaml entry)
        // stays as a dimmed row, and the next launch eager-starts it again.
        // Unpin is the removal path. What's New is the exception: it has no
        // session, and it must not open again by itself.
        guard model.tabs(of: projectID).contains(where: { $0.id == tabID }) else {
            if pinnedRecord(tabID) != nil { unloadPinnedTab(tabID) }
            return
        }
        if closesPinnedTabForGood(tabID) {
            removePinnedRecord(forTab: tabID)
        } else if pinnedRecord(tabID) != nil {
            unloadPinnedTab(tabID)
            return
        }
        logger.debug("closeTab: \(tabID, privacy: .public) project=\(projectID, privacy: .public)")
        let returning = windowsReturning(from: tabID, projectID: projectID)
        // The server ends the sessions of the tab's panes.
        writer.tabClose(tabID)
        for (window, earlier) in returning {
            showEarlierSelection(earlier, in: window)
        }
    }

    func closeTab(_ tabID: UUID, projectID: UUID) {
        closeTabWithoutSaving(tabID, projectID: projectID)
        persistState()
    }

    /// Close several tabs at once — the bulk sidebar delete for tabs. Each is
    /// identified by its owning project since a multi-selection can span
    /// projects. Saves once for the batch.
    func closeTabs(_ tabs: [(tabID: UUID, projectID: UUID)]) {
        guard !tabs.isEmpty else { return }
        for tab in tabs {
            closeTabWithoutSaving(tab.tabID, projectID: tab.projectID)
        }
        persistState()
    }

    /// Close a tab, confirming first when any of its panes has a running
    /// foreground program — closing ends the panes' sessions, so the
    /// destructive-confirmation lives here (quit will detach, not kill).
    /// `willClose` runs right before the tab closes, and not when the user
    /// cancels the question.
    func requestCloseTab(_ tabID: UUID, projectID: UUID, willClose: @escaping @MainActor () -> Void = {}) {
        guard let tab = model.tabs(of: projectID).first(where: { $0.id == tabID }) else {
            willClose()
            closeTab(tabID, projectID: projectID)
            return
        }
        judgeClose(tab.splitRoot.allPanes(), target: "tab:\(tabID)") { [weak self] needsConfirmation in
            // A wait for a host can end after the tab closed.
            guard let self, model.tabs(of: projectID).contains(where: { $0.id == tabID }) else { return }
            guard needsConfirmation else {
                willClose()
                closeTab(tabID, projectID: projectID)
                return
            }
            confirmCloseTab(tabID, projectID: projectID, willClose: willClose)
        }
    }

    private func confirmCloseTab(_ tabID: UUID, projectID: UUID, willClose: @escaping @MainActor () -> Void) {
        present(PendingDialog(
            kind: .closeTab(tabID: tabID, projectID: projectID),
            title: String(localized: "Close running processes?"),
            message: String(localized: "A process is still running in this tab. Closing the tab ends it."),
            confirmTitle: String(localized: "Close")
        ) { [weak self] in
            willClose()
            self?.closeTab(tabID, projectID: projectID)
        })
    }

    func selectTab(_ tabID: UUID, projectID: UUID) {
        // The single selection seam: a pinned row may be UNLOADED (no live
        // tab), so a record goes through the record-aware path — every
        // caller (sidebar, toolbar switcher, CLI) gets it for free.
        if pinnedRecord(tabID) != nil {
            selectPinnedTab(tabID)
            return
        }
        guard model.tabs(of: projectID).contains(where: { $0.id == tabID }) else { return }
        let before = model.activeTabID(of: projectID)
        writer.tabSelect(tabID, in: projectID)
        if model.activeTabID(of: projectID) != before {
            persistState()
        } else {
            // The tab that a project screen replaced: no change for the hook
            // to see, so end the screen of the window that the hook targets.
            let onProject = windows.filter { $0.activeProjectID == projectID }
            if let target = onProject.first(where: { $0.id == keyWindowID }) ?? onProject.first {
                endProjectScreen(in: target)
            }
        }
    }

    /// Move a tab — with its live panes and running shells intact — to
    /// another project (`tab.move`). No session moves. The destination
    /// becomes the active project with the moved tab selected, so the user
    /// lands where they meant to be. `toIndex` positions the tab within the
    /// destination (a sidebar drop lands at a slot); nil appends. No-op for
    /// a same-project move or an unknown source or tab.
    func moveTab(
        _ tabID: UUID,
        from sourceProjectID: UUID,
        to destProjectID: UUID,
        destPath _: String = "",
        toIndex: Int? = nil
    ) {
        guard sourceProjectID != destProjectID else { return }
        // A move INTO the pinned project is a pin — route through `pinTab`
        // so the declaration is captured and the record inserted. This keeps
        // every drag/menu path a plain `moveTab` call.
        if destProjectID == pinnedProjectID {
            pinTab(tabID, fromProject: sourceProjectID, toRecordIndex: toIndex)
            return
        }
        // An UNLOADED pinned record has no live tab to move; dragging its
        // dimmed row into a project is still an unpin — the drop names where
        // it should spawn.
        if let record = pinnedRecord(tabID), !isPinnedTabLoaded(tabID) {
            unpinUnloadedRecord(record, toProject: destProjectID, toIndex: toIndex)
            return
        }
        guard model.tabs(of: sourceProjectID).contains(where: { $0.id == tabID }) else { return }
        logger.debug(
            "moveTab: \(tabID, privacy: .public) from=\(sourceProjectID, privacy: .public) to=\(destProjectID, privacy: .public)"
        )
        guard writer.tabMove(tabID, to: destProjectID, index: toIndex) else { return }
        landOnMovedTab(in: destProjectID)
        persistState()
    }

    /// The key window shows the project that a tab moved to, as the user
    /// asked to move it there.
    private func landOnMovedTab(in destProjectID: UUID) {
        guard let dest = model.project(destProjectID), dest.isSelectable else { return }
        activeProjectID = destProjectID
        if dest.isTreeProject { recordProjectVisit(destProjectID) }
    }

    /// The mirror's hook: tabs went to another project, by any client. A
    /// move out of the pinned project is the unpin: the record goes. A move
    /// that the app did not ask for (`tab move --to-project` of the CLI)
    /// then does what Move to Project does after its request: a move into
    /// the pinned project gets its record with its origin (`pinTab`), and
    /// the key window shows the destination with its rows open (`moveNode`).
    /// The app's own moves do that in their command, which knows its record
    /// and its selection.
    private func tabsMovedInModel(_ moves: [ModelMirror.TabMove]) {
        let pinned = pinnedProjectID
        for move in moves {
            if move.to != pinned { removePinnedRecord(forTab: move.tab) }
            guard move.foreign else { continue }
            if move.to == pinned, pinnedRecord(move.tab) == nil, let tab = model.tab(move.tab) {
                let record = PinnedTabRecord(
                    id: move.tab,
                    declaration: capturedDeclaration(for: tab, previous: nil),
                    originProjectID: move.from
                )
                pinnedRecords.insert(record, at: recordIndex(forLiveTab: move.tab, in: pinnedTabs))
            }
            landOnMovedTab(in: move.to)
            openRows(toShowInside: move.to, in: keyWindow)
        }
        persistWindows()
    }

    /// The mirror's hook: another client changed the tabs of a project. The
    /// pinned records follow the order of the pinned project's tabs
    /// (`alignPinnedRecordsToLiveOrder`), so `tab move --slot` of the CLI
    /// moves the sidebar row and the `pinned.yaml` entry too.
    private func tabListChangedByAnotherClient(_ projectIDs: Set<UUID>) {
        guard let pinned = pinnedProjectID, projectIDs.contains(pinned), alignPinnedRecordsToLiveOrder() else { return }
        persistState()
    }

    /// Projects that went into another parent, by any client. A move that
    /// the app did not ask for (`project move` of the CLI) opens the new
    /// parent and the projects above it in the key window, as the sidebar's
    /// drop and Move to Project do (`moveProject`). The app's own moves open
    /// the rows in their command, which knows its window.
    private func projectsMovedInModel(_ moves: [ModelMirror.ProjectMove]) {
        var opened = false
        for move in moves where move.foreign {
            guard let parent = move.to else { continue }
            if openRows(toShowInside: parent, in: keyWindow) { opened = true }
        }
        if opened { persistWindows() }
    }

    /// Opens `projectID` and the projects above it in `window`, so that the
    /// rows inside `projectID` show. Returns false, and opens nothing, for
    /// no window or a project that is not in the tree.
    @discardableResult
    func openRows(toShowInside projectID: UUID, in window: WindowState?) -> Bool {
        guard let window, model.project(projectID)?.isTreeProject == true else { return false }
        var open = [projectID]
        var next = model.project(projectID)?.parent
        while let parent = next, !open.contains(parent) {
            open.append(parent)
            next = model.project(parent)?.parent
        }
        window.expandedRows.formUnion(open)
        return true
    }

    /// Merge a tab into the destination project's ACTIVE tab at a resolved
    /// drop target (#227 — dragging a sidebar tab into the window, where
    /// the cursor picks a level: whole-edge, divider, or local pane split).
    /// No-op when the active tab IS the dragged tab.
    func mergeTab(
        _ tabID: UUID,
        from _: UUID,
        at target: TabDropResolution.Target,
        inProject destProjectID: UUID
    ) {
        guard let destTab = model.activeTab(of: destProjectID), destTab.id != tabID else { return }
        // The target pane can vanish mid-drag: the server refuses, and
        // nothing changed.
        guard writer.tabMerge(tabID, into: destTab.id, at: target) else { return }
        // Merging a pinned tab's tree into another tab unpins it — the tab
        // dissolves into the destination.
        removePinnedRecord(forTab: tabID)
        writer.tabSelect(destTab.id, in: destProjectID)
        activeProjectID = destProjectID
        if model.project(destProjectID)?.isTreeProject == true { recordProjectVisit(destProjectID) }
        persistState()
    }

    /// Split a tab apart (#227 — "Separate Panes"): every pane after the first
    /// (in tree order) moves into its own new tab right after the source
    /// tab, and the source keeps only its first pane. The panes keep their
    /// sessions. No-op for a single-pane tab.
    func separateTabPanes(_ tabID: UUID, projectID: UUID) {
        guard let tab = model.tabs(of: projectID).first(where: { $0.id == tabID }) else { return }
        let panes = tab.splitRoot.allPanes()
        guard panes.count > 1 else { return }
        logger.debug("separateTabPanes: \(tabID, privacy: .public) panes=\(panes.count, privacy: .public)")
        // The server puts each new tab right after the source: in reverse,
        // the tabs keep the order of the panes.
        for pane in panes.dropFirst().reversed() {
            writer.paneSeparate(pane.id)
        }
        writer.tabSelect(tabID, in: projectID)
        persistState()
    }

    /// Split a single pane out of its tab into its own new tab — the
    /// per-pane sibling of `separateTabPanes` ("Separate Current Pane"). The
    /// pane keeps its session; the source tab keeps its remaining panes.
    /// `index` is the slot in the destination project's tab list (nil: after
    /// the source in its own project, else at the end). No-op when the pane
    /// isn't in the model or is its tab's only pane.
    func separatePane(_ paneID: UUID, toProject destProjectID: UUID, destPath _: String = "", at index: Int? = nil) {
        guard let (_, sourceTab) = model.locate(pane: paneID),
              sourceTab.splitRoot.allPanes().count > 1
        else { return }
        logger.debug(
            "separatePane: \(paneID, privacy: .public) to=\(destProjectID, privacy: .public) index=\(index ?? -1, privacy: .public)"
        )
        let newTab = UUID()
        guard writer.paneSeparate(paneID, newTab: newTab, in: destProjectID) else { return }
        if let index { writer.tabReorder(newTab, in: destProjectID, toIndex: index) }
        if model.project(destProjectID)?.isSelectable == true {
            activeProjectID = destProjectID
            if model.project(destProjectID)?.isTreeProject == true { recordProjectVisit(destProjectID) }
        }
        persistState()
    }

    /// Reorder a tab within its own project to an absolute drop index (the
    /// offset a sidebar drag-and-drop reports). Persists on a real move.
    func reorderTab(_ tabID: UUID, inProject projectID: UUID, toIndex destination: Int) {
        // A pinned reorder must move the RECORD (the sidebar rows and
        // pinned.yaml follow records, not the live tabs) — the offset
        // arrives in live-tab space here, so translate it.
        if pinnedRecord(tabID) != nil {
            reorderPinnedLiveTab(tabID, toLiveIndex: destination)
            return
        }
        let tabs = model.tabs(of: projectID)
        guard let from = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        let to = Self.resolvedMoveIndex(from: from, toDropOffset: destination, count: tabs.count)
        guard to != from else { return }
        writer.tabReorder(tabID, in: projectID, toIndex: to)
        persistState()
    }

    /// Resolve a drag-and-drop insertion offset into the element's final
    /// index. `destination` is in the PRE-removal coordinate space — the
    /// offset SwiftUI's `dropDestination` reports — so it is adjusted down by
    /// one when the element moves toward the end. One home for the
    /// convention: the pinned records reorder speaks it too.
    static func resolvedMoveIndex(from: Int, toDropOffset destination: Int, count: Int) -> Int {
        let clamped = max(0, min(destination, count))
        let to = clamped > from ? clamped - 1 : clamped
        return max(0, min(to, count - 1))
    }

    func selectNextTab(projectID: UUID) {
        stepTab(1, projectID: projectID)
    }

    func selectPreviousTab(projectID: UUID) {
        stepTab(-1, projectID: projectID)
    }

    private func stepTab(_ step: Int, projectID: UUID) {
        // The pinned project cycles in RECORD order — unloaded rows
        // included, restored on landing — so the keyboard walks exactly what
        // the sidebar shows, not just the loaded subset.
        if showsPinnedRecords(projectID) {
            cyclePinnedTab(step: step)
            return
        }
        let tabs = model.tabs(of: projectID)
        guard tabs.count > 1, let active = model.activeTabID(of: projectID),
              let i = tabs.firstIndex(where: { $0.id == active })
        else { return }
        writer.tabSelect(tabs[(i + step + tabs.count) % tabs.count].id, in: projectID)
        persistState()
    }

    /// The modifiers the Recent Tab binding is held with, whatever the user
    /// bound it to — the gesture both the switcher and the deferred commit
    /// hang off. Read live rather than assumed: `ctrl+tab` is only the
    /// default, and the commit used to hardcode Control, so rebinding the
    /// action to `cmd+tab` left a cycle that never committed.
    ///
    /// Empty for a bare key, which cannot be *held*: there is no release to
    /// commit on, so cycling degrades to switching straight away (below).
    var recentTabHoldModifiers: NSEvent.ModifierFlags {
        HotkeyRegistry.selectedShortcut(for: .recentTab)?.modifiers ?? []
    }

    func cycleRecentTab(projectID: UUID) {
        guard model.project(projectID) != nil else { return }
        // The project screen has no current tab to cycle away from: Recent
        // Tab shows the tab that the screen replaced, with no switcher.
        if let key = keyWindow, key.activeProjectID == projectID, key.showsProjectScreen,
           let current = model.activeTabID(of: projectID)
        {
            selectTab(current, projectID: projectID)
            return
        }
        sidebarTabPreview.dismiss()
        tabCycler.startIfNeeded(
            recency: model.recencyOrder(of: projectID),
            tabs: model.tabs(of: projectID),
            aspect: keyWindow.flatMap(paneAreaAspect(in:))
        ) { [model] in
            Set(model.allTabs.flatMap { $0.tab.splitRoot.allPanes().map(\.id) })
        }
        guard tabCycler.advance() else { return }
        // A binding with no modifier has no release to commit on, so there is
        // no hold gesture to preview: switch now and end the cycle.
        if recentTabHoldModifiers.isEmpty {
            commitTabCycle(projectID: projectID)
            return
        }
        // With the switcher up, a repeat moves the SELECTION only: the tab
        // behind it — and the pane holding focus — stays put until the
        // modifier is released and `commitTabCycle` runs. That is the whole
        // point of showing the candidates (#344), and it also keeps a long
        // hold from dragging focus through every tab on the way past.
        //
        // Without the switcher there is nothing else to look at, so the
        // original behavior stands: each press peeks the tab for real.
        guard !Preferences.shared.showTabSwitcherOverlay, let selected = tabCycler.selectedTabID else { return }
        writer.tabPeek(selected, in: projectID)
    }

    /// Point the in-flight cycle at `index` without committing — what hovering
    /// a card in the switcher does.
    func focusTabCycle(at index: Int) {
        tabCycler.focus(at: index)
    }

    /// Commit the cycle straight to `index` — what clicking a card does. The
    /// modifier may still be held afterwards; the cycle is over either way, so
    /// its eventual release finds nothing to commit.
    func commitTabCycle(projectID: UUID, at index: Int) {
        focusTabCycle(at: index)
        commitTabCycle(projectID: projectID)
    }

    func commitTabCycle(projectID: UUID) {
        guard let selectedID = tabCycler.finish(), model.project(projectID) != nil else { return }
        writer.tabSelect(selectedID, in: projectID)
        persistState()
    }

    enum GlobalTabDirection { case next, previous }

    func selectGlobalTab(_ direction: GlobalTabDirection, projects: [Project]) {
        // Pinned rows cycle first (they sit at the top of the sidebar), in
        // RECORD order — unloaded records included, so keyboard cycling can
        // land on (and restore) a dead pinned tab exactly like clicking it.
        let pinnedEntries: [(projectID: UUID, tabID: UUID)] = pinnedProjectID.map { pinned in
            pinnedRecords.map { (pinned, $0.id) }
        } ?? []
        let projectEntries: [(projectID: UUID, tabID: UUID)] = projects.flatMap { p in
            model.tabs(of: p.id).map { (p.id, $0.id) }
        }
        // The tabs of a project of the bottom section (Scratch Tabs) cycle
        // last: the sidebar draws them below the projects.
        let bottomEntries: [(projectID: UUID, tabID: UUID)] = model.projects.filter { $0.sidebar == .bottom }.flatMap { p in
            model.tabs(of: p.id).map { (p.id, $0.id) }
        }
        let allTabs = pinnedEntries + projectEntries + bottomEntries
        guard !allTabs.isEmpty else { return }

        let currentTabID = activeProjectID.flatMap { model.activeTabID(of: $0) }
        let currentIndex =
            allTabs.firstIndex { $0.projectID == activeProjectID && $0.tabID == currentTabID } ?? 0
        let newIndex: Int =
            switch direction {
            case .next: (currentIndex + 1) % allTabs.count
            case .previous: (currentIndex - 1 + allTabs.count) % allTabs.count
            }
        let entry = allTabs[newIndex]
        if pinnedRecord(entry.tabID) != nil {
            // Loads an unloaded record and persists on its own.
            selectPinnedTab(entry.tabID)
            return
        }
        let beforeProjectID = activeProjectID
        let beforeTabID = model.activeTabID(of: entry.projectID)
        activeProjectID = entry.projectID
        writer.tabSelect(entry.tabID, in: entry.projectID)
        if activeProjectID != beforeProjectID || model.activeTabID(of: entry.projectID) != beforeTabID {
            persistState()
        }
    }

    /// Tab slots addressable by Cmd+digit — sidebar ROWS in the pinned
    /// project (records, unloaded included) and live tabs elsewhere, the
    /// same two sources `selectTabByIndex` selects from. It is what bounds
    /// digit accumulation, so the two must keep counting the same things.
    func selectableTabCount(projectID: UUID) -> Int {
        if showsPinnedRecords(projectID) { return pinnedRecords.count }
        return model.tabs(of: projectID).count
    }

    func selectTabByIndex(_ index: Int, projectID: UUID) {
        // Cmd+digit in the pinned project counts SIDEBAR rows (records,
        // unloaded included), matching what the user sees.
        if showsPinnedRecords(projectID) {
            guard pinnedRecords.indices.contains(index) else { return }
            selectPinnedTab(pinnedRecords[index].id)
            return
        }
        let tabs = model.tabs(of: projectID)
        guard tabs.indices.contains(index) else { return }
        let before = model.activeTabID(of: projectID)
        writer.tabSelect(tabs[index].id, in: projectID)
        if model.activeTabID(of: projectID) != before {
            persistState()
        } else {
            // The tab shows already, and nothing renders it again. Cmd-1 is
            // a key of the terminal, so its pane takes the keys from the
            // sidebar (UI review 0836).
            restoreFocusToActivePane()
        }
    }

    // MARK: - Splits

    /// Splits the focused pane using the user's new split directory preference.
    func splitPane(direction: SplitDirection, projectID: UUID, projects: [Project]) {
        guard let tab = model.activeTab(of: projectID),
              let paneID = tab.focusedPaneID,
              let projectDirectory = configuredProjectDirectory(projectID: projectID, projects: projects)
        else { return }
        splitPane(
            paneID,
            direction: direction,
            projectID: projectID,
            projectDirectory: projectDirectory
        )
    }

    /// Splits a specific pane using the user's new split directory preference.
    @discardableResult
    func splitPane(
        _ paneID: UUID,
        direction: SplitDirection,
        position: SplitPosition = .second,
        projectID: UUID,
        projectDirectory: String,
        command: PaneStartCommand? = nil,
        env: [String: String]? = nil,
        focus: Bool = true
    ) -> UUID? {
        guard let pane = model.locate(pane: paneID)?.tab.splitRoot.findPane(id: paneID) else { return nil }
        // nil = inherit (the source pane's live cwd, else its own
        // `projectPath`) — never coerced to the project root, which would
        // turn a remote pane's split into a local shell.
        let newPaneDirectory = NewTerminalWorkingDirectory(inherits: newSplitInheritsWorkingDirectory()).resolveNewTerminalDirectory(
            projectDirectory: projectDirectory,
            activePaneDirectory: pane.liveLocalWorkingDirectory()
        )
        logger.debug("splitPane: \(String(describing: direction), privacy: .public) pane=\(paneID, privacy: .public)")
        return splitPane(
            paneID,
            direction: direction,
            position: position,
            projectID: projectID,
            command: command,
            env: env,
            newPaneWorkingDirectory: newPaneDirectory,
            focus: focus
        )
    }

    /// The pane that a split of `source` makes: in the source pane's live
    /// cwd (OSC 7, then the kernel's), else its own `projectPath`, unless
    /// `workingDirectory` says otherwise. A REMOTE pane's live cwd is a
    /// folder on the host, so a remote split inherits the scp-style
    /// `projectPath` verbatim. The new pane keeps the source's session slug,
    /// so its session groups with the source's.
    func newSplitPane(
        of source: Pane,
        workingDirectory: String? = nil,
        command: PaneStartCommand? = nil,
        env: [String: String]? = nil
    ) -> Pane {
        let path = workingDirectory ?? source.liveLocalWorkingDirectory() ?? source.projectPath
        return Pane(projectPath: path, projectID: source.projectID, sessionSlug: source.sessionSlug, start: command, env: env)
    }

    /// Split a SPECIFIC pane — found in whichever tab holds it, unlike the
    /// focused-pane overload above — optionally spawning `command` in the new
    /// pane. The control CLI's split path. Returns the new pane's ID.
    /// `focus: false` preserves focus/history/zoom. The new pane is warmed,
    /// also when its tab or project isn't being displayed (`warmNewPanes`).
    @discardableResult
    func splitPane(
        _ paneID: UUID,
        direction: SplitDirection,
        position: SplitPosition = .second,
        projectID _: UUID,
        command: PaneStartCommand? = nil,
        env: [String: String]? = nil,
        newPaneWorkingDirectory: String? = nil,
        focus: Bool = true
    ) -> UUID? {
        guard let tab = model.locate(pane: paneID)?.tab, let source = tab.splitRoot.findPane(id: paneID) else { return nil }
        let pane = newSplitPane(of: source, workingDirectory: newPaneWorkingDirectory, command: command, env: env)
        let newID = writer.paneSplit(
            tab: tab.id,
            target: paneID,
            new: pane,
            direction: direction,
            position: position,
            focus: focus
        )
        // The focus does not show the tab: it can be a tab that no window
        // shows (issue 1286).
        if newID != nil {
            warmNewPanes([pane], in: tab)
        }
        persistState()
        return newID
    }

    /// Split a pane into an equal `rows`×`columns` grid (`pane.grid`),
    /// spawning `command` in each new pane. The source pane is the top-left
    /// cell and keeps the focus. Every cell honors the new split directory
    /// preference, so a grid and a `Cmd+D` split off the same pane can't
    /// disagree about it. Returns the new pane IDs.
    @discardableResult
    func makeGrid(
        _ paneID: UUID,
        rows: Int,
        columns: Int,
        projectID: UUID,
        projectDirectory: String,
        command: PaneStartCommand? = nil
    ) -> [UUID] {
        guard rows >= 1, columns >= 1, rows * columns > 1,
              let tab = model.locate(pane: paneID)?.tab,
              let source = tab.splitRoot.findPane(id: paneID)
        else { return [] }
        let newPaneDirectory = NewTerminalWorkingDirectory(inherits: newSplitInheritsWorkingDirectory()).resolveNewTerminalDirectory(
            projectDirectory: projectDirectory,
            activePaneDirectory: source.liveLocalWorkingDirectory()
        )
        _ = projectID
        let panes = (1 ..< rows * columns).map { _ in
            newSplitPane(of: source, workingDirectory: newPaneDirectory, command: command)
        }
        // One request: the server makes the whole grid or nothing.
        guard writer.paneGrid(tab: tab.id, target: paneID, rows: rows, columns: columns, new: panes) else { return [] }
        warmNewPanes(panes, in: tab)
        persistState()
        return panes.map(\.id)
    }

    /// Split the focused pane along its longer on-screen axis (Ghostty's
    /// `new_split` / BSP behavior), measured where the user sees it
    /// (`displayedSize`).
    func autoSplitPane(projectID: UUID, projects: [Project]) {
        guard let tab = model.activeTab(of: projectID),
              let paneID = tab.focusedPaneID,
              let pane = tab.focusedPane,
              let projectDirectory = configuredProjectDirectory(projectID: projectID, projects: projects)
        else { return }
        let newPaneDirectory = NewTerminalWorkingDirectory(inherits: newSplitInheritsWorkingDirectory()).resolveNewTerminalDirectory(
            projectDirectory: projectDirectory,
            activePaneDirectory: pane.liveLocalWorkingDirectory()
        )
        writer.paneSplit(
            tab: tab.id,
            target: paneID,
            new: newSplitPane(of: pane, workingDirectory: newPaneDirectory),
            direction: SplitDirection.auto(for: displayedSize(of: pane))
        )
        persistState()
    }

    func resizePane(_ direction: PaneFocusDirection, projectID: UUID, delta: CGFloat = 0.03) {
        if let tab = model.activeTab(of: projectID) {
            splitResize(tab, direction: direction, delta: delta)
        }
        persistState()
    }

    /// Resize Split Left/Right/Up/Down: a relative, animated `split.ratio`
    /// of the nearest split of that axis around the focused pane.
    func splitResize(_ tab: TerminalTab, direction: PaneFocusDirection, delta: CGFloat = 0.03) {
        guard let paneID = tab.focusedPaneID,
              let (branch, ratio) = tab.splitRoot.resizedRatio(paneID: paneID, direction: direction, delta: delta)
        else { return }
        writer.splitRatio(branch, ratio: ratio, animated: true)
    }

    /// Move Pane: swap the focused pane with its neighbor in `direction` —
    /// the pane that Focus Left/Right/Up/Down would go to.
    @discardableResult
    func swapFocusedPane(_ tab: TerminalTab, direction: PaneFocusDirection) -> Bool {
        guard let paneID = tab.focusedPaneID,
              let neighborID = tab.splitRoot.nearestPane(from: paneID, direction: direction)
        else { return false }
        return writer.paneSwap(paneID, with: neighborID)
    }

    func toggleZoom(projectID: UUID) {
        guard let tab = model.activeTab(of: projectID),
              let paneID = tab.focusedPaneID
        else { return }
        writer.paneZoom(tab: tab.id, pane: tab.zoomedPaneID == paneID ? nil : paneID)
    }

    func closePane(_ paneID: UUID, projectID: UUID) {
        guard let tab = model.locate(pane: paneID)?.tab else { return }
        // Closing a pinned tab's LAST pane closes the tab, which for a tab
        // with a pinned record is an unload (record kept).
        if tab.splitRoot.allPanes().count <= 1 {
            closeTab(tab.id, projectID: projectID)
            return
        }
        logger.debug("closePane: \(paneID, privacy: .public) project=\(projectID, privacy: .public)")
        // The server ends the pane's session.
        writer.paneClose(paneID)
        persistState()
    }

    /// A pane's child process ended (libghostty's `close_surface`, routed
    /// through `onProcessExit`). Local panes close, as always — via
    /// `paneProcessExited`, so a pinned tab's last pane unloads its tab
    /// instead (#285). A REMOTE pane's child is its client
    /// (`macterm remote-pane`, 0057), which survives a dropped connection
    /// and waits on the tty (#281). So it exits only when the session's shell
    /// ended: the pane closes with no confirmation (nothing runs in it), and
    /// the close ends the exited session on the host.
    func handleProcessExit(_ paneID: UUID, projectID: UUID) {
        guard let (_, tab) = model.locate(pane: paneID), let pane = tab.splitRoot.findPane(id: paneID),
              pane.isRemote, pinnedRecord(tab.id) == nil
        else {
            paneProcessExited(paneID, projectID: projectID)
            return
        }
        logger.info("remote pane client ended — closing the pane")
        closePane(paneID, projectID: projectID)
    }

    func requestClosePane(_ paneID: UUID, projectID: UUID) {
        guard let pane = model.pane(paneID) else {
            closePane(paneID, projectID: projectID)
            return
        }
        judgeClose([pane], target: "pane:\(paneID)") { [weak self] needsConfirmation in
            // A wait for a host can end after the pane closed.
            guard let self, model.pane(paneID) != nil else { return }
            guard needsConfirmation else {
                closePane(paneID, projectID: projectID)
                return
            }
            confirmClosePane(paneID, projectID: projectID)
        }
    }

    /// The question of Close Pane names the pane, the action that the user
    /// started. Close Pane on the last pane of a tab also closes the tab
    /// (`closePane`), so then the question says so: the user sees the tab go
    /// (issue 1109). Close Tab has its own question (`confirmCloseTab`).
    private func confirmClosePane(_ paneID: UUID, projectID: UUID) {
        let closesTab = model.locate(pane: paneID).map { $0.tab.splitRoot.allPanes().count <= 1 } ?? false
        present(PendingDialog(
            kind: .closePane(paneID: paneID, projectID: projectID),
            title: String(localized: "Close running process?"),
            message: closesTab
                ? String(localized: "A process is still running in this pane. Closing the pane ends it and closes the tab.")
                : String(localized: "A process is still running in this pane. Close the pane anyway?"),
            confirmTitle: String(localized: "Close")
        ) { [weak self] in self?.closePane(paneID, projectID: projectID) })
    }

    // MARK: - Layout files

    /// Whether Apply Layout acts on `project`: it has a file that declares
    /// tabs. An invalid file stays applicable on purpose, so that the apply
    /// shows the parse error instead of nothing.
    func canApplyLayout(to project: Project) -> Bool {
        guard project.hasFolder else { return false }
        return switch projectFiles.applyState(
            forProjectPath: project.path,
            preferredSlug: ProjectSlug.slug(from: project.name)
        ) {
        case .applicable,
             .invalid: true
        case .none,
             .emptyTabs: false
        }
    }

    /// Apply the central project file matching `project.path` to its live
    /// project, reconciling with minimal destruction (see
    /// `LayoutReconciler`). A non-destructive reconcile (only spawns +
    /// resizes) runs immediately; one that would terminate panes/tabs is
    /// staged as a `pendingDialog` for confirmation. Returns an error to
    /// surface when no file matches, the file is unparseable, or it declares
    /// no tabs (an empty declaration must never plan "close every tab").
    /// What runs is read as for a save (`layoutReadings`): a pane that cannot
    /// be read is not an idle one, so the apply asks before it closes it.
    @discardableResult
    func applyLayout(project: Project) async -> Error? {
        // A second apply while the first reads would ask to close the panes
        // that the first one makes, so it does nothing. A caller that must
        // say so asks `isApplyingLayout` first.
        guard applyingLayouts.insert(project.id).inserted else { return nil }
        defer { applyingLayouts.remove(project.id) }
        logger.info("applyLayout: project=\(project.name, privacy: .public)")
        let layout: LayoutFile
        do {
            layout = try layoutFiles.layout(for: project)
        } catch {
            logger.error("applyLayout failed to load: \(error, privacy: .public)")
            return error
        }
        if let markdown = LayoutFile.unresolvedMarkdown(in: layout.tabs, projectRoot: project.path) {
            logger.error("applyLayout: no full path for \(markdown, privacy: .public)")
            return LayoutFileError.markdownPath(markdown)
        }
        let readings = await layoutReadings(of: panes(inProject: project.id))
        // The project can go while the server is asked.
        guard model.project(project.id) != nil else { return nil }
        // A pane that came while the server was asked has no reading.
        let unread = panes(inProject: project.id).filter { pane in
            pane.sessionName != nil && (readings[pane.id] == nil || readings[pane.id]?.hidden != nil)
        }
        let plan = LayoutReconciler.plan(
            layout: layout,
            tabs: model.tabs(of: project.id),
            projectRoot: project.path,
            projectID: project.id,
            liveCommand: { readings[$0.id]?.command },
            liveShellName: { readings[$0.id]?.process },
            liveOtherLines: { readings[$0.id]?.otherLines ?? [] },
            liveCwd: { pane in
                // A remote pane's identity is its `projectPath`, which the
                // save records.
                LayoutBuilder.canonicalizeLocal(
                    pane.isRemote ? pane.projectPath : (readings[pane.id]?.folder ?? pane.projectPath)
                )
            },
            unread: Set(unread.map(\.id))
        )
        let planDesc = "tabs=\(plan.tabs.count) destroy=\(plan.panesToDestroy.count) closeTabs=\(plan.tabsToClose.count)"
        logger.info("applyLayout plan: \(planDesc, privacy: .public)")
        if plan.isDestructive {
            logger.info("applyLayout: staged for confirmation")
            let projectID = project.id
            let closed = Set(plan.panesToDestroy.map(\.id))
            layoutApplyUnread = UnreadPanes(of: unread.filter { closed.contains($0.id) }, readings: readings)
            var message = String(localized: "If you apply this layout, Macterm closes some panes and ends the processes in them.")
            if let why = layoutApplyUnread { message += "\n\n" + String(localized: why.sentence) }
            present(PendingDialog(
                kind: .applyLayout(projectID: projectID),
                title: String(localized: "Apply layout to \(project.displayName)?"),
                message: message,
                confirmTitle: String(localized: "Apply")
            ) { [weak self] in
                guard let self else { return }
                executeLayoutPlan(plan, projectID: projectID)
                // Always user-invoked: reaching here means they clicked through
                // the destructive-apply confirmation.
                presentToast(String(localized: "Layout applied"))
            })
        } else {
            executeLayoutPlan(plan, projectID: project.id)
        }
        return nil
    }

    /// `applyLayout` + error presentation: failures land in
    /// `pendingDialog` as a layout notice. The shared entry
    /// point for the palette/menu command and the sidebar menu — every
    /// caller is user-invoked, so a clean apply gets a success toast.
    func applyLayoutPresentingError(_ project: Project) async {
        // The apply that reads now says how it went.
        guard !isApplyingLayout(project.id) else { return }
        if let error = await applyLayout(project: project) {
            presentLayoutError(verb: .apply, message: error.localizedDescription)
            return
        }
        // A destructive plan is staged, not applied — its confirmation dialog is
        // up, and the toast belongs to whatever the user chooses there
        // (`confirmPendingDialog`), not to merely opening the prompt.
        if !isLayoutApplyPending, model.project(project.id) != nil {
            presentToast(String(localized: "Layout applied"))
        }
    }

    /// Save the live tabs of the project as its central project file — one of
    /// the two ways a project file ever changes (the other is the user's own
    /// editor). Creates the file when none declares this path yet; realigns
    /// the filename to the current name slug when it drifted.
    /// `siblingProjects` is the full project list, used only to detect another
    /// project that shares this directory and filename slug (and would thus
    /// share the same layout file). AppState doesn't own the `ProjectStore`, so
    /// callers pass it; the default empty list keeps the shared-path check
    /// inert for callers that don't have it (and for tests that don't care).
    @discardableResult
    func saveLayout(
        project: Project,
        siblingProjects: [Project] = [],
        leftOut: ([LeftOutCommand]) -> Void = { _ in }
    ) async -> Error? {
        logger.info("saveLayout: project=\(project.name, privacy: .public)")
        do {
            let readings = await layoutReadings(of: panes(inProject: project.id))
            // The project can go while the server is asked.
            guard model.project(project.id) != nil else { return nil }
            try refuseLossySave(of: project, readings: readings)
            let tabs = model.tabs(of: project.id)
            let layout = LayoutSerializer.layout(
                tabs: tabs,
                projectName: project.name,
                projectRoot: project.path,
                liveCommand: { readings[$0.id].flatMap { $0.unwritten == nil ? $0.command : nil } },
                liveShell: { readings[$0.id]?.shell },
                liveFolder: { readings[$0.id]?.folder }
            )
            let saved = try layoutFiles.save(layout, for: project, siblingProjects: siblingProjects)
            logger.info("saveLayout succeeded: tabs=\(tabs.count, privacy: .public)")
            if let conflict = saved.conflict {
                presentLayoutSaveConflict(conflict, savedTo: saved.target)
            }
            // Confirm the clean save only. A conflict raises a dialog that
            // says the file landed *and* what's wrong with it — a cheerful
            // "Layout saved" stacked on top would undercut it.
            //
            // The subtitle is the full path, home-contracted: the projects
            // directory isn't somewhere the user necessarily has in mind, so a
            // bare filename doesn't tell them where to go look. `~` keeps it
            // readable (and keeps the username out of a screenshot).
            let left = leftOutCommands(of: project, readings: readings)
            leftOut(left)
            // What is missing shows also with a dialog up.
            if !left.isEmpty {
                presentLeftOut(left)
            } else if pendingDialog == nil {
                presentToast(String(localized: "Layout saved"), subtitle: ProjectPath.homeContracted(saved.target.path))
            }
            return nil
        } catch {
            // A command line can hold a secret, so the log has the count only.
            if case let .unwritableCommands(left) = error as? LayoutFileError {
                logger.error("saveLayout failed: \(left.count, privacy: .public) commands cannot be written")
            } else {
                logger.error("saveLayout failed: \(error, privacy: .public)")
            }
            return error
        }
    }

    private func presentLayoutSaveConflict(
        _ conflict: LayoutFileService.SaveConflict,
        savedTo target: URL
    ) {
        switch conflict {
        case let .strayFiles(names):
            presentLayoutError(
                verb: .save,
                message: String(localized: """
                Macterm saved the layout to “\(target.lastPathComponent)”. These other files also \
                declare the path of this project, and Macterm ignores them: \(names). \
                Remove them or merge them in the projects folder.
                """),
                title: String(localized: "Layout saved with a conflict")
            )
        case let .sharedFile(names):
            presentLayoutError(
                verb: .save,
                message: String(localized: """
                \(names) share this folder and the layout file “\(target.lastPathComponent)” with this project. \
                Your save replaced their layout. Each save replaces the one before. \
                Give the projects different names to keep separate layout files.
                """),
                title: String(localized: "Layout file shared with another project")
            )
        }
    }

    /// `saveLayout` + error presentation, mirroring `applyLayoutPresentingError`.
    func saveLayoutPresentingError(
        _ project: Project,
        siblingProjects: [Project] = []
    ) async {
        if let error = await saveLayout(project: project, siblingProjects: siblingProjects) {
            presentLayoutError(verb: .save, message: error.localizedDescription)
        }
    }

    /// Swap each tab's tree to the reconciled shape, reusing the live `Pane`
    /// objects the plan kept (surfaces preserved) and destroying the rest.
    private func executeLayoutPlan(_ plan: LayoutReconciler.Plan, projectID: UUID) {
        logger
            .info("executeLayoutPlan: tabs=\(plan.tabs.count, privacy: .public) destroying=\(plan.panesToDestroy.count, privacy: .public)")
        let existing = Set(model.tabs(of: projectID).map(\.id))
        var order: [UUID] = []
        for planned in plan.tabs {
            if let id = planned.existingTabID, existing.contains(id) {
                // The tab keeps its id; its tree changes. A pane that the new
                // tree does not hold leaves the model, and the server ends its
                // session.
                writer.tabLayout(id, root: planned.root, focusedPaneID: planned.focusedPaneID)
                writer.tabSet(id, title: planned.title)
                order.append(id)
            } else if let tab = writer.tabCreate(in: projectID, root: planned.root, title: planned.title, focus: false) {
                order.append(tab.id)
            }
        }
        for id in plan.tabsToClose {
            writer.tabClose(id)
        }
        for (index, id) in order.enumerated() where model.tabs(of: projectID).firstIndex(where: { $0.id == id }) != index {
            writer.tabReorder(id, in: projectID, toIndex: index)
        }
        if let first = order.first { writer.tabSelect(first, in: projectID) }
        activeProjectID = projectID
        persistState()

        // Focus the declared/active pane once its surface attaches to a window.
        if let tab = order.first.flatMap(model.tab), let paneID = tab.focusedPaneID {
            FocusRestoration.restoreFocus(
                to: paneID,
                in: tab.splitRoot,
                window: NSApp.keyWindow ?? NSApp.mainWindow
            )
        }

        // Start the non-active tabs' processes too, so an applied multi-tab
        // layout runs everything it declares, not just the active tab.
        warmFocusedProject()
    }

    /// Focus a pane. `windowID` is the window the click came from: the claim
    /// goes to that window's surface. Without one (the CLI) it goes to the
    /// pane's preferred surface.
    func focusPane(_ paneID: UUID, projectID: UUID, windowID: UUID? = nil) {
        // The tab CONTAINING the pane, not the project's active tab: with
        // several windows a click can land in a window whose tab is not the
        // key window's, and focusing a foreign id on the active tab would
        // leave it pointing at a pane it does not have.
        guard let tab = model.locate(pane: paneID)?.tab else { return }
        _ = projectID
        writer.paneFocus(paneID)
        // Focusing a view is how the user says "drive the size from here",
        // so tell zmx as well as ourselves — its daemon only switches leader
        // on real keystrokes, and the user has not typed anything yet.
        if let pane = tab.splitRoot.findPane(id: paneID) {
            claimSessionLeadership(
                windowID.map { SurfaceRegistry.shared.surface(for: pane, in: .window($0)) }
                    ?? SurfaceRegistry.shared.preferredSurface(of: pane)
            )
        }
    }

    /// Publish presentation-only renderer state for one window's view of a
    /// pane. The color is transient and therefore does not trigger
    /// persistence.
    func setAdaptiveBackgroundColor(_ color: CGColor?, paneID: UUID, projectID: UUID, windowID: UUID? = nil) {
        guard let pane = model.pane(paneID) else { return }
        _ = projectID
        let surface = SurfaceRegistry.shared.surface(for: pane, in: Self.host(windowID))
        guard surface.adaptiveBackgroundColor != color else { return }
        surface.adaptiveBackgroundColor = color
    }

    /// Begin the sidebar rename flow for the tab containing `paneID` — the
    /// ghostty `prompt_surface_title` keybind's Macterm mapping (titles live
    /// on tabs here, not surfaces). No-op for panes outside any project
    /// (the quick terminal has no tab UI to rename). `nsWindow` is the window
    /// of the key.
    func renameTab(containing paneID: UUID, projectID: UUID, in nsWindow: NSWindow? = nil) {
        guard model.project(projectID)?.isSelectable == true,
              let tab = model.tabs(of: projectID).first(where: { $0.splitRoot.contains(paneID: paneID) }),
              let window = nsWindow.flatMap({ windowRegistry.state(for: $0) }) ?? keyOrFirstWindow
        else { return }
        // libghostty still handles the key that asked, so the focus of its
        // surface must not change yet. The keys that follow are kept from now
        // on, because they can come before the next turn.
        if let nsWindow = self.nsWindow(for: window) {
            renameKeys.begin(.tab(tab.id), of: window.sidebar, in: nsWindow)
        }
        DispatchQueue.main.async { [weak self] in self?.requestTabRename(tab.id, in: window) }
    }

    /// Set (or, with nil, clear) the custom title of the tab containing
    /// `paneID` — the ghostty `set_tab_title` keybind's Macterm mapping,
    /// writing the same field the sidebar rename edits.
    func setTabTitle(containing paneID: UUID, projectID: UUID, title: String?) {
        guard let tab = model.tabs(of: projectID).first(where: { $0.splitRoot.contains(paneID: paneID) })
        else { return }
        setTabTitle(tab, title: title)
    }

    /// The one write of a tab's custom title from the GUI (the sidebar row,
    /// the palette's Rename Tab, the ghostty keybind). nil gives back
    /// the automatic title.
    func setTabTitle(_ tab: TerminalTab, title: String?) {
        writer.tabSet(tab.id, title: title)
        persistState()
    }

    func navigateToPane(_ paneID: UUID, projectID: UUID) {
        guard model.project(projectID)?.isSelectable == true else {
            NSApp.activate()
            appDelegate?.reopenIfNeeded()
            return
        }
        revealProject(projectID)
        if model.project(projectID)?.isTreeProject == true { recordProjectVisit(projectID) }
        if let tab = model.tabs(of: projectID).first(where: { $0.splitRoot.findPane(id: paneID) != nil }) {
            let beforeTabID = model.activeTabID(of: projectID)
            let beforeFocusedPaneID = tab.focusedPaneID
            writer.tabSelect(tab.id, in: projectID)
            writer.paneFocus(paneID)
            if model.activeTabID(of: projectID) != beforeTabID
                || tab.focusedPaneID != beforeFocusedPaneID
            {
                persistState()
            }
        }
        appDelegate?.reopenIfNeeded()
        NSApp.activate()
        if let tab = model.tabs(of: projectID).first(where: { $0.splitRoot.findPane(id: paneID) != nil }) {
            // Resolve the target window INSIDE the deferred continuation:
            // `NSApp.activate()` is asynchronous, so reading keyWindow/mainWindow
            // synchronously here (the common caller is a notification click while
            // Macterm is inactive) returns nil and makes restoreFocus no-op. Fall
            // back to the AppDelegate's cached terminal window when both are still
            // nil (an ordered-out/unfocused SwiftUI window reports neither).
            // The window SHOWING the project comes first (#345): the pane's
            // NSView lives in that window's hierarchy, and `revealProject`
            // fronted it — the key window can still be the one the user was
            // in a moment ago while activation is in flight.
            DispatchQueue.main.async {
                let showing = self.windows.first { $0.activeProjectID == projectID }
                    .flatMap { self.nsWindow(for: $0) }
                let window = showing
                    ?? NSApp.keyWindow
                    ?? NSApp.mainWindow
                    ?? self.appDelegate?.mainWindow
                FocusRestoration.restoreFocus(to: paneID, in: tab.splitRoot, window: window)
            }
        }
    }

    func focusedPane(for projectID: UUID) -> Pane? {
        model.activeTab(of: projectID)?.focusedPane
    }

    // MARK: - Pane focus navigation

    func focusPaneInDirection(_ direction: PaneFocusDirection, projectID: UUID) {
        guard let tab = model.activeTab(of: projectID),
              let focusedID = tab.focusedPaneID
        else { return }
        if let bestID = tab.splitRoot.nearestPane(from: focusedID, direction: direction) {
            writer.paneFocus(bestID)
        }
    }

    /// Swap the focused pane with its neighbor in `direction` (Move Pane
    /// Left/Right/Up/Down). The neighbor is the pane that Focus in the same
    /// direction would go to. Shells and focus stay with their panes.
    func moveFocusedPane(_ direction: PaneFocusDirection, projectID: UUID) {
        guard let tab = model.activeTab(of: projectID), swapFocusedPane(tab, direction: direction) else { return }
        persistState()
    }

    /// Whether Move Pane in `direction` has a pane to swap with.
    func canMoveFocusedPane(_ direction: PaneFocusDirection, projectID: UUID) -> Bool {
        guard let tab = model.activeTab(of: projectID), let paneID = tab.focusedPaneID else { return false }
        return tab.splitRoot.nearestPane(from: paneID, direction: direction) != nil
    }

    /// Cycle focus through the active tab's panes in tree order, wrapping at
    /// the ends. `forward` moves to the next pane; otherwise the previous.
    func cyclePane(forward: Bool, projectID: UUID) {
        guard let tab = model.activeTab(of: projectID) else { return }
        let panes = tab.splitRoot.allPanes()
        guard panes.count > 1 else { return }
        let current = tab.focusedPaneID.flatMap { id in panes.firstIndex(where: { $0.id == id }) } ?? 0
        let step = forward ? 1 : -1
        let next = panes[(current + step + panes.count) % panes.count]
        writer.paneFocus(next.id)
    }

    // MARK: - Project navigation

    func selectNextProject(projects: [Project]) {
        stepProject(1, projects: projects)
    }

    func selectPreviousProject(projects: [Project]) {
        stepProject(-1, projects: projects)
    }

    /// Project cycling treats the project of the top section (Pinned) as a
    /// slot ABOVE the first project and the project of the bottom section
    /// (Scratch Tabs) as a slot BELOW the last (where the sidebar draws
    /// them) — without it, the keyboard could enter a section but never
    /// leave it. `projects` is in tree order, so every project, with a
    /// folder or not, is a slot in the order of the sidebar. A section
    /// project is a slot only while it has a tab: it has no project screen
    /// (issue 1362), so Pinned with only rows that do not run is no slot.
    private func stepProject(_ step: Int, projects: [Project]) {
        var slots = projects.map(\.id)
        if let pinned = pinnedProjectID, !model.tabs(of: pinned).isEmpty {
            slots.insert(pinned, at: 0)
        }
        for bottom in model.projects where bottom.sidebar == .bottom && !model.tabs(of: bottom.id).isEmpty {
            slots.append(bottom.id)
        }
        guard slots.count > 1, let current = activeProjectID,
              let i = slots.firstIndex(of: current)
        else { return }
        let target = slots[(i + step + slots.count) % slots.count]
        if showsPinnedRecords(target) {
            selectPinnedProject()
        } else if let project = projects.first(where: { $0.id == target }) ?? model.project(target) {
            selectProject(project)
        }
    }

    // MARK: - Focus

    /// Hand first responder back to the pane the user is working in — the
    /// palette closing, a sidebar rename ending, the overlay sidebar
    /// collapsing.
    ///
    /// Only for a window that is actually KEY. "The pane the user is working
    /// in" is otherwise a guess, and the fallback below is what every caller
    /// has always got: with the quick terminal up, the panel holds key and its
    /// own restore paths own the focus.
    func restoreFocusToActivePane() {
        guard let projectID = activeProjectID else { return }
        if let window = keyOrFirstWindow,
           let nsWindow = nsWindow(for: window), nsWindow.isKeyWindow,
           let tab = selectedTab(for: projectID, in: window),
           let paneID = tab.focusedPaneID
        {
            FocusRestoration.restoreFocus(to: paneID, in: tab.splitRoot, window: nsWindow)
            return
        }
        guard let tab = model.activeTab(of: projectID),
              let paneID = tab.focusedPaneID
        else { return }
        FocusRestoration.restoreFocus(
            to: paneID,
            in: tab.splitRoot,
            window: NSApp.keyWindow ?? NSApp.mainWindow
        )
    }

    private func markActiveTabSeen(projectID: UUID) {
        guard projectID == activeProjectID else { return }
        model.activeTab(of: projectID)?.markFocusedPaneSeen()
    }

    /// Marks `paneID` seen when it is the focused pane of the active tab,
    /// the app is active, and the key window draws the pane
    /// (`paneIsInKeyWindow`). The other panes of the tab keep their marks
    /// until they get the focus (`TerminalTab.markFocusedPaneSeen`). Reads
    /// `isAppActive`, not `NSApp.isActive`: NSApp is nil during init
    /// (`pollNow`) and in tests.
    func markSeenIfActive(paneID: UUID, projectID: UUID) {
        guard isAppActive(),
              projectID == activeProjectID,
              let tab = model.activeTab(of: projectID),
              tab.focusedPaneID == paneID,
              let pane = tab.focusedPane,
              paneIsInKeyWindow(pane)
        else { return }
        pane.markSeen()
    }

    /// A project that was just added gets its first tab at once, so that
    /// no project with a folder is without tabs (design 010 section 11).
    /// `ProjectStore.onAdd` calls it for every path that adds a project
    /// (`MactermApp` connects the two).
    func projectAdded(_ project: Project) {
        guard model.tabs(of: project.id).isEmpty, project.hasFolder else { return }
        createTab(projectID: project.id, projectPath: project.path, warms: false)
    }
}

/// The answers of one `AppState.askPlainShells`.
@MainActor
private final class CloseJudgement {
    /// The panes whose host has not answered yet.
    private(set) var waiting: Set<UUID>
    /// The verdict of each pane whose host answered.
    private(set) var answers: [UUID: Bool] = [:]
    var isDone = false
    var deadline: Task<Void, Never>?

    init(waiting: Set<UUID>) {
        self.waiting = waiting
    }

    func record(_ answer: Bool?, for pane: UUID) {
        waiting.remove(pane)
        if let answer { answers[pane] = answer }
    }
}
