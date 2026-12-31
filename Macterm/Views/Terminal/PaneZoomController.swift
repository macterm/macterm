import AppKit
import GhosttyKit
import QuartzCore

/// Drives the zoom of one pane's picture (`PaneZoom`, design/012 section 4).
///
/// - Each pinch event and each pan sends the zoom to libghostty at once
///   (`ghostty_surface_set_zoom`). libghostty draws the newest zoom when it
///   can, so a zoom out gets the text at the edges with the next frame. It
///   builds a new glyph grid only when the whole-pixel cell size changes
///   (design/012, E1), and a grid of glyphs that are not in the atlas yet
///   (CJK) can take up to about half a second.
/// - While a pinch moves, the layer transform maps the zoom of the frame on
///   the layer (`ghostty_surface_zoom_shown`) to the zoom as asked
///   (`PaneZoom.exactView`), so the picture follows the fingers with no
///   steps. The picture is a little soft.
/// - When the pinch ends (its last event, or `settleDelay` after the last
///   event for input with no phases), the layer moves from the exact view to
///   the view that libghostty draws (`ghostty_surface_zoom_view`) in
///   `settleDuration`, or at once with Reduce Motion. The picture is then
///   sharp, with the layer transform at the identity.
/// - libghostty sets each new frame as the layer's `contents`, on the main
///   thread. A key-value observer runs inside that set and sets the
///   transform again. The frame and its transform therefore change in one
///   Core Animation transaction. When the sharp frame comes, the transform
///   becomes the identity, with no jump.
@MainActor
final class PaneZoomController {
    /// How long after the last pinch event with no phase the pinch ends.
    static let settleDelay: TimeInterval = 0.15
    /// How long after the last event of a trackpad pinch the pinch ends when
    /// its end event never comes.
    static let lostEndDelay: TimeInterval = 1
    /// How long the picture takes to move from the exact view to the drawn
    /// view at the end of a pinch. The drawn cells differ from the asked
    /// cells by up to half a pixel each, so the far edge of a wide pane can
    /// move by tens of points (design/012, E4).
    static let settleDuration: TimeInterval = 0.12

    private weak var view: GhosttyTerminalNSView?
    /// The zoom that the user asked for.
    private(set) var zoom = PaneZoom.identity
    /// The last zoom that libghostty got.
    private var sent = PaneZoom.identity
    private var settleTimer: Timer?
    /// A pinch moves: the layer shows `PaneZoom.exactView`.
    private var pinching = false
    /// The move to the drawn view at the end of a pinch.
    private var ease: (from: PaneZoom.View, start: CFTimeInterval)?
    private var easeLink: CADisplayLink?
    private var contentsObservation: NSKeyValueObservation?
    private weak var observedLayer: CALayer?
    private var contentScale: CGFloat = 0
    /// The layer has a transform that is not the identity.
    private var transformIsOn: Bool { layerMap != .identity }
    /// The map from the frame on the layer to where the layer shows it, in
    /// points from the top left of the view.
    private(set) var layerMap = PaneZoom.View.identity

    init(view: GhosttyTerminalNSView) {
        self.view = view
    }

    var isZoomed: Bool { !zoom.isIdentity }

    /// libghostty has the zoom that the user asked for.
    var isSent: Bool { sent == zoom }

    /// A pinch moves: the layer shows the zoom as asked.
    var isPinching: Bool { pinching }

    /// The layer moves to the drawn zoom after a pinch.
    var isEasing: Bool { ease != nil }

    /// Where a pinch event is in its gesture.
    enum PinchPhase {
        /// Input with no phases (a mouse utility): the pinch ends
        /// `settleDelay` after the last event.
        case unphased
        /// An event of a trackpad gesture that has not ended. A pause of the
        /// fingers does not end the pinch.
        case moves
        /// The last event of the gesture (ended or cancelled).
        case ended
    }

    /// One pinch event over the pane, at `point` (points, top-left origin).
    func pinch(by magnification: CGFloat, at point: CGPoint, phase: PinchPhase = .unphased) {
        guard let size = paneSize else { return }
        zoom.pinch(by: magnification, at: point, in: size)
        stopEase()
        pinching = true
        send()
        showZoom()
        settleTimer?.invalidate()
        settleTimer = nil
        switch phase {
        case .ended:
            settle()
        case .unphased:
            settleTimer = Self.timer(after: Self.settleDelay) { [weak self] in self?.settle() }
        case .moves:
            // A gesture that never sends its end (the view left its window)
            // still ends.
            settleTimer = Self.timer(after: Self.lostEndDelay) { [weak self] in self?.settle() }
        }
    }

