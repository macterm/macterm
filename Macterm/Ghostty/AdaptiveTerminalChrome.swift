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

/// Publishes the temporary terminal-app background of the panes in each window.
/// A single pane may tint the whole window; split panes are always isolated to
/// their own bounds.
///
/// The color has two sources. A color that a program reports needs no frame, so
/// each pane presents it at once, also one that no one sees: in a covered or
/// minimized window, or in a tab behind. An inferred color comes from a drawn
/// frame, and the renderer of a covered window sleeps. So the chrome samples
/// each window that is on the screen, the front one or not, and samples a
/// window again when it comes back to the screen (`windowDidShow`).
///
/// Sampling is event-driven by output, render, and focus changes, with bounded
/// retries for frames that arrive shortly after those events, and each window
/// has its own (`WindowSampler`); there is no idle polling.
@MainActor
final class AdaptiveTerminalChrome {
    static let shared = AdaptiveTerminalChrome()

    private var stabilizers: [UUID: AdaptiveTerminalBackgroundStabilizer] = [:]
    /// When each pane last emitted a pty output heartbeat, which is what makes
    /// a frame attributable to the program rather than to a viewer repaint.
    private var lastOutputAt: [UUID: Date] = [:]
    /// The panes whose sampled color can be old, with the stamp of the last
    /// frame that they showed before that: the color space changed
    /// (`colorSpaceDidChange`), or the program wrote while no one saw the pane
    /// (`terminalDidOutput`). A pane leaves when it confirms a new state.
    private var stalePanes: [UUID: Int] = [:]

    /// The samples that one window waits for.
    @MainActor
    private final class WindowSampler {
        var sampleTimer: Timer?
        var retryTimer: Timer?
        var burst = AdaptiveTerminalSamplingBurst()

        func cancel() {
            sampleTimer?.invalidate()
            sampleTimer = nil
            retryTimer?.invalidate()
            retryTimer = nil
            burst.cancel()
        }
    }

