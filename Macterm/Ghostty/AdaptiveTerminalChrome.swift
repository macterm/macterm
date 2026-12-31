import AppKit
import IOSurface

/// Tracks a bounded set of follow-up samples for lifecycle and terminal events.
struct AdaptiveTerminalSamplingBurst {
    private(set) var retriesRemaining = 0

    mutating func request(retries: Int) {
        retriesRemaining = max(retriesRemaining, max(0, retries))
    }

    mutating func consumeRetry() -> Bool {
        guard retriesRemaining > 0 else { return false }
        retriesRemaining -= 1
        return true
    }

    mutating func cancel() {
        retriesRemaining = 0
    }
}

/// Samples every visible pane in the active terminal window and publishes its
/// temporary terminal-app background. A single pane may tint the whole window;
/// split panes are always isolated to their own bounds. Sampling is event-driven
/// by output, render, and focus changes, with bounded retries for frames that
/// arrive shortly after those events; there is no idle polling.
@MainActor
final class AdaptiveTerminalChrome {
    static let shared = AdaptiveTerminalChrome()

    private var stabilizers: [UUID: AdaptiveTerminalBackgroundStabilizer] = [:]
    /// When each pane last emitted a pty output heartbeat, which is what makes
    /// a frame attributable to the program rather than to a viewer repaint.
    private var lastOutputAt: [UUID: Date] = [:]
    /// The panes whose sampled color is from before a change of the color
    /// space, with the stamp of the last frame that they showed before it
    /// (`colorSpaceDidChange`). A pane leaves when it confirms a new state.
    private var restyledPanes: [UUID: Int] = [:]
    private var sampleTimer: Timer?
    private var retryTimer: Timer?
    private var samplingBurst = AdaptiveTerminalSamplingBurst()
    /// The window the paint regions were last published to, so a window that
    /// stops carrying painted panes gets its tint back.
    private weak var lastPaintRegionWindow: NSWindow?
    /// What the last sample decided for a window.
    private final class TintState {
        /// The claims on the tint, by pane, in the coordinates of the window.
        var claims: [UUID: TerminalPaintRegion] = [:]
        /// The `fillAlpha(for:)` of the sample. A close can leave a lone pane,
        /// which has its fill until the next sample gives its color to the
        /// window.
        var fillAlpha: CGFloat?
        /// The opacity of the tint at the sample (`tintAlpha(of:)`).
        var tintAlpha: CGFloat = 1
    }

    /// By window: one at the back keeps its colors, so it keeps its claims.
    private let tintStates = NSMapTable<NSWindow, TintState>.weakToStrongObjects()
    /// The panes that fade in after a zoom. They claim no tint until the
    /// animation ends (`layoutVisibilityDidChange`).
    private var revealingPanes: [UUID: Date] = [:]

    private init() {}

    func preferenceDidEnable() {
        requestSamplingBurst(delay: 0, retries: 3)
    }

    /// Property observers do not run while `Preferences` initializes, so a
    /// persisted enabled value needs one explicit lifecycle handoff after the
    /// main window exists.
    func mainWindowDidAppear() {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        preferenceDidEnable()
    }

    func preferenceDidDisable() {
        cancelTimers()
        stabilizers.removeAll()
        lastOutputAt.removeAll()
        restyledPanes.removeAll()
        tintStates.removeAllObjects()
        let windows = Set(GhosttyTerminalNSView.allLiveViews().compactMap(\.window))
        for view in GhosttyTerminalNSView.allLiveViews() {
            clearPresentation(of: view)
        }
        for window in windows {
            WindowAppearance.updateTerminalPaintRegions(in: window, regions: [])
            GhosttyApp.shared.adoptAdaptiveBackgroundColor(nil, for: window)
        }
    }

