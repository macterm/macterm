import Foundation
import IOSurface

/// The Recent Tab cycle (Ctrl+Tab) and the tab switcher's live previews
/// (#344). It holds the order that a cycle walks and the cards' pictures. It
/// holds no tab and changes no model: `AppState` asks it which tab a gesture
/// picked and selects that tab itself, so the cycle survives the model
/// cut-over unchanged.
@MainActor @Observable
final class TabCycler {
    /// The tab IDs the current cycle walks, most-recent-first. Empty when no
    /// cycle is in flight.
    private(set) var order: [UUID] = []
    /// Where in `order` the gesture currently sits.
    private(set) var index = 0

    var isCycling: Bool { !order.isEmpty }

    /// The tab the gesture currently points at.
    var selectedTabID: UUID? { order.indices.contains(index) ? order[index] : nil }

    /// Last sampled preview per pane, keyed by pane ID — what the tab
    /// switcher renders.
    ///
    /// Filled only while a cycle is showing the switcher, or the sidebar
    /// shows a tab's preview (`beginTabPreview`): `beginLivePreviews`
    /// wakes the renderer of every offered pane (an off-screen renderer is
    /// parked and holds no frame, see `PanePreview`) and re-samples them all
    /// on a timer until the cycle commits, so a card pictures its tab as it
    /// is now. The entries outlive the gesture on purpose — the next one opens
    /// on each tab's last frame for the tick or two the woken renderers need,
    /// instead of on a bare fill — and `store` never lets a frameless sample
    /// erase a frame, so a card can only ever go from nothing to a picture.
    private(set) var panePreviews: [UUID: PanePreview] = [:]

    /// The hover card's picture of each pane at a window opacity
    /// (`PanePreviewCapture.translucentImage`), made again only for a new
    /// stored image or another opacity.
    @ObservationIgnored private var translucentPictures: [UUID: TranslucentPicture] = [:]

    /// One picture of `translucentPictures`: `image` was made from `source`
    /// at `opacity`.
    private struct TranslucentPicture {
        let source: NSImage
        let opacity: CGFloat
        let image: NSImage?
    }

    /// Aspect ratio of the region a tab's panes fill on screen, so the
    /// switcher's cards can be shaped like the thing they picture rather than
    /// cropping it. Measured from whichever tab is visible; every tab fills
    /// the same container, so one value shapes the strip.
    private(set) var paneContainerAspect: CGFloat?

    /// The panes whose renderers a cycle in flight is keeping awake
    /// (`PaneContent.rendersForPreview`), and the timer re-sampling
    /// them. Remembered as panes, not looked up from the cycle order: a tab
    /// that closes mid-gesture must still get its override cleared. Both are
    /// empty whenever no cycle shows the switcher and no sidebar preview
    /// shows.
    @ObservationIgnored
    private var livePreviewPanes: [Pane] = []
    @ObservationIgnored
    private var livePreviewTimer: Timer?
    /// Called after each sample, for the sidebar preview.
    @ObservationIgnored var onLiveSample: (() -> Void)?
    /// Sampling cadence while the switcher is up. Fast enough to read as the
    /// terminal moving; the copy per pane is a downsample of one frame.
    static let livePreviewInterval: TimeInterval = 0.2
    /// The first sample after the wake of the sidebar preview's panes. A
    /// woken renderer draws at once, and a tab with no picture waits for that
    /// frame.
    static let firstTabPreviewSample: TimeInterval = 0.05
    /// Whether a cycle or a sidebar preview is re-sampling its panes.
    var isLivePreviewing: Bool { livePreviewTimer != nil }

    /// Wakes (true) or parks (false) what draws a pane's picture
    /// (`PaneContent.rendersForPreview`). A seam, so a test counts the calls
    /// without a surface.
    @ObservationIgnored
    var setRendersForPreview: (Pane, Bool) -> Void = { pane, on in
        // Make no surface for a pane that has none, such as a pane that
        // closed during the cycle.
        guard SurfaceRegistry.shared.contentView(of: pane) != nil else { return }
        SurfaceRegistry.shared.preferredSurface(of: pane).content.rendersForPreview = on
    }