    /// The samplers of the windows, by the identity of the window. A pane can
    /// leave its window while that window is freed (a removed widget), and a new
    /// weak reference to the window then ends the app. So `paneDidLeave` and all
    /// that it calls make no reference that outlives the call. A timer finds its
    /// window again (`samplePanes(ofWindow:)`).
    private var samplers: [ObjectIdentifier: WindowSampler] = [:]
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
        for window in shownWindows() {
            requestSamplingBurst(in: window, delay: 0, retries: 3)
        }
    }

    /// Property observers do not run while `Preferences` initializes, so a
    /// persisted enabled value needs one explicit lifecycle handoff after the
    /// main window exists.
    func mainWindowDidAppear() {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        preferenceDidEnable()
    }

    func preferenceDidDisable() {
        cancelSamples()
        stabilizers.removeAll()
        lastOutputAt.removeAll()
        stalePanes.removeAll()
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
    /// attached to its window yet mid-transition. Then `paneDidEnter` asks for
    /// the sample.
    func focusDidChange(to view: GhosttyTerminalNSView) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled, let window = view.window else { return }
        requestSamplingBurst(in: window, delay: 0, retries: 2)
    }

    /// `window` came back to the screen: nothing covers all of it any more, or
    /// it is no longer minimized. Its renderers slept, so its sampled colors can
    /// be old.
    func windowDidShow(_ window: NSWindow) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        requestSamplingBurst(in: window, delay: 0, retries: 3)
    }

    func terminalDidRender(_ view: GhosttyTerminalNSView) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled, isOnScreen(view), let window = view.window else { return }
        requestSamplingBurst(in: window, delay: 0.12, retries: 2)
    }

    /// A frame of a pane with sampled paint came to the screen. A program that
    /// painted at the window opacity has a hole in the tint under its paint.
    /// When it ends, the shell paints nothing there, and the hole showed the
    /// bare material until two samples confirmed that: near white in a light
    /// look. So the hole closes with the first frame that lost paint, in the
    /// same transaction as the frame, and the pane keeps the color until the
    /// samples decide. This guesses no color. If the paint comes back, the
    /// hole does too.
    func frameDidShow(in view: GhosttyTerminalNSView) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled, view.frameIsWhole, isShown(view),
              let window = view.window,
              let bounds = view.sampledPaintedUnitBounds,
              let color = currentCandidate(for: view), Self.paneFill(color) == nil,
              let share = Self.paintedShare(of: view, in: bounds)
        else { return }
        let isGone = share < view.sampledPaintedShare * Self.minimumKeptPaint
        guard isGone != view.paintIsGone else { return }
        view.paintIsGone = isGone
        refreshPresentation(for: shownViews(in: window))
        if isGone { requestSamplingBurst(in: window, delay: 0.12, retries: 2) }
    }

    /// The paint is gone when a frame has less than this part of the paint of
    /// the last sample. A fixed limit is not enough: the shell can have much
    /// paint of its own (a diff in color), and the bare material then showed
    /// around it. The refill is a second layer under the paint that stays, which
    /// is less visible.
    private static let minimumKeptPaint = 0.9

    /// The share of `bounds` that the frame on the layer of `view` paints.
    static func paintedShare(of view: GhosttyTerminalNSView, in bounds: CGRect) -> Double? {
        (view.layer?.contents as? IOSurface).flatMap {
            AdaptiveTerminalBackgroundDetector.paintedShare(of: $0, in: bounds, minimumAlpha: minimumPaintedAlpha)
        }
    }

    private static var minimumPaintedAlpha: UInt8 {
        AdaptiveTerminalBackgroundDetector.minimumPaintedAlpha(windowOpacity: Preferences.shared.windowOpacity)
    }

    /// The renderer action is not emitted by every GhosttyKit build, but the
    /// PTY output heartbeat reliably covers TUI startup and redraws. A short
    /// burst lets Metal publish the finished frame before the final sample.
    func terminalDidOutput(_ view: GhosttyTerminalNSView) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        lastOutputAt[view.paneID] = Date()
        guard isOnScreen(view), let window = view.window else {
            // The program can paint another color now, and no frame shows it.
            // When the pane shows again, the output is too old to prove that a
            // new color is the program's (`AdaptiveTerminalInferenceGate`), so
            // the pane then takes the color of its new frames.
            if view.sampledDominantBackgroundColor != nil { markStale(view) }
            return
        }
        requestSamplingBurst(in: window, delay: 0.12, retries: 2)
    }

    /// The pane keeps its sampled color until frames after this one confirm a
    /// color or a clear, with the usual two observations.
    private func markStale(_ view: GhosttyTerminalNSView) {
        stalePanes[view.paneID] = view.shownFrame
        stabilizers[view.paneID]?.forget()
    }

    /// OSC 11 is explicit terminal-native evidence and takes effect
    /// immediately, over whatever inference holds (`currentCandidate`);
    /// inferred IOSurface colors retain two-observation stabilization.
    ///
    /// A report is presented, never written into the inference state.
    /// Inference keeps running under a report, so a reset
    /// (`terminalBackgroundDidReset`) lands on a current color, and the
    /// TUI's exit clears the way any other exit does.
    func terminalBackgroundDidChange(_: NSColor, in view: GhosttyTerminalNSView) {
        presentReport(of: view)
        // The repaint that comes with the report moves the paint too, and the
        // hole under a translucently reported color is cut from the sampled
        // geometry.
        requestSamplingBurst(after: view, delay: 0.12)
    }

    /// A program reset the background, so the pane has no report
    /// (`GhosttyTerminalNSView.surfaceDidResetBackgroundColor`). The
    /// presentation falls back to the inferred color, which is current — see
    /// `terminalBackgroundDidChange` — and the samples that follow confirm it.
    ///
    /// No sample follows in a pane that no one sees. A program that reports its
    /// color also paints with it, so there a sampled color that matches the
    /// report `withdrawn`, or that can be old, goes with the report. If the
    /// program still paints, the frames that show later give the color back.
    func terminalBackgroundDidReset(withdrawn: NSColor?, in view: GhosttyTerminalNSView) {
        if !isOnScreen(view), let withdrawn, let sampled = view.sampledDominantBackgroundColor,
           stalePanes[view.paneID] != nil || sampled.distance(to: withdrawn) < Self.sameColorDistance
        {
            view.sampledDominantBackgroundColor = nil
            view.sampledPaintedUnitBounds = nil
            // The last frame of a pane behind a zoomed one still has the paint.
            markStale(view)
        }
        presentReport(of: view)
        requestSamplingBurst(after: view, delay: 0)
    }

    /// Presents the reported color of `view`, or its absence, in each host, also
    /// one that no one sees. It needs no frame.
    private func presentReport(of view: GhosttyTerminalNSView) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        if let window = view.window, isShown(view) {
            refreshPresentation(for: shownViews(in: window))
        } else {
            presentAlone(view)
        }
    }

    private func requestSamplingBurst(after view: GhosttyTerminalNSView, delay: TimeInterval) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled, isOnScreen(view), let window = view.window else { return }
        requestSamplingBurst(in: window, delay: delay, retries: 2)
    }

    /// Presents the color of one pane, for its previews: a pane that no window
    /// shows (a tab behind), or one that a preview sampled. The window that shows
    /// it later decides about the fill of a translucent color and about the tint
    /// (`paneDidEnter`).
    private func presentAlone(_ view: GhosttyTerminalNSView) {
        let color = currentCandidate(for: view)
        view.presentProgramBackground(color, fill: color.flatMap(Self.paneFill))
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
            markStale(view)
        }
        for window in shownWindows() {
            refreshPresentation(for: shownViews(in: window))
            requestSamplingBurst(in: window, delay: 0.12, retries: 3)
        }
        for view in views where !isShown(view) {
            presentAlone(view)
        }
    }

    /// A preview (the sidebar's hover card, the tab switcher) asks for a
    /// picture of `view`. The chrome samples only the panes that a window on
    /// the screen shows, so a pane of a tab behind keeps a color that can be
    /// old (`stalePanes`), and its preview draws that old color
    /// around the new picture (`PanePreviewCapture.background(of:)`, UI
    /// review 1459). The renderer draws for the preview, so the preview's
    /// frames confirm the new color, with the usual two observations, and
    /// the pane presents it. Only such a pane is sampled here.
    func previewWillCapture(_ view: GhosttyTerminalNSView) {
        let id = view.paneID
        guard Preferences.shared.adaptiveTerminalChromeEnabled, stalePanes[id] != nil else { return }
        _ = sample(view)
        guard stalePanes[id] == nil else { return }
        presentAlone(view)
    }

    private func scheduleSample(of window: NSWindow, delay: TimeInterval) {
        let sampler = sampler(of: window)
        if let pending = sampler.sampleTimer {
            // A tab switch asking for an immediate sample must not wait out a
            // longer render-debounce timer that is already pending.
            guard pending.fireDate > Date().addingTimeInterval(delay) else { return }
            pending.invalidate()
        }
        let id = ObjectIdentifier(window)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self, weak sampler] _ in
            MainActor.assumeIsolated {
                sampler?.sampleTimer = nil
                self?.samplePanes(ofWindow: id)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        sampler.sampleTimer = timer
    }

    private func sampler(of window: NSWindow) -> WindowSampler {
        if let sampler = samplers[ObjectIdentifier(window)] { return sampler }
        let sampler = WindowSampler()
        samplers[ObjectIdentifier(window)] = sampler
        return sampler
    }

    private func requestSamplingBurst(in window: NSWindow, delay: TimeInterval, retries: Int) {
        guard !(window is SurfaceIncubatorWindow) else { return }
        sampler(of: window).burst.request(retries: retries)
        scheduleSample(of: window, delay: delay)
    }

    /// Samples the window of a timer, or forgets it when it is closed.
    private func samplePanes(ofWindow id: ObjectIdentifier) {
        guard let window = NSApp.windows.first(where: { ObjectIdentifier($0) == id }) else {
            samplers.removeValue(forKey: id)?.cancel()
            return
        }
        samplePanes(of: window)
    }

    private func samplePanes(of window: NSWindow) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        let views = shownViews(in: window)
        guard !views.isEmpty else {
            // The window shows no terminal any more, so no pane has a color for
            // its tint or a hole in it. A pane that comes asks again
            // (`paneDidEnter`).
            samplers.removeValue(forKey: ObjectIdentifier(window))?.cancel()
            tintStates.removeObject(forKey: window)
            WindowAppearance.updateTerminalPaintRegions(in: window, regions: [])
            GhosttyApp.shared.adoptAdaptiveBackgroundColor(nil, for: window)
            return
        }
        // No frame comes while the window is covered. `windowDidShow` asks
        // again.
        guard window.occlusionState.contains(.visible) else {
            samplers[ObjectIdentifier(window)]?.cancel()
            // The window was covered before a sample saw the last output.
            for view in views where view.sampledDominantBackgroundColor != nil {
                guard let output = lastOutputAt[view.paneID],
                      Date().timeIntervalSince(output) <= AdaptiveTerminalInferenceGate.outputRecencyWindow
                else { continue }
                markStale(view)
            }
            refreshPresentation(for: views)
            return
        }
        pruneState()
        let shouldContinueBurst = sampler(of: window).burst.consumeRetry()

        let needsVerification = views.map(sample).contains(true)
        refreshPresentation(for: views)
        updateRetryTimer(of: window, isNeeded: needsVerification || shouldContinueBurst)
    }

    /// Returns true when this pane has a first, unconfirmed inferred
    /// observation and needs the short verification sample.
    private func sample(_ view: GhosttyTerminalNSView) -> Bool {
        let id = view.paneID
        // A frame from before the change has the old pixels, and so does a frame
        // that a sleeping renderer drew.
        let staleSince = stalePanes[id]
        if let staleSince, view.shownFrame <= staleSince || !view.frameIsWhole { return false }
        // A pane returning from an occluded tab keeps its remembered color, so
        // seed the fresh stabilizer with it: re-observing the same color is a
        // no-op instead of a pending change, while a TUI that exited off-screen
        // still clears through the normal two-observation path. A pane whose
        // color can be old confirms again.
        var stabilizer = stabilizers[id] ?? (staleSince == nil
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
                    minimumAlpha: Self.minimumPaintedAlpha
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
            stalePanes[id] = nil
        case .clear:
            view.sampledDominantBackgroundColor = nil
            view.sampledPaintedUnitBounds = nil
            stalePanes[id] = nil
        case nil:
            // A confirmed color that has not changed still moves with the pane:
            // a resize or a redraw shifts where the paint sits even when its
            // color is identical. The paint of another color, which is not
            // confirmed, does not move it: it would open a hole for that paint
            // while the pane still has the old color.
            if view.sampledDominantBackgroundColor != nil, paintedBounds != nil, !stabilizer.hasPendingObservation {
                view.sampledPaintedUnitBounds = paintedBounds
            }
        }
        return stabilizer.hasPendingObservation
    }

    func refreshPresentation(for views: [GhosttyTerminalNSView]) {
        let candidates = views.map(currentCandidate)
        let window = views.first?.window
        // The quick terminal has the configured background as its tint. Its
        // panes get their own adaptive fills, and never give it a color.
        let takesColor = window.map(Self.takesColor) ?? false
        // An opaquely painted color fills its pane opaquely, including a lone
        // pane: the window-wide tint follows window opacity, so without the
        // fill a translucent seam would remain around the TUI's opaque pixels.
        // A color the TUI itself painted translucently (the user's
        // `background-opacity-cells`) needs no fill — it is already carrying
        // the window opacity, and backing it with a solid slab would make the
        // pane the one opaque thing in a translucent window. A color that no
        // cell carries (OSC 11 alone) gets a fill at the window opacity, unless
        // the pane is alone and gives its color to the whole window.
        let tintsWindow = candidates.count == 1 && takesColor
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
        guard takesColor else { return }
        GhosttyApp.shared.adoptAdaptiveBackgroundColor(
            tintsWindow ? candidates[0]?.withAlphaComponent(1) : nil,
            for: window
        )
    }

    /// A pane of `window` changed its size or its place, or left. The claims on
    /// the tint follow the panes in each step of a zoom, a split, a swap, a
    /// close or a drag of a divider, and do not wait for the next sample. At an unzoom, the hole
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
        guard Preferences.shared.adaptiveTerminalChromeEnabled, !(window is SurfaceIncubatorWindow) else { return }
        panesDidMove(in: window)
        // Before the sample, so that a color that came while no window showed
        // the pane is right from its first frame.
        scheduleRefresh(of: window)
        requestSamplingBurst(in: window, delay: 0, retries: 2)
    }

    /// A pane left `window`. It can be the last terminal there, and then no
    /// other event asks for the sample that takes its color from the tint.
    func paneDidLeave(_ window: NSWindow?) {
        guard Preferences.shared.adaptiveTerminalChromeEnabled, let window else { return }
        panesDidMove(in: window)
        requestSamplingBurst(in: window, delay: 0.12, retries: 0)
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

    /// The split layout has other panes or places. The sample after the
    /// animation finds the new paint of the cells.
    func splitLayoutDidChange() {
        guard Preferences.shared.adaptiveTerminalChromeEnabled else { return }
        for window in shownWindows() {
            requestSamplingBurst(in: window, delay: SplitAnimation.duration, retries: 1)
        }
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
        GhosttyTerminalNSView.allLiveViews().filter { $0.window === window && isShown($0) }
    }

    /// The windows that show a pane, also those that no one sees.
    private func shownWindows() -> Set<NSWindow> {
        Set(GhosttyTerminalNSView.allLiveViews().filter(isShown).compactMap(\.window))
    }

    /// Whether a window shows `view`, also while the window is covered,
    /// minimized or ordered out. The incubator shows no pane.
    private func isShown(_ view: GhosttyTerminalNSView) -> Bool {
        guard let window = view.window, !(window is SurfaceIncubatorWindow) else { return false }
        return !view.isHiddenOrHasHiddenAncestor && !view.bounds.isEmpty
    }

    /// Whether the renderer draws `view` for the screen. It sleeps for a pane
    /// behind a zoomed one.
    private func isOnScreen(_ view: GhosttyTerminalNSView) -> Bool {
        isShown(view) && !view.hiddenInLayout && view.window?.occlusionState.contains(.visible) == true
    }

    /// The opacity of the window tint. An opaque window (full screen) has none
    /// that a fill must match.
    private static func tintAlpha(of window: NSWindow) -> CGFloat {
        window.isOpaque ? 1 : rendererQuantizedAlpha(Preferences.shared.windowOpacity)
    }

    /// The opacity of the fill for a color that no cell carries. Nil for a lone
    /// pane, which gives its color to the window tint. The quick terminal does
    /// not take a color, so a lone pane there has a fill.
    private func fillAlpha(for views: [GhosttyTerminalNSView]) -> CGFloat? {
        guard let window = views.first?.window, views.count > 1 || !Self.takesColor(window) else { return nil }
        return Self.tintAlpha(of: window)
    }

    /// Whether the tint of `window` takes the color of a lone pane. In a widget
    /// the tint is the margin around the terminal and the round corners, so the
    /// theme there was a rim around the color of the program.
    private static func takesColor(_ window: NSWindow) -> Bool {
        !(window is NSPanel) || window is DesktopWidgetPanel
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
            // Still one of the shown views — the layout hides it, not the
            // window — so the republish reads the flag off it and drops the
            // hole.
            guard isShown(view), let window = view.window else { return }
            refreshPresentation(for: shownViews(in: window))
        } else {
            // A sample or a resize during the animation also makes no claim.
            // A second reveal during it starts the wait again.
            let id = view.paneID
            let start = Date()
            revealingPanes[id] = start
            DispatchQueue.main.asyncAfter(deadline: .now() + SplitAnimation.duration) { [self, weak view] in
                guard revealingPanes[id] == start else { return }
                revealingPanes[id] = nil
                guard let window = view?.window else { return }
                requestSamplingBurst(in: window, delay: 0, retries: 2)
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

    private func updateRetryTimer(of window: NSWindow, isNeeded: Bool) {
        let sampler = sampler(of: window)
        guard isNeeded else {
            sampler.retryTimer?.invalidate()
            sampler.retryTimer = nil
            return
        }
        guard sampler.retryTimer == nil else { return }
        let id = ObjectIdentifier(window)
        let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self, weak sampler] _ in
            MainActor.assumeIsolated {
                sampler?.retryTimer = nil
                self?.samplePanes(ofWindow: id)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        sampler.retryTimer = timer
    }

    private func effectiveCandidate(_ color: NSColor?) -> NSColor? {
        Self.effectiveCandidate(color, configuredBackground: GhosttyApp.shared.backgroundColor)
    }

    /// Two colors that are nearer than this are one background.
    static let sameColorDistance: CGFloat = 0.04

    static func effectiveCandidate(
        _ color: NSColor?,
        configuredBackground: NSColor,
        minimumDistance: CGFloat = sameColorDistance
    ) -> NSColor? {
        guard let color else { return nil }
        return color.distance(to: configuredBackground) >= minimumDistance ? color : nil
    }

    /// Drops only the stabilizers of panes that left the screen. Their
    /// remembered colors and pane fills survive occlusion on purpose: a
    /// revisited tab presents its TUI background immediately instead of
    /// flashing the configured theme while detection restarts from zero.
    private func pruneState() {
        let views = GhosttyTerminalNSView.allLiveViews()
        let live = Set(views.map(\.paneID))
        stalePanes = stalePanes.filter { live.contains($0.key) }
        // Also for a pane that left the screen: its window can be covered
        // before the sample of its last output (`samplePanes`).
        lastOutputAt = lastOutputAt.filter { live.contains($0.key) }
        let active = Set(views.filter(isOnScreen).map(\.paneID))
        stabilizers = stabilizers.filter { active.contains($0.key) }
    }

    private func clearPresentation(of view: GhosttyTerminalNSView) {
        view.sampledDominantBackgroundColor = nil
        view.sampledPaintedUnitBounds = nil
        view.presentProgramBackground(nil, fill: nil)
    }

    private func cancelSamples() {
        samplers.values.forEach { $0.cancel() }
        samplers.removeAll()
    }
}
