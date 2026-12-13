import AppKit
import SwiftUI

/// The preview of a tab while the pointer rests on its sidebar row (issue
/// 0972). It shows the whole tab as the tab switcher's card does: a mosaic
/// of its panes in their split layout (`PaneMosaic`), from the same live
/// sampling (`TabCycler.beginTabPreview`).
///
/// - The row reports its hover through `RowHoverTracker`. The preview
///   shows after `delay`. While one shows, a hover on another row shows
///   that row's tab at once. An exit removes it after `closeGrace`, so a
///   move to the next row does not close and open it again.
/// - A press, a scroll or a key removes it, and so does a cycle of Recent
///   Tab or the app that goes to the back. A delay timer that is in the
///   default run-loop mode does not fire while a menu or a drag tracks.
/// - The row gives no hover for the tab that its window shows, and none
///   while the row is renamed (`SidebarTabRow`).
/// - It is an `NSPopover`, which never takes the key. With Reduce Motion,
///   it does not animate.
///
/// Every way a preview ends goes through `dismiss`, which parks the
/// renderers that it woke.
@MainActor
final class SidebarTabPreview {
    /// The time that the pointer rests on a row before its preview shows.
    var delay: TimeInterval = 0.5
    /// The time after an exit before the preview goes. A hover on another
    /// row in that time keeps the preview and shows that row's tab.
    var closeGrace: TimeInterval = 0.15

    /// The width of the preview's mosaic, in points.
    static let previewWidth: CGFloat = 320

    private let tabCycler: TabCycler
    /// Whether the user wants previews (`Preferences.showSidebarTabPreview`).
    var isEnabled: () -> Bool = { Preferences.shared.showSidebarTabPreview }
    /// Shows the preview of `tab` at `anchor`. A seam for tests.
    var present: (TerminalTab, NSView) -> Void
    /// Removes the preview that shows. A seam for tests.
    var close: () -> Void

    /// The tab that the preview shows, nil while none shows.
    private(set) var shownTabID: UUID?
    /// A hover that waits for `delay`.
    private struct Pending {
        let tab: TerminalTab
        let anchor: NSView
        let aspect: CGFloat?
    }

    private var pending: Pending?
    private var delayTimer: Timer?
    private var closeTimer: Timer?
    private var eventMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    init(tabCycler: TabCycler, appState: @escaping () -> AppState?) {
        self.tabCycler = tabCycler
        let popover = SidebarTabPreviewPopover(appState: appState)
        present = { popover.show($0, at: $1) }
        close = { popover.close() }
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
        if shownTabID != nil || delay <= 0 {
            showPending()
            return
        }
        delayTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPending() }
        }
        // Default mode only: no preview opens while a menu or a drag tracks.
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
        guard shownTabID == tabID else {
            if shownTabID == nil, pending == nil { dismiss() }
            return
        }
        guard closeGrace > 0 else {
            dismiss()
            return
        }
        closeTimer?.invalidate()
        let timer = Timer(timeInterval: closeGrace, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
    }

    /// Remove the preview, and park the renderers that it woke.
    func dismiss() {
        delayTimer?.invalidate()
        delayTimer = nil
        closeTimer?.invalidate()
        closeTimer = nil
        pending = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        if shownTabID != nil {
            shownTabID = nil
            close()
        }
        tabCycler.endTabPreview()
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
        guard shownTabID != tab.id else { return }
        tabCycler.endTabPreview()
        tabCycler.beginTabPreview(tab, aspect: next.aspect)
        shownTabID = tab.id
        present(tab, next.anchor)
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

/// The popover of the sidebar preview. One instance: one pointer shows one
/// preview at a time.
@MainActor
private final class SidebarTabPreviewPopover {
    private let appState: () -> AppState?
    private var popover: NSPopover?

    init(appState: @escaping () -> AppState?) {
        self.appState = appState
    }

    func show(_ tab: TerminalTab, at anchor: NSView) {
        guard let appState = appState() else { return }
        let content = SidebarTabPreviewContent(tab: tab).environment(appState)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if let popover, popover.isShown {
            // Another row while a preview shows: the same popover moves to
            // that row with no animation.
            popover.animates = false
            popover.close()
        }
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = !reduceMotion
        popover.contentViewController = NSHostingController(rootView: AnyView(content))
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxX)
        self.popover = popover
    }

    func close() {
        popover?.close()
        popover = nil
    }
}

/// The content of the preview: the tab's panes as the switcher's card shows
/// them, at the pane region's aspect.
private struct SidebarTabPreviewContent: View {
    let tab: TerminalTab
    @Environment(AppState.self)
    private var appState

    private static let cornerRadius: CGFloat = 6

    var body: some View {
        let aspect = max(appState.paneContainerAspect ?? PaneMosaic.fallbackAspect, 0.2)
        PaneMosaic(node: tab.splitRoot)
            .aspectRatio(aspect, contentMode: .fit)
            .frame(width: SidebarTabPreview.previewWidth)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            )
            .padding(8)
            .accessibilityHidden(true)
    }
}