    /// The tab that the sidebar preview shows (`SidebarTabPreview`, issue
    /// 0972), nil while none shows. It uses the same live sampling as a
    /// cycle, and a cycle ends it.
    private(set) var previewedTabID: UUID?

    /// Start a cycle over `recency` (the project's tabs, most recent first)
    /// unless one is in flight. The limit bounds the cycle whether or not the
    /// switcher shows it: the cards and the keyboard walk one list, so a limit
    /// that only applied with the overlay on would make a tab's reachability
    /// depend on a display preference.
    func startIfNeeded(recency: [UUID], tabs: [TerminalTab], livePaneIDs: () -> Set<UUID>) {
        guard order.isEmpty else { return }
        endTabPreview()
        let candidateLimit = Preferences.shared.recentTabCandidates
        order = candidateLimit == Preferences.unlimitedRecentTabCandidates
            ? recency
            : Array(recency.prefix(candidateLimit))
        index = 0
        preparePreviews(tabs: tabs, livePaneIDs: livePaneIDs)
    }

    /// Move the gesture to the next tab. False when there is nothing to move
    /// to (a cycle of one tab).
    func advance() -> Bool {
        guard order.count > 1 else { return false }
        index = (index + 1) % order.count
        return true
    }

    /// Point the in-flight cycle at `index` without committing — what hovering
    /// a card in the switcher does. Out-of-range indices are ignored, since a
    /// tab can close under the pointer mid-gesture.
    func focus(at index: Int) {
        guard order.indices.contains(index) else { return }
        self.index = index
    }

    /// End the cycle and return the tab it picked, nil when none was in
    /// flight. Every way a cycle ends goes through here, so no renderer is
    /// left awake.
    func finish() -> UUID? {
        endLivePreviews()
        let selected = selectedTabID
        order = []
        index = 0
        return selected
    }

    /// Ready the cards for the tabs a cycle is about to walk: shape them
    /// from the visible tab (the only one with a measurable on-screen region),
    /// forget panes that have closed, and start sampling. Skipped entirely
    /// when the overlay is off, so the default cycling path costs nothing.
    private func preparePreviews(tabs: [TerminalTab], livePaneIDs: () -> Set<UUID>) {
        guard Preferences.shared.showTabSwitcherOverlay else { return }
        if let tab = order.first.flatMap({ id in tabs.first { $0.id == id } }), let aspect = PanePreviewCapture.containerAspect(of: tab) {
            paneContainerAspect = aspect
        }
        // Drop previews of panes that have closed. Checked across every
        // project, not just this one — a cached preview belongs to a pane,
        // and a pane in another project is still alive.
        let live = livePaneIDs()
        panePreviews = panePreviews.filter { live.contains($0.key) }
        beginLivePreviews(tabs: tabs)
    }

    /// Keep the cards current for as long as the gesture lasts: wake the
    /// renderer of every pane the cycle offers and sample them all, now and
    /// then on a timer. An off-screen pane's renderer is parked
    /// (`syncOcclusion`) and holds no frame, so without the wake-up there
    /// would be nothing to sample; waking it makes libghostty rebuild and draw
    /// at once, and the pty has kept the screen current all along. Every pane
    /// is woken, the visible tab's included — it is on screen anyway, and one
    /// rule beats tracking which tab that is. The immediate sample is for the
    /// visible tab, whose frame exists right now; the woken renderers draw
    /// asynchronously and are picked up by the first tick, under the overlay's
    /// fade-in. Undone by `endLivePreviews`.
    private func beginLivePreviews(tabs: [TerminalTab]) {
        let cycleTabs = order.compactMap { id in tabs.first { $0.id == id } }
        beginLivePreviews(panes: cycleTabs.flatMap { $0.splitRoot.allPanes() })
    }

