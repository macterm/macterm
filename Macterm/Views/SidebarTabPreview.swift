import AppKit
import SwiftUI

/// The preview of a tab while the pointer rests on its sidebar row (issue
/// 0972). It shows the whole tab as the tab switcher's card does: a mosaic
/// of its panes in their split layout (`PaneMosaic`), from the same live
/// sampling (`TabCycler.beginTabPreview`).
///
/// - The row reports its hover through `RowHoverTracker`. The first card
///   opens after `delay`.
/// - **The pointer's real position decides, not the hover event** (UI
///   review 1015, `isUnderPointer`). A busy app gets the events late, and
///   the pointer can be some rows away then. A late event opens no card and
///   wakes no renderer. `watchInterval` checks the position again, so an
///   exit that never came also removes the card.
/// - **One card follows the pointer** (Ethan, UI review 0978). While the
///   card shows, a hover on another tab row moves the same popover to that
///   row. It does not close and open again.
/// - **The card shows a tab's last pictures until new ones come.** During a
///   roam, the renderers wake only when the pointer rests on a row
///   (`liveDelay`).
/// - **The card goes to the row under the pointer at once** (Ethan, issue
///   1103). For a tab with no picture, it keeps the pictures of its last
///   tab until the woken renderers draw, then it shows the new tab. With no
///   card, a tab with no picture opens none. The card is therefore never
///   blank.
/// - A hover never starts the shells of a project that no window opened,
///   so its tabs have no picture.
/// - **The card stays at a row that the pointer left for `closeGrace` at
///   most** (UI review 1004), wherever the pointer went: a tab with no
///   picture, a row with no preview (the shown tab, a project row), or out
///   of the rows.
/// - Only the exit of the row under the pointer counts (`row`). AppKit can
///   report the exit of a row after the pointer came onto the next one.
/// - After a card, the next tab row shows its card with no delay while the
///   pointer stays on the rows, and for `warmWindow` after it leaves them.
/// - A press, a scroll or a key removes the card (`inputBegan`), and no new
///   one opens until the pointer goes to another row. A
///   Recent Tab cycle, an inactive app, a closed window and a closed pane of
///   its tab also remove it.
/// - The delay timers are in the default run-loop mode. They do not fire
///   during the tracking loop of a menu or a drag.
/// - It is an `NSPopover` that ignores the mouse. It has the popover's own
///   animation (Ethan, issue 1045, `NSPopover.animates`) for the show and
///   the close. **The card slides to the next row** (Ethan, issue 1103):
///   AppKit moves a shown popover in one frame when its `positioningRect`
///   or `contentSize` changes, also with `animates`. In an
///   `NSAnimationContext` group with `allowsImplicitAnimation`, it slides
///   the popover and its arrow, and a new move during a slide starts from
///   where the card is. The move and the change of size are one group. The
///   content has the size of the card in each step of the slide
///   (`SidebarTabPreviewController`), so each step shows the whole card.
///   With Reduce Motion, nothing animates.
///
/// Only the tab of the row under the pointer has its renderers awake. Every
/// way that a hover ends goes through `stopWaiting`, which parks them.
@MainActor
final class SidebarTabPreview {
    /// The time that the pointer rests on a row before the first card
    /// opens.
    var delay: TimeInterval = 0.5
    /// The time that the pointer rests on a row before a card that came with
    /// no delay goes live. A wake builds the renderer's GPU resources again,
    /// and a roam does not need it.
    var liveDelay: TimeInterval = 0.4
    /// The longest time that the card stays after the pointer left its row.
    var closeGrace: TimeInterval = 0.3
    /// The time after the pointer leaves the rows in which a tab row opens
    /// its card with no delay.
    var warmWindow: TimeInterval = 1

    /// The time between two checks of the pointer's position. It finds an
    /// exit that AppKit lost, on every row.
    var watchInterval: TimeInterval = 0.1

    /// The largest width and height of the preview's mosaic, in points.
    static let maxPreviewWidth: CGFloat = 400
    static let maxPreviewHeight: CGFloat = 300