    /// A two-finger scroll while zoomed. Returns what the pan could not take,
    /// which scrolls the terminal.
    func pan(by delta: CGSize) -> CGSize {
        guard isZoomed, let size = paneSize else { return delta }
        let before = zoom.offset
        let leftover = zoom.pan(by: delta, in: size)
        guard zoom != sent else { return leftover }
        // An ease moves with the picture, so the pan does not jump.
        if let from = ease?.from {
            ease?.from = PaneZoom.View(
                scaleX: from.scaleX,
                scaleY: from.scaleY,
                offsetX: from.offsetX + zoom.offset.x - before.x,
                offsetY: from.offsetY + zoom.offset.y - before.y
            )
        }
        send()
        showZoom()
        return leftover
    }

    /// Back to 1x now: the Reset Zoom command.
    func reset() {
        zoom = .identity
        pinching = false
        stopEase()
        settle()
    }

    /// End the pinch now, not after the settle delay: libghostty has the
    /// zoom, and the layer moves to the view that it draws.
    func settle() {
        settleTimer?.invalidate()
        settleTimer = nil
        send()
        if pinching {
            pinching = false
            // At 1x the exact view is the drawn view: nothing moves.
            if isZoomed { startEase(from: zoom.exactView) }
        }
        showZoom()
    }

    /// The pane is about to change its size. libghostty draws the next frame
    /// at the new size, so no transform stays on the layer.
    func viewWillResize() {
        stopEase()
        guard transformIsOn else { return }
        setLayerTransform(.identity)
    }

    /// Clamp the pan again for the new size.
    func viewDidResize() {
        guard isZoomed, let size = paneSize else { return }
        let clamped = zoom.clamped(to: size)
        guard clamped != zoom else { return }
        zoom = clamped
        if pinching { send() } else { settle() }
    }

    /// libghostty keeps the zoom in pixels. After a change of the content
    /// scale, it must get the zoom again.
    func contentScaleDidChange(to scale: CGFloat) {
        defer { contentScale = scale }
        guard scale != contentScale, !sent.isIdentity, let surface = view?.surface else { return }
        Self.setZoom(sent, on: surface)
    }

    /// The surface is gone. A new surface starts at 1x.
    func surfaceDidEnd() {
        settleTimer?.invalidate()
        settleTimer = nil
        pinching = false
        stopEase()
        contentsObservation = nil
        observedLayer = nil
        zoom = .identity
        sent = .identity
        setLayerTransform(.identity)
    }

    // MARK: - Private

    private var paneSize: CGSize? {
        guard let view, view.bounds.width > 0, view.bounds.height > 0 else { return nil }
        return view.bounds.size
    }