    /// Wake `panes` and sample them, now and on the timer, which fires for
    /// the first time after `firstSample`.
    private func beginLivePreviews(panes: [Pane], firstSample: TimeInterval = livePreviewInterval) {
        endLivePreviews()
        livePreviewPanes = panes
        for pane in livePreviewPanes {
            setRendersForPreview(pane, true)
        }
        let timer = Timer(
            fire: Date(timeIntervalSinceNow: firstSample),
            interval: Self.livePreviewInterval,
            repeats: true
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureLivePreviews() }
        }
        RunLoop.main.add(timer, forMode: .common)
        livePreviewTimer = timer
        // After the timer: the caller of the sample can end the previews.
        captureLivePreviews()
    }

    /// One sampling tick. Each pane's last preview is handed back in so a
    /// pane whose renderer drew nothing since is returned as is — the copy
    /// is the cost here, and only the panes that are actually moving pay it.
    private func captureLivePreviews() {
        for pane in livePreviewPanes {
            // No fill: the switcher draws the background under the picture,
            // and the hover card draws it at the window opacity.
            store(PanePreviewCapture.capture(pane, reusing: panePreviews[pane.id], fillsBackground: false), for: pane.id)
        }
        onLiveSample?()
    }

    /// Park the renderers `beginLivePreviews` woke and stop sampling.
    private func endLivePreviews() {
        livePreviewTimer?.invalidate()
        livePreviewTimer = nil
        for pane in livePreviewPanes {
            setRendersForPreview(pane, false)
        }
        livePreviewPanes = []
    }

    /// Keep `aspect` as the aspect of the pane area, measured on the tab
    /// that a window shows. Nil keeps the last one.
    func notePaneContainerAspect(_ aspect: CGFloat?) {
        if let aspect { paneContainerAspect = aspect }
    }

    /// Show `tab` in the sidebar preview: wake its panes and sample them
    /// as a cycle does. Nothing while a cycle is in flight, because the
    /// cycle owns the woken panes then. `aspect` shapes the preview, as the
    /// visible tab shapes the cards.
    func beginTabPreview(_ tab: TerminalTab, aspect: CGFloat?) {
        guard !isCycling else { return }
        notePaneContainerAspect(aspect)
        previewedTabID = tab.id
        let panes = tab.splitRoot.allPanes()
        beginLivePreviews(panes: panes, firstSample: Self.firstTabPreviewSample)
    }

    /// Whether each pane of `tab` has a picture on the background that the
    /// pane has now. A picture from before a change of the theme does not
    /// count.
    func hasPictures(of tab: TerminalTab) -> Bool {
        tab.splitRoot.allPanes().allSatisfy { pane in
            guard let preview = panePreviews[pane.id], preview.image != nil else { return false }
            return preview.background == PanePreviewCapture.background(of: SurfaceRegistry.shared.preferredSurface(of: pane))
        }
    }

    /// Drop the previews of `panes`, which left the model. True when the
    /// sidebar preview shows one of them, so that its owner ends it.
    func forgetPreviews(of panes: [Pane]) -> Bool {
        let ids = Set(panes.map(\.id))
        for id in ids {
            panePreviews[id] = nil
            translucentPictures[id] = nil
        }
        return previewedTabID != nil && livePreviewPanes.contains { ids.contains($0.id) }
    }

    /// End the sidebar preview: park the panes that it woke. Every way a
    /// preview ends goes through here.
    func endTabPreview() {
        guard previewedTabID != nil else { return }
        previewedTabID = nil
        endLivePreviews()
    }

    /// The hover card's picture of a pane at the window `opacity`, or nil when
    /// the card draws the stored image on its background
    /// (`PanePreviewCapture.translucentImage`).
    func translucentPicture(of paneID: UUID, opacity: CGFloat) -> NSImage? {
        guard let preview = panePreviews[paneID], let source = preview.image else { return nil }
        if let cached = translucentPictures[paneID], cached.source === source, cached.opacity == opacity {
            return cached.image
        }
        let image = PanePreviewCapture.translucentImage(of: preview, opacity: opacity)
        translucentPictures[paneID] = TranslucentPicture(source: source, opacity: opacity, image: image)
        return image
    }

    /// Keep the best preview we have: a sample that came back frameless must
    /// not erase a frame already collected, so a pane whose woken renderer has
    /// not drawn yet keeps showing its last picture rather than blanking.
    /// Not private, for tests.
    func store(_ preview: PanePreview, for paneID: UUID) {
        let last = panePreviews[paneID]
        if preview.image == nil, last?.image != nil { return }
        // A write draws the cards again, so none for a pane at rest.
        if let last, last.image === preview.image, last.background == preview.background { return }
        panePreviews[paneID] = preview
    }
}