    private let tabCycler: TabCycler
    /// Whether the user wants previews (`Preferences.showSidebarTabPreview`).
    var isEnabled: () -> Bool = { Preferences.shared.showSidebarTabPreview }
    /// Whether each pane of `tab` has a picture. A seam for tests.
    var hasPictures: (TerminalTab) -> Bool
    /// Whether the pointer is on the row of a tracking view now, whatever
    /// the last hover event said. A seam for tests.
    var isUnderPointer: (NSView) -> Bool = { $0.containsPointer }
    /// The pointer's place on the screen. A seam for tests.
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    /// Opens the card on `tab` at `anchor`. A seam for tests.
    var present: (TerminalTab, NSView) -> Void
    /// Moves the open card to `anchor` and shows `tab` in it. A seam for
    /// tests.
    var move: (TerminalTab, NSView) -> Void
    /// Closes the card. A seam for tests.
    var close: () -> Void
    /// The clock. A seam for tests.
    var now: () -> Date = { Date() }

    /// The tab that the card shows, nil while no card shows.
    private var shownTab: TerminalTab?
    var shownTabID: UUID? { shownTab?.id }

    /// The row under the pointer, by its tracking view.
    private weak var row: NSView?

    /// The tab of the row under the pointer.
    private struct Hover {
        let tab: TerminalTab
        let anchor: NSView
        let aspect: CGFloat?
    }

    /// The hover under the pointer, from its start to its end. Nil on a row
    /// with no preview.
    private var hover: Hover?
    /// Runs while `hover` waits for `delay` or for `liveDelay`.
    private var waitTimer: Timer?
    private var closeTimer: Timer?
    /// Whether a card showed and the pointer then stayed on the rows, or
    /// left them for less than `warmWindow`. A tab row needs no delay then.
    private var isRoaming = false
    private var leftRowsAt: Date?
    /// The row and the place of the pointer at the last press, scroll or
    /// key. A change of the rows can report the same hover again, also from
    /// a new tracking view.
    private weak var quietRow: NSView?
    private var quietLocation: NSPoint?
    private var eventMonitor: Any?
    private var watchTimer: Timer?
    /// Whether a press, a scroll or a key ends the preview now. For tests.
    var watchesInput: Bool { eventMonitor != nil }
    private var resignObserver: NSObjectProtocol?

