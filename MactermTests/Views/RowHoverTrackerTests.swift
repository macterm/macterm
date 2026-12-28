import AppKit
@testable import Macterm
import Testing

/// The self-heal of `RowHoverTracker` must find the pointer inside only over
/// the tracker's own area. A view that does not clip to its bounds has a
/// visible rect as large as the visible part of its ancestors, and a check
/// against that rect revealed the control of every row (the Keymaps clear
/// badges after a recording).
@MainActor
struct RowHoverTrackerTests {
    private func trackerInWindow() -> (NSWindow, RowHoverTracker.TrackerView) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        let tracker = RowHoverTracker.TrackerView(frame: NSRect(x: 10, y: 10, width: 100, height: 20))
        window.contentView?.addSubview(tracker)
        return (window, tracker)
    }

    @Test
    func pointer_on_the_tracker_is_inside() {
        let (window, tracker) = trackerInWindow()
        #expect(tracker.contains(windowPoint: NSPoint(x: 50, y: 20)))
        withExtendedLifetime(window) {}
    }

    @Test
    func pointer_elsewhere_in_the_window_is_outside() {
        let (window, tracker) = trackerInWindow()
        #expect(!tracker.contains(windowPoint: NSPoint(x: 300, y: 250)))
        #expect(tracker.visibleRect == tracker.bounds)
        withExtendedLifetime(window) {}
    }

    @Test
    func row_that_moved_away_from_the_pointer_is_outside() {
        let (window, tracker) = trackerInWindow()
        tracker.frame.origin.y = 200
        #expect(!tracker.contains(windowPoint: NSPoint(x: 50, y: 20)))
        withExtendedLifetime(window) {}
    }

    /// AppKit can lose the exit of a row whose tracking area changed under
    /// the pointer. The next entry must still reach the preview.
    @Test
    func an_entry_after_a_lost_exit_is_reported_again() throws {
        let (window, tracker) = trackerInWindow()
        var reports: [Bool] = []
        tracker.onHoverChanged = { reports.append($0) }
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: NSPoint(x: 50, y: 20), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        tracker.mouseEntered(with: event)
        tracker.mouseEntered(with: event)
        #expect(reports == [true, true])
        withExtendedLifetime(window) {}
    }

    /// The pointer can leave while Macterm is in the background, and then no
    /// exit comes. A click on a port opens the browser (UI review 1319).
    @Test
    func the_hover_ends_when_the_app_goes_to_the_background() throws {
        let (window, tracker) = trackerInWindow()
        var reports: [Bool] = []
        tracker.onHoverChanged = { reports.append($0) }
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: NSPoint(x: 50, y: 20), modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        tracker.mouseEntered(with: event)
        tracker.appResignedActive()
        tracker.appResignedActive()
        #expect(reports == [true, false])
        withExtendedLifetime(window) {}
    }

    /// A press on the row reports a press until the button goes up. A press
    /// on the excluded trailing part (the row's action) does not, so that
    /// the action stays for its own click. A press in another place does not.
    @Test
    func a_press_on_the_row_outside_its_action_is_reported_until_release() throws {
        let (window, tracker) = trackerInWindow()
        var reports: [Bool] = []
        tracker.pressExcludesTrailing = 20
        tracker.onPressChanged = { reports.append($0) }
        func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ))
        }
        // The tracker spans x 10...110 and y 10...30 of the window.
        try tracker.handlePress(event(.leftMouseDown, at: NSPoint(x: 50, y: 20)))
        try tracker.handlePress(event(.leftMouseUp, at: NSPoint(x: 50, y: 20)))
        try tracker.handlePress(event(.leftMouseDown, at: NSPoint(x: 100, y: 20)))
        try tracker.handlePress(event(.leftMouseUp, at: NSPoint(x: 100, y: 20)))
        try tracker.handlePress(event(.leftMouseDown, at: NSPoint(x: 300, y: 250)))
        #expect(reports == [true, false])
        tracker.stopPressMonitor()
        withExtendedLifetime(window) {}
    }
}
