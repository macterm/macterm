import AppKit
import SwiftUI

/// The preview of a tab while the pointer rests on its sidebar row (issue
/// 0972). It shows the whole tab as the tab switcher's card does: a mosaic
/// of its panes in their split layout (`PaneMosaic`), from the same live
/// sampling (`TabCycler.beginTabPreview`).
///
/// - The row reports its hover through `RowHoverTracker`. The first card
///   opens after `delay`, when the tab's pictures are ready.
/// - **One card follows the pointer** (Ethan, UI review 0978). While the
///   card shows, a hover on another tab row moves the same popover to that
///   row. It does not close and open again.
/// - The card changes to a tab when each pane of the tab has a new picture
///   (`TabCycler.hasFreshPictures`), or at `readyTimeout`. Until then the
///   card shows the last tab. It never shows a blank card for a move.
/// - On a row with no preview (the shown tab, a project row), the card
///   stays at its last row. When the pointer leaves the rows, the card
///   closes after `closeGrace`. In `warmWindow` after that close, a tab row
///   shows its card with no delay.
/// - A press, a scroll or a key removes the card. A Recent Tab cycle, an
///   inactive app, a closed window and a closed pane of its tab also
///   remove it.
/// - The delay timer is in the default run-loop mode. It does not fire
///   during the tracking loop of a menu or a drag.
/// - It is an `NSPopover` that ignores the mouse and does not animate.
///
/// Every way a preview ends goes through `dismiss`, which parks the
/// renderers that it woke.
@MainActor
final class SidebarTabPreview {
    /// The time that the pointer rests on a row before the first card
    /// opens.
    var delay: TimeInterval = 0.5
    /// The time after the pointer leaves the rows before the card closes.
    var closeGrace: TimeInterval = 0.3
    /// The time after a close in which a tab row opens its card with no
    /// delay.
    var warmWindow: TimeInterval = 1
    /// The longest time that the card waits for new pictures of a tab.
    var readyTimeout: TimeInterval = 0.6

    /// The largest width and height of the preview's mosaic, in points.
    static let maxPreviewWidth: CGFloat = 400
    static let maxPreviewHeight: CGFloat = 300

    private let tabCycler: TabCycler
    /// Whether the user wants previews (`Preferences.showSidebarTabPreview`).
    var isEnabled: () -> Bool = { Preferences.shared.showSidebarTabPreview }
    /// Whether each pane of `tab` has a new picture. A seam for tests.
    var isReady: (TerminalTab) -> Bool
    /// Opens the card on `tab` at `anchor`. A seam for tests.
    var present: (TerminalTab, NSView) -> Void
    /// Moves the open card to `anchor` and shows `tab`. A seam for tests.
    var move: (TerminalTab, NSView) -> Void
    /// Closes the card. A seam for tests.
    var close: () -> Void
    /// The clock. A seam for tests.
    var now: () -> Date = { Date() }

    /// The tab that the card shows, nil while no card shows.
    private var shownTab: TerminalTab?
    var shownTabID: UUID? { shownTab?.id }

    /// The tab whose panes the preview woke: the shown tab, or the next tab
    /// while the card waits for its pictures.
    private struct Target {
        let tab: TerminalTab
        let anchor: NSView
        let start: Date
    }

    private var target: Target?

    /// A hover that waits for `delay`.
    private struct Pending {
        let tab: TerminalTab
        let anchor: NSView
        let aspect: CGFloat?
    }

    private var pending: Pending?
    private var delayTimer: Timer?
    private var closeTimer: Timer?
    private var lastClose: Date?
    private var eventMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    init(tabCycler: TabCycler, appState: @escaping () -> AppState?) {
        self.tabCycler = tabCycler
        let popover = SidebarTabPreviewPopover(appState: appState)
        present = { popover.show($0, at: $1) }
        move = { popover.move($0, to: $1) }
        close = { popover.close() }
        isReady = { [unowned tabCycler] in tabCycler.hasFreshPictures(of: $0) }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        tabCycler.onLiveSample = { [weak self] in self?.revealWhenReady() }
    }

