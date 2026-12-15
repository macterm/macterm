import AppKit
import SwiftUI

/// The preview of a tab while the pointer rests on its sidebar row (issue
/// 0972). It shows the whole tab as the tab switcher's card does: a mosaic
/// of its panes in their split layout (`PaneMosaic`), from the same live
/// sampling (`TabCycler.beginTabPreview`).
///
/// - The row reports its hover through `RowHoverTracker`. The first
///   preview shows after `delay`.
/// - **One card follows the pointer** (Ethan, UI review 0978): while it
///   shows, a hover on another row moves the same popover to that row and
///   shows that row's tab at once. It does not close and open again.
/// - The card changes to a tab only when each pane of that tab has a
///   picture, or after `readyTimeout`. Until then it keeps the last
///   pictures, so it never shows a blank card.
/// - An exit removes the card after `closeGrace`, so the pointer can cross
///   a row with no preview (the shown tab, a project row) and keep the
///   card. A hover on a tab row in `warmWindow` after that shows at once.
/// - A press, a scroll or a key removes the preview. A Recent Tab cycle,
///   an inactive app, a closed window and a closed pane of the tab also
///   remove it.
/// - The delay timer is in the default run-loop mode. It does not fire
///   during the tracking loop of a menu or a drag.
/// - The row gives no hover for the tab that its window shows, and none
///   while the row is renamed (`SidebarTabPreviewTracker`).
/// - It is an `NSPopover` that ignores the mouse and does not animate.
///
/// Every way a preview ends goes through `dismiss`, which parks the
/// renderers that it woke.
@MainActor
final class SidebarTabPreview {
    /// The time that the pointer rests on a row before the first preview
    /// shows.
    var delay: TimeInterval = 0.5
    /// The time after an exit before the card goes. A hover on another tab
    /// row in that time moves the card to that row.
    var closeGrace: TimeInterval = 0.3
    /// The time after an exit closed the card in which a hover on a tab row
    /// shows its preview with no delay.
    var warmWindow: TimeInterval = 1
    /// The longest time that the card waits for the pictures of a tab.
    var readyTimeout: TimeInterval = 0.6
    private static let readyPoll: TimeInterval = 0.05

    /// The largest width and height of the preview's mosaic, in points.
    static let maxPreviewWidth: CGFloat = 400
    static let maxPreviewHeight: CGFloat = 300

    private let tabCycler: TabCycler
    /// Whether the user wants previews (`Preferences.showSidebarTabPreview`).
    var isEnabled: () -> Bool = { Preferences.shared.showSidebarTabPreview }
    /// Whether each pane of `tab` has a picture. A seam for tests.
    var isReady: (TerminalTab) -> Bool
    /// Opens the card on `tab` at `anchor`. A seam for tests.
    var present: (TerminalTab, NSView) -> Void
    /// Moves the open card to `anchor` and shows `tab`. A seam for tests.
    var move: (TerminalTab, NSView) -> Void
    /// Closes the card. A seam for tests.
    var close: () -> Void
    /// The clock, for the warm window. A seam for tests.
    var now: () -> Date = { Date() }

    /// The tab that the card shows, nil while no card shows.
    private(set) var shownTabID: UUID?
    /// The tab whose panes the preview woke. It is the shown tab, or the
    /// next tab while the card waits for its pictures.
    private var target: Target?
    private struct Target {
        let tab: TerminalTab
        let anchor: NSView
        let start: Date
    }

    /// A hover that waits for `delay`.
    private struct Pending {
        let tab: TerminalTab
        let anchor: NSView
        let aspect: CGFloat?
    }

