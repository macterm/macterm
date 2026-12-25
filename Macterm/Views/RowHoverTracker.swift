import AppKit
import SwiftUI

/// Reports pointer enter/exit for the view it backs, through an AppKit
/// tracking area rather than SwiftUI's `.onHover` — see
/// `SidebarProjectHeader` for why that distinction matters, and
/// `PaneDragDrop.DragSourceView` for the same pattern over a pane.
///
/// The self-heal in `updateTrackingAreas` is the part worth keeping: a row
/// that reshapes, scrolls out of view, or loses its window mid-hover never
/// receives its exit event, and a hover-revealed control that misses one
/// stays lit on the wrong row for the rest of the session.
struct RowHoverTracker: NSViewRepresentable {
    @Binding var isHovered: Bool
    /// Set to true while the left mouse button is down after a press in the
    /// row, outside its last `pressExcludesTrailing` points. Nil: not
    /// tracked. A drag of a list row takes its image from the row's cell
    /// when the drag begins, so a control that a press hides is not in the
    /// image.
    var isPressed: Binding<Bool>?
    var pressExcludesTrailing: CGFloat = 0
    /// Whether the hover shows also while another app is in front. Only for a
    /// control that a first click can press: the user must see it first.
    var tracksInactiveApp = false
    /// Called with the tracker's own view at each hover change, for a
    /// caller that puts a popover at the row (`SidebarTabPreview`). An entry
    /// can come two times in a row (`TrackerView.mouseEntered`).
    var onHoverView: ((Bool, NSView) -> Void)?

    func makeNSView(context _: Context) -> TrackerView {
        let view = TrackerView()
        configure(view)
        return view
    }

    func updateNSView(_ view: TrackerView, context _: Context) {
        configure(view)
    }

    private func configure(_ view: TrackerView) {
        view.onHoverChanged = { [onHoverView, weak view] hovering in
            isHovered = hovering
            if let view { onHoverView?(hovering, view) }
        }
        view.pressExcludesTrailing = pressExcludesTrailing
        view.tracksInactiveApp = tracksInactiveApp
        view.onPressChanged = isPressed.map { binding in { binding.wrappedValue = $0 } }
    }

    static func dismantleNSView(_ view: TrackerView, coordinator _: ()) {
        view.stopPressMonitor()
    }

    final class TrackerView: NSView {
        var onHoverChanged: ((Bool) -> Void)?
        var onPressChanged: ((Bool) -> Void)? {
            didSet { updatePressMonitor() }
        }

        var pressExcludesTrailing: CGFloat = 0
        var tracksInactiveApp = false {
            didSet { if tracksInactiveApp != oldValue { updateTrackingAreas() } }
        }

        private var isInside = false
        private var isPressed = false
        private var pressMonitor: Any?

        override init(frame: NSRect) {
            super.init(frame: frame)
            // A view that does not clip to its bounds (the default since the
            // macOS 14 SDK) has a visible rect as large as the visible part
            // of its ancestors. The self-heal and the `.inVisibleRect` area
            // read that rect, so without the clip each layout pass revealed
            // the control of every row while the pointer was anywhere in
            // the list (the Keymaps clear badges after a recording).
            clipsToBounds = true
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        /// Transparent to the mouse: the row beneath owns every click, drag,
        /// scroll and right-click. Tracking-area enter/exit is dispatched by
        /// geometry and is unaffected by this.
        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach { removeTrackingArea($0) }
            // `.activeInActiveApp` means a BACKGROUND Macterm reveals
            // nothing on hover (without `tracksInactiveApp`) — deliberate,
            // and the same choice
            // `PaneDragDrop` makes: an inactive window should not offer a
            // one-click action the user can trip over on their way to
            // focusing it. `.inVisibleRect` keeps the area matched to the
            // row as the List scrolls without a callback per frame.
            addTrackingArea(NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, tracksInactiveApp ? .activeAlways : .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
            // Re-derive the truth on every layout pass, rather than trusting
            // that an exit event arrived. Deferred because this runs inside
            // AppKit's layout, and the report writes SwiftUI state.
            Task { @MainActor [weak self] in
                guard let self else { return }
                report(tracksInactiveApp ? containsPointerInAnyApp : containsPointer)
            }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { report(false) }
            updatePressMonitor()
        }

        /// A local monitor sees the press before the row gets it, so the
        /// control goes off before the list starts a drag of the row.
        private func updatePressMonitor() {
            let wanted = onPressChanged != nil && window != nil
            if wanted, pressMonitor == nil {
                pressMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                    self?.handlePress(event)
                    return event
                }
            } else if !wanted {
                stopPressMonitor()
            }
        }

        func stopPressMonitor() {
            if let pressMonitor { NSEvent.removeMonitor(pressMonitor) }
            pressMonitor = nil
            reportPress(false)
        }

        func handlePress(_ event: NSEvent) {
            guard event.type == .leftMouseDown else { return reportPress(false) }
            guard let window, event.windowNumber == window.windowNumber else { return }
            let point = convert(event.locationInWindow, from: nil)
            var area = visibleRect
            area.size.width -= pressExcludesTrailing
            reportPress(area.contains(point))
        }

        private func reportPress(_ pressed: Bool) {
            guard pressed != isPressed else { return }
            isPressed = pressed
            onPressChanged?(pressed)
        }

        /// An entry while the pointer counts as inside means that its exit
        /// was lost: a tracking area that changed under the pointer gets no
        /// exit. The entry is then reported again, so that the caller does
        /// not miss it.
        override func mouseEntered(with _: NSEvent) {
            if isInside { onHoverChanged?(true) } else { report(true) }
        }

        override func mouseExited(with _: NSEvent) {
            report(false)
        }

        private func report(_ inside: Bool) {
            // A drag session takes the button's release, so the monitor can
            // miss it. Each hover report checks the button again.
            if isPressed, NSEvent.pressedMouseButtons & 1 == 0 { reportPress(false) }
            guard inside != isInside else { return }
            isInside = inside
            onHoverChanged?(inside)
        }
    }
}

extension NSView {
    /// Whether the pointer is on the visible part of this view of the active
    /// app. This is where the pointer is now, asked of the window, not where
    /// the last event put it.
    var containsPointer: Bool {
        guard let window, NSApp.isActive else { return false }
        return contains(windowPoint: window.mouseLocationOutsideOfEventStream)
    }

    /// As `containsPointer`, also while another app is in front. The window
    /// can then be under a window of that app, so it must be the top one at
    /// the pointer.
    var containsPointerInAnyApp: Bool {
        guard let window,
              NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == window.windowNumber
        else { return false }
        return contains(windowPoint: window.mouseLocationOutsideOfEventStream)
    }

    func contains(windowPoint: NSPoint) -> Bool {
        visibleRect.contains(convert(windowPoint, from: nil))
    }

    /// Whether the window's hit test at this point gives this view or a view
    /// in it, and not a view that covers it (a pill, a shield, a resize band).
    func ownsPointer(at windowPoint: NSPoint) -> Bool {
        guard let hit = window?.contentView?.hitTest(windowPoint) else { return false }
        return hit === self || hit.isDescendant(of: self)
    }
}