    init(tabCycler: TabCycler, appState: @escaping () -> AppState?) {
        self.tabCycler = tabCycler
        let popover = SidebarTabPreviewPopover(appState: appState)
        present = { popover.show($0, at: $1) }
        move = { popover.move($0, to: $1) }
        close = { popover.close() }
        hasPictures = { [unowned tabCycler] in tabCycler.hasPictures(of: $0) }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dismiss() }
        }
        tabCycler.onLiveSample = { [weak self] in self?.sampled() }
    }

    /// The pointer came onto the row of `tab`. `aspect` shapes the mosaic
    /// when the tab's pictures cannot. A row can report the same hover again.
    func pointerEntered(_ tab: TerminalTab, anchor: NSView, aspect: CGFloat?) {
        if row === anchor, hover?.tab.id == tab.id { return }
        // A late event must not end the hover of the row under the pointer.
        guard isUnderPointer(anchor) else { return }
        enterRow(anchor)
        guard isEnabled(), NSEvent.pressedMouseButtons == 0 else {
            dismiss()
            return
        }
        guard !isQuiet(anchor) else { return }
        startWatching()
        let next = Hover(tab: tab, anchor: anchor, aspect: aspect)
        hover = next
        if shownTab != nil || isRoaming {
            open(next, hasRested: false)
            if shownTab?.id != tab.id { scheduleClose() }
        } else {
            wait(delay) { $0.open(next, hasRested: true) }
        }
    }

    /// The pointer came onto a row that has no preview: the tab that the
    /// window shows, a renamed row or a project row.
    func pointerEnteredRowWithoutPreview(_ anchor: NSView) {
        guard isUnderPointer(anchor) else { return }
        enterRow(anchor)
        if isRoaming { startWatching() }
        scheduleClose()
    }

    /// The pointer left the row of `anchor`. Nothing when the pointer is on
    /// another row already.
    func pointerExited(_ anchor: NSView) {
        guard row === anchor else { return }
        leaveRow()
    }

    private func enterRow(_ anchor: NSView) {
        if row == nil {
            let away = leftRowsAt.map { now().timeIntervalSince($0) } ?? .infinity
            if away >= warmWindow { isRoaming = false }
        }
        if row !== anchor, quietRow !== anchor { quietRow = nil }
        row = anchor
        stopWaiting()
    }

    private func leaveRow() {
        row = nil
        quietRow = nil
        leftRowsAt = now()
        stopWaiting()
        if shownTab != nil { scheduleClose() } else { end() }
    }

    /// Whether a press, a scroll or a key ended the preview, and since then
    /// the pointer did not move, or it did not leave this row.
    private func isQuiet(_ anchor: NSView) -> Bool {
        if quietLocation == pointerLocation() { quietRow = anchor } else { quietLocation = nil }
        return quietRow === anchor
    }

    /// End the hover, so that no card opens at a row that the pointer left,
    /// and park the renderers that it woke.
    private func stopWaiting() {
        waitTimer?.invalidate()
        waitTimer = nil
        hover = nil
        tabCycler.endTabPreview()
    }

    /// Run `action` after the pointer rested for `time`.
    private func wait(_ time: TimeInterval, then action: @escaping @MainActor (SidebarTabPreview) -> Void) {
        guard time > 0 else {
            action(self)
            return
        }
        let timer = Timer(timeInterval: time, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.waitTimer = nil
                action(self)
            }
        }
        // Default mode only: no card opens during the tracking loop of a
        // menu or a drag.
        RunLoop.main.add(timer, forMode: .default)
        waitTimer = timer
    }

    /// Whether the card shows or waits for one of `panes`.
    func involves(_ panes: [Pane]) -> Bool {
        let ids = Set(panes.map(\.id))
        return [shownTab, hover?.tab].contains { tab in
            tab?.splitRoot.allPanes().contains { ids.contains($0.id) } ?? false
        }
    }

    /// A press, a scroll or a key. The row's own press (a selection, a drag,
    /// a menu, a rename) starts with one of them. The keys come from
    /// `KeyRouter`, which consumes a keybind before a later monitor sees it.
    func inputBegan() {
        guard watchesInput else { return }
        quietRow = row
        quietLocation = pointerLocation()
        dismiss()
    }

    /// Remove the card, and park the renderers that it woke.
    func dismiss() {
        isRoaming = false
        end()
    }

    private func end() {
        stopWaiting()
        stopWatching()
        closeCard()
    }

    private func closeCard() {
        cancelClose()
        guard shownTab != nil else { return }
        shownTab = nil
        close()
    }

    /// The pointer left the row of the card. The time runs from the first
    /// such call, so a roam over rows that get no card does not hold it.
    private func scheduleClose() {
        guard shownTab != nil, closeTimer == nil else { return }
        guard closeGrace > 0 else {
            graceEnded()
            return
        }
        let timer = Timer(timeInterval: closeGrace, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.graceEnded() }
        }
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
    }

    private func cancelClose() {
        closeTimer?.invalidate()
        closeTimer = nil
    }

    /// Close the card. On a row, the hover goes on: the first picture of its
    /// tab opens the card, and a press, a scroll or a key still ends the
    /// roam.
    private func graceEnded() {
        if row == nil { end() } else { closeCard() }
    }

    /// Give the hover its card when its tab has pictures, and make it live.
    /// `hasRested` is true when the pointer already waited `delay`.
    private func open(_ next: Hover, hasRested: Bool) {
        guard isEnabled(), next.anchor.window != nil, !tabCycler.isCycling else {
            dismiss()
            return
        }
        guard isUnderPointer(next.anchor) else {
            leaveRow()
            return
        }
        guard hasPictures(next.tab) else {
            // The card follows the pointer with the pictures that it has.
            if let shownTab { move(shownTab, next.anchor) }
            tabCycler.beginTabPreview(next.tab, aspect: next.aspect)
            return
        }
        reveal(next)
        wait(hasRested ? 0 : liveDelay) { $0.goLive(next) }
    }

    private func goLive(_ next: Hover) {
        guard isUnderPointer(next.anchor) else {
            leaveRow()
            return
        }
        guard !tabCycler.isCycling else { return }
        tabCycler.beginTabPreview(next.tab, aspect: next.aspect)
    }

    /// The sampler took new pictures of the tab under the pointer.
    private func sampled() {
        guard let hover, tabCycler.previewedTabID == hover.tab.id else { return }
        guard isUnderPointer(hover.anchor) else {
            leaveRow()
            return
        }
        if shownTab?.id != hover.tab.id, hasPictures(hover.tab) { reveal(hover) }
    }

    private func reveal(_ next: Hover) {
        cancelClose()
        isRoaming = true
        if shownTab == nil {
            present(next.tab, next.anchor)
        } else {
            move(next.tab, next.anchor)
        }
        shownTab = next.tab
    }

    /// Watch the presses, the scrolls and the pointer's position, from the
    /// first hover to `end`.
    private func startWatching() {
        guard eventMonitor == nil else { return }
        let timer = Timer(timeInterval: watchInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let row = self.row, !self.isUnderPointer(row) else { return }
                self.leaveRow()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        ) { [weak self] event in
            self?.inputBegan()
            return event
        }
    }

    private func stopWatching() {
        watchTimer?.invalidate()
        watchTimer = nil
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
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
        guard inside else {
            preview.pointerExited(anchor)
            return
        }
        let shown = shownTab
        guard shown?.id != tab.id, !presentation.isRenaming(.tab(tab.id)) else {
            preview.pointerEnteredRowWithoutPreview(anchor)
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
    /// The tab of the open popover. Each popover has its own model, so a
    /// popover that fades out keeps its tab while the next one shows.
    private var model = SidebarTabPreviewModel()

    init(appState: @escaping () -> AppState?) {
        self.appState = appState
    }

    func show(_ tab: TerminalTab, at anchor: NSView) {
        guard let appState = appState() else { return }
        close()
        let model = SidebarTabPreviewModel()
        model.tab = tab
        self.model = model
        let host = NSHostingController(
            rootView: AnyView(SidebarTabPreviewContent(model: model).environment(appState))
        )
        host.sizingOptions = .preferredContentSize
        let controller = SidebarTabPreviewController(host: host)
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = Self.animates
        // The content reaches the popover's outline, with its arrow. AppKit
        // clips it.
        popover.hasFullSizeContent = true
        popover.contentViewController = controller
        let base = Self.positioningView(for: anchor)
        positioningView = base
        popover.show(relativeTo: base.convert(anchor.bounds, from: anchor), of: base, preferredEdge: .maxX)
        // The safe area of the popover exists only from the show, and the
        // first size misses it. This size goes in before the first frame.
        if let size = controller.fittedSize() { popover.contentSize = size }
        // The preview takes no click: a click goes to what is under it.
        popover.contentViewController?.view.window?.ignoresMouseEvents = true
        self.popover = popover
    }

    /// Move the open popover to `anchor` and show `tab`. The popover keeps
    /// its positioning view (the outline view) and changes only its
    /// `positioningRect`, so it moves and does not close. The move and the
    /// new size are one implicit animation, because AppKit does not animate
    /// them otherwise (issue 1103). The hosting controller lays out the new
    /// tab in the group, and its size goes to the popover there: its own
    /// update of the popover comes after the group and does not animate.
    /// The content follows the popover's frame in each step of the slide
    /// (`SidebarTabPreviewController`).
    func move(_ tab: TerminalTab, to anchor: NSView) {
        guard let popover, popover.isShown,
              let controller = popover.contentViewController as? SidebarTabPreviewController,
              let base = positioningView, base === Self.positioningView(for: anchor)
        else {
            show(tab, at: anchor)
            return
        }
        popover.animates = Self.animates
        let rect = base.convert(anchor.bounds, from: anchor)
        NSAnimationContext.runAnimationGroup { context in
            context.allowsImplicitAnimation = Self.animates
            model.tab = tab
            if let size = controller.fittedSize() { popover.contentSize = size }
            popover.positioningRect = rect
        }
    }

    /// Whether the popover animates: AppKit's fade, move and resize, off
    /// with Reduce Motion.
    private static var animates: Bool {
        !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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

/// The content controller of the popover. It keeps the hosted content the
/// size of the popover in each step of a slide (Ethan, UI review of issue
/// 1103).
///
/// - AppKit gives the content view of a popover its end size at once, and
///   animates the frame of the popover around it. The content then showed
///   the next tab at its end size in a card of another size: cut off, with
///   bands, or the wrong part.
/// - The view of this controller (`SidebarTabPreviewFollowingView`) takes
///   the size of the popover's frame view, not the size that AppKit gives
///   it. The hosting view fills it, with constraints.
/// - The content fills the size that it gets (`SidebarTabPreviewFrame`), so
///   each step shows the whole card. This is no animation of our own: AppKit
///   animates the popover, and the content takes the popover's size.
@MainActor
private final class SidebarTabPreviewController: NSViewController {
    private let host: NSHostingController<AnyView>

    init(host: NSHostingController<AnyView>) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let view = SidebarTabPreviewFollowingView()
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.view = view
        preferredContentSize = host.preferredContentSize
    }

    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        preferredContentSize = viewController.preferredContentSize
    }

    /// The size of the content for the model as it is now, with the
    /// popover's safe area. Nil before the host has a size, so that the card
    /// never collapses.
    func fittedSize() -> NSSize? {
        host.view.layoutSubtreeIfNeeded()
        let size = host.preferredContentSize
        return size.width > 0 && size.height > 0 ? size : nil
    }
}

/// A view that has the size of its superview (the popover's frame view) in
/// each step of the popover's animation, whatever size AppKit gives it.
private final class SidebarTabPreviewFollowingView: NSView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(superview?.bounds.size ?? newSize)
    }

    override func resize(withOldSuperviewSize _: NSSize) {
        if let superview { frame = superview.bounds }
    }
}