    private var pending: Pending?
    private var delayTimer: Timer?
    private var closeTimer: Timer?
    private var readyTimer: Timer?
    private var lastExitClose: Date?
    private var eventMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    init(tabCycler: TabCycler, appState: @escaping () -> AppState?) {
        self.tabCycler = tabCycler
        let popover = SidebarTabPreviewPopover(appState: appState)
        present = { popover.show($0, at: $1) }
        move = { popover.move($0, to: $1) }
        close = { popover.close() }
        isReady = { [unowned tabCycler] tab in
            tab.splitRoot.allPanes().allSatisfy { tabCycler.panePreviews[$0.id]?.image != nil }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
    }

    /// The pointer came onto the row of `tab`. `aspect` shapes the mosaic
    /// as the window's pane region.
    func pointerEntered(_ tab: TerminalTab, anchor: NSView, aspect: CGFloat?) {
        closeTimer?.invalidate()
        closeTimer = nil
        guard isEnabled(), NSEvent.pressedMouseButtons == 0 else {
            dismiss()
            return
        }
        installEventMonitor()
        pending = Pending(tab: tab, anchor: anchor, aspect: aspect)
        if shownTabID != nil || delay <= 0 || isWarm {
            showPending()
            return
        }
        delayTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPending() }
        }
        // Default mode only: no preview opens during the tracking loop of a
        // menu or a drag.
        RunLoop.main.add(timer, forMode: .default)
        delayTimer = timer
    }

    /// The pointer left the row of `tabID`.
    func pointerExited(_ tabID: UUID) {
        if pending?.tab.id == tabID {
            delayTimer?.invalidate()
            delayTimer = nil
            pending = nil
        }
        guard target?.tab.id == tabID || shownTabID == tabID else {
            if target == nil, pending == nil { dismiss() }
            return
        }
        guard shownTabID != nil, closeGrace > 0 else {
            if shownTabID != nil { lastExitClose = now() }
            dismiss(keepsWarm: true)
            return
        }
        closeTimer?.invalidate()
        let timer = Timer(timeInterval: closeGrace, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.lastExitClose = self.now()
                self.dismiss(keepsWarm: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
    }

    /// Remove the preview, and park the renderers that it woke.
    func dismiss() {
        dismiss(keepsWarm: false)
    }

    private func dismiss(keepsWarm: Bool) {
        if !keepsWarm { lastExitClose = nil }
        delayTimer?.invalidate()
        delayTimer = nil
        closeTimer?.invalidate()
        closeTimer = nil
        readyTimer?.invalidate()
        readyTimer = nil
        pending = nil
        target = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        if shownTabID != nil {
            shownTabID = nil
            close()
        }
        tabCycler.endTabPreview()
    }

    /// An exit closed the card a moment ago.
    private var isWarm: Bool {
        guard let lastExitClose else { return false }
        return now().timeIntervalSince(lastExitClose) < warmWindow
    }

    private func showPending() {
        delayTimer?.invalidate()
        delayTimer = nil
        guard let next = pending else { return }
        pending = nil
        let tab = next.tab
        guard isEnabled(), next.anchor.window != nil, !tabCycler.isCycling else {
            dismiss()
            return
        }
        guard target?.tab.id != tab.id else { return }
        tabCycler.endTabPreview()
        tabCycler.beginTabPreview(tab, aspect: next.aspect)
        target = Target(tab: tab, anchor: next.anchor, start: now())
        revealWhenReady()
    }

    /// Show the target tab when each of its panes has a picture, or at
    /// `readyTimeout`. Until then the card keeps what it shows.
    private func revealWhenReady() {
        readyTimer?.invalidate()
        readyTimer = nil
        guard let target else { return }
        guard isReady(target.tab) || now().timeIntervalSince(target.start) >= readyTimeout else {
            let timer = Timer(timeInterval: Self.readyPoll, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.revealWhenReady() }
            }
            RunLoop.main.add(timer, forMode: .common)
            readyTimer = timer
            return
        }
        if shownTabID == nil {
            present(target.tab, target.anchor)
        } else {
            move(target.tab, target.anchor)
        }
        shownTabID = target.tab.id
    }

    /// A press, a scroll or a key ends the preview. The row's own press
    /// (a selection, a drag, a menu, a rename) starts with one of them.
    private func installEventMonitor() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            self?.dismiss()
            return event
        }
    }
}