    /// A timer that also fires during a live resize and a menu.
    private static func timer(after interval: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func send() {
        guard zoom != sent, let surface = view?.surface else { return }
        observeFrames()
        Self.setZoom(zoom, on: surface)
        sent = zoom
    }

    private static func setZoom(_ zoom: PaneZoom, on surface: ghostty_surface_t) {
        ghostty_surface_set_zoom(
            surface,
            Double(zoom.scale),
            0,
            0,
            Double(zoom.offset.x),
            Double(zoom.offset.y)
        )
    }

    private func observeFrames() {
        guard let layer = view?.layer, layer !== observedLayer else { return }
        observedLayer = layer
        contentsObservation = layer.observe(\.contents, options: []) { [weak self] _, _ in
            // libghostty sets the contents on the main thread
            // (IOSurfaceLayer.setSurface).
            MainActor.assumeIsolated { self?.frameDidShow() }
        }
    }

    /// A new frame is on the layer. A frame at 1x with no transform on needs
    /// nothing.
    private func frameDidShow() {
        guard isZoomed || transformIsOn else { return }
        showZoom()
    }

    /// Set the transform that shows the zoom from the frame on the layer:
    /// the exact view while a pinch moves, the drawn view at rest, and a
    /// blend of the two while the layer moves from one to the other.
    private func showZoom() {
        guard paneSize != nil, let surface = view?.surface else {
            stopEase()
            return setLayerTransform(.identity)
        }
        let target: PaneZoom.View
        if pinching {
            target = zoom.exactView
        } else {
            let drawn = PaneZoom.View(ghostty_surface_zoom_view(
                surface,
                Double(zoom.scale),
                0,
                0,
                Double(zoom.offset.x),
                Double(zoom.offset.y)
            ))
            if let ease {
                let progress = (CACurrentMediaTime() - ease.start) / Self.settleDuration
                target = ease.from.blended(to: drawn, by: Self.easeOut(progress))
                if progress >= 1 { stopEase() }
            } else {
                target = drawn
            }
        }
        let shown = PaneZoom.View(ghostty_surface_zoom_shown(surface))
        setLayerTransform(PaneZoom.View.map(from: shown, to: target))
    }

    /// Start the move from `from` to the drawn view, on the display's
    /// frames. With Reduce Motion the layer takes the drawn view at once.
    private func startEase(from: PaneZoom.View) {
        stopEase()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let view else { return }
        ease = (from, CACurrentMediaTime())
        let ticker = EaseTicker { [weak self] in self?.showZoom() }
        let link = view.displayLink(target: ticker, selector: #selector(EaseTicker.tick(_:)))
        link.add(to: .main, forMode: .common)
        easeLink = link
    }

    private func stopEase() {
        ease = nil
        easeLink?.invalidate()
        easeLink = nil
    }

    /// Cubic ease-out: fast first, slow at the end.
    static func easeOut(_ progress: CGFloat) -> CGFloat {
        let t = min(max(progress, 0), 1)
        return 1 - pow(1 - t, 3)
    }

    /// `map` is in points from the top-left of the view. AppKit converts a
    /// view point to the layer's own space (`convertToLayer`), so the code
    /// does not guess which way the layer's y axis goes. The transform
    /// turns about the layer's anchor point.
    private func setLayerTransform(_ map: PaneZoom.View) {
        guard let view, let layer = view.layer else { return }
        let transform: CATransform3D
        if map == .identity {
            transform = CATransform3DIdentity
        } else {
            let height = view.bounds.height
            // A top-left point q is at layer point (ax * q.x + ex, ay * q.y + ey).
            let origin = view.convertToLayer(NSPoint(x: 0, y: height))
            let unit = view.convertToLayer(NSPoint(x: 1, y: height - 1))
            let ax = unit.x - origin.x
            let ay = unit.y - origin.y
            // The map in layer space: x' = scaleX * x + shiftX, and the same for y.
            let shiftX = ax * map.offsetX + origin.x * (1 - map.scaleX)
            let shiftY = ay * map.offsetY + origin.y * (1 - map.scaleY)
            let bounds = layer.bounds
            let anchorX = bounds.minX + layer.anchorPoint.x * bounds.width
            let anchorY = bounds.minY + layer.anchorPoint.y * bounds.height
            transform = CATransform3DMakeAffineTransform(CGAffineTransform(
                a: map.scaleX, b: 0, c: 0, d: map.scaleY,
                tx: shiftX - (1 - map.scaleX) * anchorX,
                ty: shiftY - (1 - map.scaleY) * anchorY
            ))
        }
        // A scaled layer is larger than the pane. The pane's scroll view
        // clips it while the transform is on, so it does not draw over the
        // panes next to it.
        let moved = layerMap != map
        layerMap = map
        // The hole in the tint goes with the picture.
        defer { if moved { AdaptiveTerminalChrome.shared.layoutPaintRegions(in: view.window) } }
        view.enclosingScrollView?.clipsToBounds = transformIsOn
        guard !CATransform3DEqualToTransform(layer.transform, transform) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = transform
        CATransaction.commit()
    }
}

private extension PaneZoom.View {
    init(_ view: ghostty_surface_zoom_view_s) {
        self.init(
            scaleX: CGFloat(view.scale_x),
            scaleY: CGFloat(view.scale_y),
            offsetX: CGFloat(view.offset_x),
            offsetY: CGFloat(view.offset_y)
        )
    }
}

/// The target of the display link of the settle move. The link keeps its
/// target, and the controller invalidates the link when the move ends.
/// The link runs on the main run loop.
@MainActor
private final class EaseTicker: NSObject {
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
    }

    @objc
    func tick(_: CADisplayLink) {
        action()
    }
}
