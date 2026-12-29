import AppKit

/// The columns of an alert, for its accessory view. NSAlert puts an
/// accessory at the left edge of its buttons, and its text a few points in
/// from that edge (measured on macOS 27: buttons from 16 pt, text from
/// 20 pt).
///
/// An accessory is as wide as the buttons, and its text wraps (issue 1310).
/// A wider accessory makes the whole alert wider, and NSAlert then puts its
/// buttons at their own small width in the middle of the sheet, in place of
/// the normal row that fills the width.
struct AlertColumns {
    /// The frame of all the buttons, in window coordinates.
    var buttons: NSRect
    /// The distance from the left edge of the buttons to the left edge of
    /// the alert's text.
    var textInset: CGFloat

    /// The width for a label that starts at `textInset`.
    var textWidth: CGFloat { buttons.width - textInset }

    /// Call it after the buttons are added and before the accessory is set.
    @MainActor
    init(of alert: NSAlert) {
        alert.layout()
        let buttons = alert.buttons.map { $0.convert($0.bounds, to: nil) }.reduce(NSRect.null) { $0.union($1) }
        func text(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.stringValue == alert.informativeText { return field }
            return view.subviews.lazy.compactMap(text(in:)).first
        }
        let textMinX = alert.window.contentView.flatMap(text(in:)).map { $0.convert($0.bounds, to: nil).minX }
        self.buttons = buttons
        textInset = max(0, (textMinX ?? buttons.minX) - buttons.minX)
    }

    /// Sets the accessory that `make` gives for the columns of `alert`.
    /// With any accessory, NSAlert can make the alert a little wider, so
    /// that its title stays on one line. Then the accessory is made again
    /// for the wider row. Call it after the buttons are added.
    @MainActor
    static func setAccessory(of alert: NSAlert, _ make: (AlertColumns) -> NSView) {
        let first = AlertColumns(of: alert)
        alert.accessoryView = make(first)
        let laidOut = AlertColumns(of: alert)
        guard laidOut.buttons.width != first.buttons.width else { return }
        alert.accessoryView = make(laidOut)
        alert.layout()
    }
}