/// The hover of a tab row, for its preview: a `RowHoverTracker` behind the
/// row. No hover for the tab that the window shows, none while the row is
/// renamed, and none in a sidebar that only follows the window.
struct SidebarTabPreviewTracker: View {
    let tab: TerminalTab
    let presentation: SidebarPresentationState
    let isInteractive: Bool
    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState
    @State
    private var isHovered = false

    var body: some View {
        if isInteractive {
            HiddenInSidebarDragImage {
                RowHoverTracker(isHovered: $isHovered, onHoverView: { inside, anchor in
                    hoverChanged(inside, anchor: anchor)
                })
            }
        }
    }

    /// The tab that the window shows, nil on the project screen.
    private var shownTab: TerminalTab? {
        windowState.activeProjectID.flatMap { appState.selectedTab(for: $0, in: windowState) }
    }

    private func hoverChanged(_ inside: Bool, anchor: NSView) {
        let preview = appState.sidebarTabPreview
        let shown = shownTab
        guard inside, shown?.id != tab.id, !presentation.isRenaming(.tab(tab.id)) else {
            preview.pointerExited(tab.id)
            return
        }
        preview.pointerEntered(tab, anchor: anchor, aspect: shown.flatMap(PanePreviewCapture.containerAspect(of:)))
    }
}

/// The popover of the sidebar preview. One popover: one pointer shows one
/// preview at a time, and a move to another row re-anchors it.
@MainActor
private final class SidebarTabPreviewPopover {
    private let appState: () -> AppState?
    private var popover: NSPopover?
    private let model = SidebarTabPreviewModel()

    init(appState: @escaping () -> AppState?) {
        self.appState = appState
    }

    func show(_ tab: TerminalTab, at anchor: NSView) {
        guard let appState = appState() else { return }
        close()
        model.tab = tab
        let host = NSHostingController(
            rootView: AnyView(SidebarTabPreviewContent(model: model).environment(appState))
        )
        host.sizingOptions = .preferredContentSize
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.contentViewController = host
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
        // The preview takes no click: a click goes to what is under it.
        popover.contentViewController?.view.window?.ignoresMouseEvents = true
        self.popover = popover
    }

    /// Show `tab` in the open popover, beside `anchor`.
    func move(_ tab: TerminalTab, to anchor: NSView) {
        guard let popover, popover.isShown else {
            show(tab, at: anchor)
            return
        }
        model.tab = tab
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
    }

    func close() {
        popover?.close()
        popover = nil
    }
}

/// The tab that the popover shows.
@MainActor
@Observable
private final class SidebarTabPreviewModel {
    var tab: TerminalTab?
}

/// The content of the preview: the tab's panes as the switcher's card shows
/// them, at the tab's own aspect. The gaps between the panes and the edge
/// have the separator color, so the panes show their edges also when the
/// terminal and the popover have the same color.
private struct SidebarTabPreviewContent: View {
    let model: SidebarTabPreviewModel
    @Environment(AppState.self)
    private var appState

    private static let cornerRadius: CGFloat = 6

    var body: some View {
        if let tab = model.tab {
            let aspect = max(
                PaneMosaic.aspect(of: tab.splitRoot, previews: appState.panePreviews)
                    ?? appState.paneContainerAspect ?? PaneMosaic.fallbackAspect,
                0.2
            )
            let width = min(SidebarTabPreview.maxPreviewWidth, SidebarTabPreview.maxPreviewHeight * aspect)
            PaneMosaic(node: tab.splitRoot)
                .frame(width: width, height: width / aspect)
                .background(Color(nsColor: .separatorColor))
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                )
                .padding(8)
                // The row already has the tab's title.
                .accessibilityHidden(true)
        }
    }
}