/// Asks for `size`, and gives its content the size that it gets: during a
/// slide, the size of the card in that step.
private struct SidebarTabPreviewFrame: Layout {
    let size: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize {
        // The hosting controller measures with no proposal: its preferred
        // size is `size`. A popover step proposes its own size.
        CGSize(
            width: Self.dimension(proposal.width, or: size.width),
            height: Self.dimension(proposal.height, or: size.height)
        )
    }

    private static func dimension(_ proposed: CGFloat?, or ideal: CGFloat) -> CGFloat {
        guard let proposed, proposed.isFinite else { return ideal }
        return max(proposed, 0)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// The tab that the popover shows.
@MainActor
@Observable
private final class SidebarTabPreviewModel {
    var tab: TerminalTab?
}

/// The content of the preview: the tab's panes as the switcher's card shows
/// them, at the tab's own aspect. They fill the whole popover: the
/// background of each pane and the gaps between the panes go on to its
/// outline. The pictures stay `padding` in from the safe area (Ethan, issue
/// 1045: the edge was cut off), so the round corners and the arrow cut no
/// text and no edge of a picture. The padding is safe area
/// (`safeAreaPadding`), so the pane backgrounds fill it. The separator color
/// fills the gaps.
private struct SidebarTabPreviewContent: View {
    let model: SidebarTabPreviewModel
    @Environment(AppState.self)
    private var appState

    /// The space between the pictures and the safe area of the popover.
    static let padding: CGFloat = 8

    var body: some View {
        if let tab = model.tab {
            let aspect = max(
                PaneMosaic.aspect(of: tab.splitRoot, previews: appState.panePreviews)
                    ?? appState.paneContainerAspect ?? PaneMosaic.fallbackAspect,
                0.2
            )
            let width = min(SidebarTabPreview.maxPreviewWidth, SidebarTabPreview.maxPreviewHeight * aspect)
            SidebarTabPreviewFrame(size: CGSize(width: width, height: width / aspect)) {
                PaneMosaic(node: tab.splitRoot, fillsSafeArea: true)
            }
            .safeAreaPadding(Self.padding)
            .background(Color(nsColor: .separatorColor))
            // The row already has the tab's title.
            .accessibilityHidden(true)
        }
    }
}
