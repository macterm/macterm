#if DEBUG
import AppKit
import GhosttyKit

/// What the debug actions `pane.scroll`, `pane.explain` and `pane.quicklook`
/// do to a pane view and read from it. A check of where a popover points
/// under a sub-row scroll uses them with no trackpad and no Accessibility
/// grant: nothing here posts an event to the system.
extension GhosttyTerminalNSView {
    /// Send one precise (pixel) scroll event of `deltaY` points, as a
    /// trackpad reports it, through the view's own wheel path
    /// (`scrollWheel(with:)`). False when AppKit cannot make the event.
    func scrollPrecisely(by deltaY: CGFloat) -> Bool {
        guard let event = Self.preciseScrollEvent(deltaY: deltaY) else { return false }
        scrollWheel(with: event)
        return true
    }

    /// A scroll event with precise deltas, made from a pixel `CGEvent` that
    /// is never posted. Positive `deltaY` scrolls back. The event carries
    /// whole points: AppKit reads a precise delta from the integer point
    /// field of the `CGEvent`, so `deltaY` is rounded to the nearest point.
    static func preciseScrollEvent(deltaY: CGFloat) -> NSEvent? {
        let points = Double(deltaY.rounded())
        guard let cgEvent = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: 0,
            wheel2: 0,
            wheel3: 0
        )
        else { return nil }
        cgEvent.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: points)
        cgEvent.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: points)
        return NSEvent(cgEvent: cgEvent)
    }

    /// The part of a row that the core keeps from the precise scrolls
    /// (`ScrollAccumulator`), in points. Positive moves the text down.
    var subRowScrollPoints: CGFloat {
        scrollAccumulator.pending / (window?.backingScaleFactor ?? 2)
    }

    /// What `quickLookSelection` showed, in view coordinates.
    struct QuickLookProbe {
        var word: String
        /// The point that the popover points at.
        var anchor: NSPoint
        /// The selection's first row (`selectionFirstRow`).
        var row: NSRect
    }

    /// Look Up for the word at the start of the selection, as a force click
    /// there does. libghostty looks up the word under the pointer, so the
    /// pointer goes to the middle of the selection's first cell, and back
    /// after. nil with no selection on screen or no word there.
    func quickLookSelection() -> QuickLookProbe? {
        guard let surface, let row = selectionFirstRow() else { return nil }
        let scale = window?.backingScaleFactor ?? 2
        let cellWidth = CGFloat(ghostty_surface_size(surface).cell_width_px) / scale
        // libghostty's pointer is in points from the top left.
        ghostty_surface_mouse_pos(surface, row.minX + cellWidth / 2, bounds.height - row.midY, GHOSTTY_MODS_NONE)
        defer { restorePointerPosition() }
        guard let target = quickLookTarget() else { return nil }
        showDefinition(for: target.text, at: target.origin)
        return QuickLookProbe(word: target.text.string, anchor: target.origin, row: row)
    }

    /// `rect` in points from the top left of the view, as the protocol
    /// gives a rectangle (`ViewRect`).
    func topLeftRect(_ rect: NSRect) -> MactermProtocol.ViewRect {
        MactermProtocol.ViewRect(
            x: Double(rect.minX),
            y: Double(bounds.height - rect.maxY),
            width: Double(rect.width),
            height: Double(rect.height)
        )
    }
}
#endif