    /// The pointer came onto the row of `tab`. `aspect` shapes the mosaic
    /// when the tab's pictures cannot.
    func pointerEntered(_ tab: TerminalTab, anchor: NSView, aspect: CGFloat?) {
        cancelClose()
        guard isEnabled(), NSEvent.pressedMouseButtons == 0 else {
            dismiss()
            return
        }
        installEventMonitor()
        pending = Pending(tab: tab, anchor: anchor, aspect: aspect)
        if shownTab != nil || delay <= 0 || isWarm {
            showPending()
            return
        }
        delayTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPending() }
        }
        // Default mode only: no card opens during the tracking loop of a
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
        if shownTab != nil {
            if target?.tab.id == tabID || shownTab?.id == tabID { scheduleClose() }
        } else if target?.tab.id == tabID {
            dismiss()
        }
    }

    /// The pointer came onto, or left, a row that has no preview: the tab
    /// that the window shows, a renamed row or a project row. The card stays
    /// at its last row while the pointer is on such a row.
    func pointerOnRowWithoutPreview(_ inside: Bool) {
        guard shownTab != nil else { return }
        if inside { cancelClose() } else { scheduleClose() }
    }

    /// Whether the card shows or waits for one of `panes`.
    func involves(_ panes: [Pane]) -> Bool {
        let ids = Set(panes.map(\.id))
        return [shownTab, target?.tab].contains { tab in
            tab?.splitRoot.allPanes().contains { ids.contains($0.id) } ?? false
        }
    }

    /// Remove the card, and park the renderers that it woke.
    func dismiss() {
        lastClose = nil
        end()
    }

    private func end() {
        delayTimer?.invalidate()
        delayTimer = nil
        cancelClose()
        pending = nil
        target = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        if shownTab != nil {
            shownTab = nil
            close()
        }
        tabCycler.endTabPreview()
    }

    private func scheduleClose() {
        cancelClose()
        guard closeGrace > 0 else {
            closeAfterExit()
            return
        }
        let timer = Timer(timeInterval: closeGrace, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeAfterExit() }
        }
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
    }

    private func cancelClose() {
        closeTimer?.invalidate()
        closeTimer = nil
    }

    /// The pointer left the rows: close the card, and open the next card in
    /// `warmWindow` with no delay.
    private func closeAfterExit() {
        lastClose = now()
        end()
    }

    private var isWarm: Bool {
        guard let lastClose else { return false }
        return now().timeIntervalSince(lastClose) < warmWindow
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
        target = Target(tab: tab, anchor: next.anchor, start: now())
        tabCycler.beginTabPreview(tab, aspect: next.aspect)
        revealWhenReady()
    }

    /// Show the target tab when each of its panes has a new picture, or at
    /// `readyTimeout`. The sampler calls it at each sample.
    private func revealWhenReady() {
        guard let target, shownTab?.id != target.tab.id else { return }
        guard isReady(target.tab) || now().timeIntervalSince(target.start) >= readyTimeout else { return }
        if shownTab == nil {
            present(target.tab, target.anchor)
        } else {
            move(target.tab, target.anchor)
        }
        shownTab = target.tab
    }

    /// A press, a scroll or a key ends the card. The row's own press (a
    /// selection, a drag, a menu, a rename) starts with one of them.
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
        guard shown?.id != tab.id, !presentation.isRenaming(.tab(tab.id)) else {
            preview.pointerExited(tab.id)
            preview.pointerOnRowWithoutPreview(inside)
            return
        }
        guard inside else {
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
    /// The view that the open popover is shown relative to.
    private weak var positioningView: NSView?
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
        let base = Self.positioningView(for: anchor)
        positioningView = base
        popover.show(relativeTo: base.convert(anchor.bounds, from: anchor), of: base, preferredEdge: .maxX)
        // The preview takes no click: a click goes to what is under it.
        popover.contentViewController?.view.window?.ignoresMouseEvents = true
        self.popover = popover
    }

    /// Move the open popover to `anchor` and show `tab`. The popover keeps
    /// its positioning view (the outline view) and changes only its
    /// `positioningRect`, so it moves and does not close.
    func move(_ tab: TerminalTab, to anchor: NSView) {
        guard let popover, popover.isShown, let base = positioningView,
              base === Self.positioningView(for: anchor)
        else {
            show(tab, at: anchor)
            return
        }
        popover.positioningRect = base.convert(anchor.bounds, from: anchor)
        model.tab = tab
    }

    /// The view that every row of one sidebar shares: the outline view, so
    /// that a move to another row can keep the popover.
    private static func positioningView(for anchor: NSView) -> NSView {
        anchor.enclosingScrollView?.documentView ?? anchor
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
/// them, at the tab's own aspect. The separator color fills the gaps
/// between the panes and a 1 pt edge around them. The panes then show their
/// edges when the terminal and the popover have the same color.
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
                .padding(1)
                .background(Color(nsColor: .separatorColor))
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .padding(8)
                // The row already has the tab's title.
                .accessibilityHidden(true)
        }
    }
}