    /// Focus changes accompany tab switches, where the view may not be
    /// attached to its window yet mid-transition — so this cannot demand
    /// visibility the way render events do. `sampleVisiblePanes` re-derives
    /// the eligible set when the timer fires, one run-loop turn later.
    func focusDidChange(to _: GhosttyTerminalNSView) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        requestSamplingBurst(delay: 0, retries: 2)
    }

    func terminalDidRender(_ view: GhosttyTerminalNSView) {
        guard shouldHandleEvent(from: view) else { return }
        requestSamplingBurst(delay: 0.12, retries: 2)
    }

    /// The renderer action is not emitted by every GhosttyKit build, but the
    /// PTY output heartbeat reliably covers TUI startup and redraws. A short
    /// burst lets Metal publish the finished frame before the final sample.
    func terminalDidOutput(_ view: GhosttyTerminalNSView) {
        // Recorded before the eligibility guard: output is output whether or
        // not the pane is on screen right now, and a pane that outputs just
        // before it becomes visible should still count as freshly written to.
        lastOutputAt[view.paneID] = Date()
        guard shouldHandleEvent(from: view) else { return }
        requestSamplingBurst(delay: 0.12, retries: 2)
    }

    /// OSC 11 is explicit terminal-native evidence and takes effect
    /// immediately, over whatever inference holds (`currentCandidate`);
    /// inferred IOSurface colors retain two-observation stabilization.
    ///
    /// A report is presented, never written into the inference state. It
    /// used to reset the stabilizer to the reported color, which left the
    /// pane's *sampled* color — the presentation's fallback — wherever
    /// inference had last put it. libghostty reports a program's OSC 111
    /// (Helix sends one on quit) as a change *to the configured background*,
    /// which this read as "no candidate" and answered by resetting the
    /// stabilizer to clear: the stale sampled color became the presentation,
    /// and every later observation of the unpainted shell was a no-op against
    /// a stabilizer already clear — a tint hole over bare material that only
    /// a new surface's config reload could repair. Inference keeps running
    /// under a report, so withdrawing it lands on a current color and the
    /// TUI's exit clears the way any other exit does.
    func terminalBackgroundDidChange(_: NSColor, in view: GhosttyTerminalNSView) {
        guard shouldHandleEvent(from: view) else { return }
        refreshPresentation(for: monitoredViews())
        // The repaint that comes with the report moves the paint too, and the
        // hole under a translucently reported color is cut from the sampled
        // geometry.
        requestSamplingBurst(delay: 0.12, retries: 2)
    }

    /// The surface's config changed and its report no longer stands
    /// (`GhosttyTerminalNSView.surfaceConfigDidChange`). The presentation
    /// falls back to the inferred color, which is current — see
    /// `terminalBackgroundDidChange` — and is re-judged against the new
    /// configured background by the samples that follow.
    func terminalBackgroundDidReset(in view: GhosttyTerminalNSView) {
        guard shouldHandleEvent(from: view) else { return }
        refreshPresentation(for: monitoredViews())
        requestSamplingBurst(delay: 0, retries: 2)
    }

    /// The color space of the theme and of programs changed (Settings →
    /// Appearance → Terminal → Display P3 colors). The renderer draws each
    /// pane's paint again in other pixels, with no output from the program,
    /// and the inference gate refuses such a frame for a confirmed color: the
    /// frame kept the old color after the change (UI review 1451). So each
    /// pane with a sampled color forgets it and takes the color of the frames
    /// that it shows after the change, with the usual two observations. Until
    /// then it presents its old color. A reported color keeps its numbers,
    /// which the renderer now reads in the new space.
    func colorSpaceDidChange() {
        let views = GhosttyTerminalNSView.allLiveViews()
        for view in views {
            view.readReportedColor(in: GhosttyApp.shared.programColorSpace)
        }
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        for view in views where view.sampledDominantBackgroundColor != nil {
            restyledPanes[view.paneID] = view.shownFrame
            stabilizers[view.paneID]?.forget()
        }
        refreshPresentation(for: monitoredViews())
        requestSamplingBurst(delay: 0.12, retries: 3)
    }

    /// A preview (the sidebar's hover card, the tab switcher) asks for a
    /// picture of `view`. The chrome samples only the panes that the front
    /// window shows, so a pane of a tab behind keeps a color from before a
    /// change of the color space, and its preview draws that old color
    /// around the new picture (`PanePreviewCapture.background(of:)`, UI
    /// review 1459). The renderer draws for the preview, so the preview's
    /// frames confirm the new color, with the usual two observations, and
    /// the pane presents it. Only such a pane is sampled here.
    func previewWillCapture(_ view: GhosttyTerminalNSView) {
        let id = view.paneID
        guard Preferences.shared.adaptiveTerminalChromeEnabled, restyledPanes[id] != nil else { return }
        _ = sample(view)
        guard restyledPanes[id] == nil else { return }
        let color = currentCandidate(for: view)
        view.presentProgramBackground(color, fill: color.flatMap(Self.paneFill))
    }

    private func scheduleSample(delay: TimeInterval) {
        if let sampleTimer {
            // A tab switch asking for an immediate sample must not wait out a
            // longer render-debounce timer that is already pending.
            guard sampleTimer.fireDate > Date().addingTimeInterval(delay) else { return }
            sampleTimer.invalidate()
            self.sampleTimer = nil
        }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sampleTimer = nil
                self?.sampleVisiblePanes()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        sampleTimer = timer
    }

    private func requestSamplingBurst(delay: TimeInterval, retries: Int) {
        samplingBurst.request(retries: retries)
        scheduleSample(delay: delay)
    }

    private func sampleVisiblePanes() {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        let views = monitoredViews()
        pruneState(keeping: views)
        let shouldContinueBurst = samplingBurst.consumeRetry()
        guard !views.isEmpty else {
            // Clear the window we were last painting. Other windows keep the
            // tint they were sampled with — sampling follows the key window,
            // so a background window having nothing monitorable right now says
            // nothing about what it is showing.
            if let last = lastPaintRegionWindow {
                GhosttyApp.shared.adoptAdaptiveBackgroundColor(nil, for: last)
            }
            updateRetryTimer(isNeeded: shouldContinueBurst)
            return
        }
        defer { lastPaintRegionWindow = views.first?.window }

        let needsVerification = views.map(sample).contains(true)
        refreshPresentation(for: views)
        updateRetryTimer(isNeeded: needsVerification || shouldContinueBurst)
    }

    /// Returns true when this pane has a first, unconfirmed inferred
    /// observation and needs the short verification sample.
    private func sample(_ view: GhosttyTerminalNSView) -> Bool {
        let id = view.paneID
        // A frame from before a change of the color space has the old pixels.
        let restyledAt = restyledPanes[id]
        if let restyledAt, view.shownFrame <= restyledAt { return false }
        // A pane returning from an occluded tab keeps its remembered color, so
        // seed the fresh stabilizer with it: re-observing the same color is a
        // no-op instead of a pending change, while a TUI that exited off-screen
        // still clears through the normal two-observation path. A pane whose
        // color is from before a change of the color space confirms again.
        var stabilizer = stabilizers[id] ?? (restyledAt == nil
            ? AdaptiveTerminalBackgroundStabilizer(seededWith: view.sampledDominantBackgroundColor)
            : .forgotten)

        // A reported (OSC 11) color is presented over whatever this finds
        // (`currentCandidate`) but never stops inference: the sampled color
        // and paint geometry stay current, which is what the presentation
        // falls back to the moment the report is withdrawn, and what cuts the
        // tint under a translucently reported paint.
        var paintedBounds: CGRect?
        let candidate: NSColor? = if let surface = view.layer?.contents as? IOSurface {
            effectiveCandidate(
                AdaptiveTerminalBackgroundDetector.dominantColor(
                    in: surface,
                    // A painted cell lands at the window opacity when the user
                    // runs `background-opacity-cells`, so a fixed near-255 floor
                    // would reject every TUI background such a window ever
                    // draws — the pane keeps its color and the chrome never
                    // learns about it.
                    minimumAlpha: AdaptiveTerminalBackgroundDetector.minimumPaintedAlpha(
                        windowOpacity: Preferences.shared.windowOpacity
                    )
                ).map { match in
                    paintedBounds = match.paintedUnitBounds
                    return match.color(in: RendererFrameColorSpace.of(surface))
                }
            )
        } else {
            nil
        }

        guard AdaptiveTerminalInferenceGate.allowsObservation(
            ofColor: candidate != nil,
            hasViewerOverlay: view.hasViewerOverlay,
            rendersForeignGeometry: view.rendersForeignGeometry,
            hasConfirmedColor: stabilizer.hasConfirmedColor,
            secondsSinceOutput: lastOutputAt[id].map { Date().timeIntervalSince($0) }
        )
        else {
            // Frozen, not cleared: the screen model behind the overlay is
            // unchanged, so the pane keeps exactly what it was presenting. Any
            // half-confirmed observation is kept too — it matches again once
            // the frame is trustworthy. No verification retry is asked for,
            // which is what stops a held selection from driving a 4 Hz timer
            // for as long as the user leaves it up; the render event that
            // accompanies dropping the overlay restarts sampling.
            stabilizers[id] = stabilizer
            return false
        }

        let change = stabilizer.observe(candidate)
        stabilizers[id] = stabilizer
        switch change {
        case .applyColor:
            view.sampledDominantBackgroundColor = candidate
            view.sampledPaintedUnitBounds = paintedBounds
            restyledPanes[id] = nil
        case .clear:
            view.sampledDominantBackgroundColor = nil
            view.sampledPaintedUnitBounds = nil
            restyledPanes[id] = nil
        case nil:
            // A confirmed color that has not changed still moves with the pane:
            // a resize or a redraw shifts where the paint sits even when its
            // color is identical.
            if view.sampledDominantBackgroundColor != nil, paintedBounds != nil {
                view.sampledPaintedUnitBounds = paintedBounds
            }
        }
        return stabilizer.hasPendingObservation
    }

    private func refreshPresentation(for views: [GhosttyTerminalNSView]) {
        let candidates = views.map(currentCandidate)
        let window = views.first?.window
        // The quick terminal is a transient overlay in front of the window
        // that owns the app-wide tint. Its panes still get their own adaptive
        // fills, but the window-level state of the window underneath is frozen
        // while it is up: adopting from the panel would repaint that window in
        // the panel's color (or, for a plain shell, strip its tint), and its
        // paint-region holes have to stay with the tint they were cut from.
        let isOverlayPanel = window is NSPanel
        // An opaquely painted color fills its pane opaquely, including a lone
        // pane: the window-wide tint follows window opacity, so without the
        // fill a translucent seam would remain around the TUI's opaque pixels.
        // A color the TUI itself painted translucently (the user's
        // `background-opacity-cells`) needs no fill — it is already carrying
        // the window opacity, and backing it with a solid slab would make the
        // pane the one opaque thing in a translucent window. A color that no
        // cell carries (OSC 11 alone) gets a fill at the window opacity, unless
        // the pane is alone and gives its color to the whole window.
        let tintsWindow = candidates.count == 1 && !isOverlayPanel
        let fillAlpha = fillAlpha(for: views)
        let presentations = zip(views, candidates).map { view, color in
            presentation(of: view, color: color, fillAlpha: fillAlpha)
        }
        for ((view, color), presentation) in zip(zip(views, candidates), presentations) {
            view.presentProgramBackground(color, fill: presentation.fill)
        }
        // Where a terminal paints its own translucent background, the window's
        // tinted backdrop under it is a second layer of the same color: the
        // pane composites to `1-(1-opacity)²` while the chrome stays at plain
        // `opacity`, which reads as the TUI being far more solid than the app
        // around it. Hand those panes to the backdrop so it cuts its tint
        // under them, refilling the unpainted margin — libghostty's
        // `window-padding` — in the pane's own color, so a split pane's
        // padding matches its TUI rather than framing it in the theme.
        let regions = zip(views, presentations).map { view, presentation in
            presentation.region.map { $0.inWindow(of: view) }
        }
        if let window {
            let state = tintStates.object(forKey: window) ?? TintState()
            state.claims = Dictionary(zip(views, regions).compactMap { view, region in region.map { (view.paneID, $0) } }) { $1 }
            state.fillAlpha = fillAlpha
            state.tintAlpha = Self.tintAlpha(of: window)
            tintStates.setObject(state, forKey: window)
        }
        WindowAppearance.updateTerminalPaintRegions(in: window, regions: regions.compactMap(\.self))
        // A lone pane can lend its color to the whole window. In a split, each
        // color stays pane-local and the configured background owns the chrome.
        // The tint is the pure hue: `WindowAppearance` composites it at the
        // window opacity itself.
        guard !isOverlayPanel else { return }
        GhosttyApp.shared.adoptAdaptiveBackgroundColor(
            tintsWindow ? candidates[0]?.withAlphaComponent(1) : nil,
            for: window
        )
    }

    /// A pane of `window` changed its size or left. The claims on the tint
    /// follow the panes in each step of a zoom, a split, a close or a drag of
    /// a divider, and do not wait for the next sample. At an unzoom, the hole
    /// kept the size of the zoomed pane, and the panes that came back showed
    /// the bare material.
    func panesDidMove(in window: NSWindow?) {
        guard let window, let state = tintStates.object(forKey: window), !state.claims.isEmpty else { return }
        WindowAppearance.setNeedsPaintRegionLayout(in: window)
    }

    /// A pane came to `window`: a tab that shows again, or a tab that comes back
    /// from another window. It has its fill already, and its program can be
    /// silent, so nothing else asks for its claim.
    func paneDidEnter(_ window: NSWindow) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        panesDidMove(in: window)
        // The sample reads only the front window.
        if tintStates.object(forKey: window) != nil { scheduleRefresh(of: window) }
        requestSamplingBurst(delay: 0, retries: 2)
    }

    /// Moves the claims to the places of the panes. The view that has the tint
    /// calls it from its layout, which is after the layout of the panes and
    /// before the frame shows. It only moves the claims that the last sample
    /// made. It makes none, and it presents nothing to the panes.
    func layoutPaintRegions(in window: NSWindow?) {
        guard let window, let state = tintStates.object(forKey: window), !state.claims.isEmpty else { return }
        let regions: [TerminalPaintRegion] = shownViews(in: window).compactMap { view in
            guard let claim = state.claims[view.paneID],
                  let region = presentation(of: view, color: currentCandidate(for: view), fillAlpha: state.fillAlpha).region
            else { return nil }
            let now = region.inWindow(of: view)
            // The fill of a pane has its new size at once. The cells do not:
            // the renderer paints them later.
            return view.sampledPaintedRect == nil ? now : claim.moved(to: now.frame, cellSize: view.cellHeightPoints)
        }
        WindowAppearance.updateTerminalPaintRegions(in: window, regions: regions)
    }

    /// The split layout has other panes or places. A swap moves panes of the
    /// same size, which no resize reports.
    func splitLayoutDidChange() {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        requestSamplingBurst(delay: SplitAnimation.duration, retries: 1)
    }

    /// The tint of `window` got a new style. A new opacity (Settings, full
    /// screen) is also the opacity of the fills, in a window at the back too.
    /// Not in the same call: the style can change in an update of SwiftUI.
    func windowDidRestyle(_ window: NSWindow) {
        guard let state = tintStates.object(forKey: window), state.tintAlpha != Self.tintAlpha(of: window) else { return }
        scheduleRefresh(of: window)
    }

    /// Presents again the colors that the panes of `window` have, with no
    /// sample, also in a window at the back.
    private func scheduleRefresh(of window: NSWindow) {
        DispatchQueue.main.async { [self, weak window] in
            guard let window, Preferences.shared.adaptiveTerminalChromeEnabled else { return }
            let views = shownViews(in: window)
            if !views.isEmpty { refreshPresentation(for: views) }
        }
    }

    /// The panes that `window` shows, also while another window covers it.
    private func shownViews(in window: NSWindow) -> [GhosttyTerminalNSView] {
        GhosttyTerminalNSView.allLiveViews().filter {
            $0.window === window && !$0.isHiddenOrHasHiddenAncestor && !$0.bounds.isEmpty
        }
    }

    /// The opacity of the window tint. An opaque window (full screen) has none
    /// that a fill must match.
    private static func tintAlpha(of window: NSWindow) -> CGFloat {
        window.isOpaque ? 1 : rendererQuantizedAlpha(Preferences.shared.windowOpacity)
    }

    /// The opacity of the fill for a color that no cell carries. Nil for a lone
    /// pane, which gives its color to the window tint. The quick terminal and a
    /// widget do not take a color, so a lone pane there has a fill.
    private func fillAlpha(for views: [GhosttyTerminalNSView]) -> CGFloat? {
        guard let window = views.first?.window, views.count > 1 || window is NSPanel else { return nil }
        return Self.tintAlpha(of: window)
    }

    private func presentation(of view: GhosttyTerminalNSView, color: NSColor?, fillAlpha: CGFloat?) -> Presentation {
        Self.presentation(
            of: color,
            // The scroll view has the size of the pane. The terminal gets it
            // in a later layout pass.
            frame: view.enclosingScrollView.map { view.convert($0.bounds, from: $0) } ?? view.bounds,
            paintedRect: view.sampledPaintedRect,
            hiddenInLayout: view.hiddenInLayout || revealingPanes[view.paneID] != nil,
            fillAlpha: fillAlpha
        )
    }

    /// What a pane and its window draw for the background of its program.
    struct Presentation {
        /// The color that the pane draws behind its terminal.
        var fill: NSColor?
        /// The claim of the pane on the window tint.
        var region: TerminalPaintRegion?
    }

    /// The fill and the region of one pane, decided together, so that each
    /// place has one layer of the color and no more.
    ///
    /// A program can report a translucent color and paint no cell with it
    /// (`printf` with OSC 11). The renderer does not draw the default
    /// background (`background-default-transparent`), so nothing shows the
    /// color. In a split the pane then draws it at `fillAlpha`, and the
    /// window tint goes from under the whole pane. The pane draws it, and not
    /// the refill of `TintCutout`, because a fill moves, fades and changes its
    /// size together with the pane. `fillAlpha` is nil for a lone pane of a window: it
    /// gives its color to the window tint and needs no fill.
    ///
    /// When the program paints its cells, the next sample finds them, the
    /// fill goes and the region leaves the paint bare. Until then the cells
    /// are over the fill, as they are over the window tint in each other pane.
    static func presentation(
        of color: NSColor?,
        frame: CGRect,
        paintedRect: CGRect?,
        hiddenInLayout: Bool,
        fillAlpha: CGFloat?
    ) -> Presentation {
        guard let color else { return Presentation() }
        if paneFill(color) == nil, paintedRect == nil, let fillAlpha {
            return Presentation(
                fill: color.withAlphaComponent(fillAlpha),
                region: paintRegion(color: color, frame: frame, paintedRect: frame, hiddenInLayout: hiddenInLayout)
            )
        }
        return Presentation(
            fill: paneFill(color),
            region: paintRegion(color: color, frame: frame, paintedRect: paintedRect, hiddenInLayout: hiddenInLayout)
        )
    }

    /// The pane-local fill for a detected color, or nil when the terminal
    /// already painted that color at the window opacity and the pane should be
    /// left exactly as the renderer drew it.
    static func paneFill(_ color: NSColor) -> NSColor? {
        color.alphaComponent >= 0.999 ? color : nil
    }

    /// The pane's claim on the window tint (in the pane's coordinates): its
    /// whole frame cut out and refilled in its color, except under its paint.
    /// Nil when it claims none: no detected color, an opaque one (the pane
    /// fill stands in for the tint there), no sampled paint yet — or a pane
    /// the layout is holding invisible behind a zoomed sibling.
    ///
    /// That last case is why this is a rule and not two guards inline. A
    /// zoomed-away pane stays mounted at opacity 0 with its frame, its
    /// remembered color and its sampled paint intact, so unzoom can slide it
    /// back without re-detecting. Every one of those is right to keep; the
    /// hole is not. A hole is only correct while the terminal's own paint is
    /// on top of it, and with the pane invisible the cut showed the bare
    /// material — the desktop through the window — inside whatever pane was
    /// zoomed over it.
    static func paintRegion(
        color: NSColor?,
        frame: CGRect,
        paintedRect: CGRect?,
        hiddenInLayout: Bool
    ) -> TerminalPaintRegion? {
        guard !hiddenInLayout, let color, paneFill(color) == nil, let paintedRect else { return nil }
        // The size of the terminal can be one layout pass behind the pane.
        let painted = paintedRect.intersection(frame)
        return TerminalPaintRegion(
            frame: frame,
            painted: painted.isNull ? CGRect(origin: frame.origin, size: .zero) : painted,
            color: color.withAlphaComponent(1).cgColor
        )
    }

    /// The animated split layout hid this pane behind a zoomed sibling, or
    /// brought it back.
    ///
    /// Hiding republishes at once: the pane fades out over the split
    /// animation, and its hole has to close before the fade lets the material
    /// show through — a fading pane over a restored tint merely reads a shade
    /// more solid on its way out. Revealing waits the animation out instead,
    /// for the mirror-image reason: the pane fades *in*, so a hole cut at the
    /// start of the fade is the same bare-material flash. The wait is
    /// `SplitAnimation.duration` whether or not Reduce Motion skipped the
    /// animation; under Reduce Motion that costs a fully visible pane a
    /// double-tinted third of a second, which is not visible at these
    /// opacities.
    func layoutVisibilityDidChange(_ view: GhosttyTerminalNSView) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        if view.hiddenInLayout {
            // Still in the monitored set — the layout hides it, not the
            // window — so the republish reads the flag off it and drops the
            // hole.
            guard shouldHandleEvent(from: view) else { return }
            refreshPresentation(for: monitoredViews())
        } else {
            // A sample or a resize during the animation also makes no claim.
            // A second reveal during it starts the wait again.
            let id = view.paneID
            let start = Date()
            revealingPanes[id] = start
            DispatchQueue.main.asyncAfter(deadline: .now() + SplitAnimation.duration) { [self] in
                guard revealingPanes[id] == start else { return }
                revealingPanes[id] = nil
                requestSamplingBurst(delay: 0, retries: 2)
            }
        }
    }

    /// The background color of the program in `view`, with no transparency.
    /// Nil when it has none of its own, and with the setting off. A pane keeps
    /// it while no window shows it, so a card draws the pane on its own color
    /// (`PanePreviewCapture.background(of:)`).
    func programBackground(of view: GhosttyTerminalNSView) -> NSColor? {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return nil }
        return currentCandidate(for: view)?.withAlphaComponent(1)
    }

    private func currentCandidate(for view: GhosttyTerminalNSView) -> NSColor? {
        reportedCandidate(for: view) ?? effectiveCandidate(view.sampledDominantBackgroundColor)
    }

    /// The pane's OSC 11 report as a candidate, carrying the alpha the
    /// renderer paints it at. libghostty hands the report over as an RGB
    /// triple — the color the program asked for — and it used to be taken as
    /// opaque, which under the user's `background-opacity-cells` is wrong: the
    /// cells carrying that color are painted at the window opacity, and an
    /// opaque candidate answered them with an opaque pane fill and no tint
    /// hole, the one solid slab in a translucent window. Helix 25.07 reports
    /// its theme's background on `:theme`, which is where it showed.
    private func reportedCandidate(for view: GhosttyTerminalNSView) -> NSColor? {
        guard let reported = view.reportedBackgroundColor else { return nil }
        let alpha = Self.reportedPaintAlpha(
            backgroundOpacityCells: GhosttyApp.shared.backgroundOpacityCells,
            windowOpacity: Preferences.shared.windowOpacity
        )
        return effectiveCandidate(reported.withAlphaComponent(alpha))
    }

    /// The alpha a terminal paints a reported background at — the rule the
    /// renderer applies to every explicitly colored cell
    /// (`renderer/generic.zig`): the window opacity under
    /// `background-opacity-cells`, opaque otherwise. Macterm forces
    /// `background-opacity` to the window opacity, so the two agree.
    static func reportedPaintAlpha(backgroundOpacityCells: Bool, windowOpacity: Double) -> CGFloat {
        backgroundOpacityCells ? CGFloat(max(0, min(1, windowOpacity))) : 1
    }

    private func updateRetryTimer(isNeeded: Bool) {
        guard isNeeded else {
            retryTimer?.invalidate()
            retryTimer = nil
            return
        }
        scheduleRetry()
    }

    private func scheduleRetry() {
        guard retryTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.retryTimer = nil
                self?.sampleVisiblePanes()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        retryTimer = timer
    }

    private func monitoredViews() -> [GhosttyTerminalNSView] {
        let eligible = GhosttyTerminalNSView.allLiveViews().filter(isVisible)
        guard let window = preferredWindow(from: eligible) else { return [] }
        return eligible.filter { $0.window === window }
    }

    private func preferredWindow(from views: [GhosttyTerminalNSView]) -> NSWindow? {
        if let key = NSApp.keyWindow, views.contains(where: { $0.window === key }) {
            return key
        }
        if let main = NSApp.mainWindow, views.contains(where: { $0.window === main }) {
            return main
        }
        return views.first(where: { !($0.window is NSPanel) })?.window ?? views.first?.window
    }

    private func shouldHandleEvent(from view: GhosttyTerminalNSView) -> Bool {
        guard Preferences.shared.adaptiveTerminalChromeEnabled, isVisible(view) else { return false }
        return monitoredViews().contains { $0 === view }
    }

    private func isVisible(_ view: GhosttyTerminalNSView) -> Bool {
        guard let window = view.window,
              window.occlusionState.contains(.visible),
              !view.isHiddenOrHasHiddenAncestor,
              view.bounds.width > 0,
              view.bounds.height > 0
        else { return false }
        return true
    }

    private func effectiveCandidate(_ color: NSColor?) -> NSColor? {
        Self.effectiveCandidate(color, configuredBackground: GhosttyApp.shared.backgroundColor)
    }

    static func effectiveCandidate(
        _ color: NSColor?,
        configuredBackground: NSColor,
        minimumDistance: CGFloat = 0.04
    ) -> NSColor? {
        guard let color else { return nil }
        return color.distance(to: configuredBackground) >= minimumDistance ? color : nil
    }

    /// Drops only the stabilizers of panes that left the monitored set. Their
    /// remembered colors and pane fills survive occlusion on purpose: a
    /// revisited tab presents its TUI background immediately instead of
    /// flashing the configured theme while detection restarts from zero.
    private func pruneState(keeping views: [GhosttyTerminalNSView]) {
        let active = Set(views.map(\.paneID))
        stabilizers = stabilizers.filter { active.contains($0.key) }
        lastOutputAt = lastOutputAt.filter { active.contains($0.key) }
    }

    private func clearPresentation(of view: GhosttyTerminalNSView) {
        view.sampledDominantBackgroundColor = nil
        view.sampledPaintedUnitBounds = nil
        view.presentProgramBackground(nil, fill: nil)
    }

    private func cancelTimers() {
        sampleTimer?.invalidate()
        sampleTimer = nil
        retryTimer?.invalidate()
        retryTimer = nil
        samplingBurst.cancel()
    }
}
