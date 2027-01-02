import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The rows of a list card and of the Ports card (`RowsThatFit`).
@MainActor
struct RowsThatFitTests {
    @MainActor
    private final class Made {
        var rows: [Int] = []

        func row(_ index: Int) -> some View {
            rows.append(index)
            return Color.red.frame(height: 20)
        }
    }

    private struct CountedRow: View {
        let index: Int
        let made: Made

        var body: some View {
            made.row(index)
        }
    }

    private static func size(_ rows: some View, height: CGFloat) -> CGSize {
        NSHostingController(rootView: rows).sizeThatFits(in: CGSize(width: 100, height: height))
    }

    @Test
    func the_first_rows_that_fit_show() {
        #expect(RowsThatFitLayout.shown([20, 20, 20], in: 60) == 3)
        #expect(RowsThatFitLayout.shown([20, 20, 20], in: 59) == 2)
        #expect(RowsThatFitLayout.shown([20, 20, 20], in: 19) == 0)
        #expect(RowsThatFitLayout.shown([20, 20], in: .infinity) == 2)
        #expect(RowsThatFitLayout.shown([], in: 10) == 0)
    }

    /// A lower row after one that does not fit would change the order of the
    /// list that the card shows.
    @Test
    func no_row_shows_after_one_that_does_not_fit() {
        #expect(RowsThatFitLayout.shown([20, 50, 10], in: 40) == 1)
    }

    @Test
    func the_view_is_as_high_as_the_rows_that_show() {
        let rows = RowsThatFit(Array(0 ..< 16), id: \.self) { _ in Color.red.frame(height: 20) }
        #expect(Self.size(rows, height: 90).height == 80)
        #expect(Self.size(rows, height: 1000).height == 320)
    }

    /// A list of each length made 136 rows for 16 (issue 1613).
    @Test
    func each_row_is_made_one_time() {
        let made = Made()
        let rows = RowsThatFit(Array(0 ..< 16), id: \.self) { CountedRow(index: $0, made: made) }
        let host = NSHostingView(rootView: rows.frame(width: 100, height: 90, alignment: .top))
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 90)
        host.layoutSubtreeIfNeeded()
        #expect(made.rows.sorted() == Array(0 ..< 16))
    }

    /// A row that does not fit draws nothing and is not an element that
    /// VoiceOver reads.
    @Test
    func a_row_that_does_not_fit_is_not_in_the_view() throws {
        let (window, host) = Self.show(Array(0 ..< 3))
        defer { window.close() }

        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / host.bounds.height
        func isRed(_ y: CGFloat) -> Bool {
            (rep.colorAt(x: 2, y: Int(y * scale))?.greenComponent ?? 1) < 0.6
        }
        #expect(isRed(10) && isRed(30))
        #expect(!isRed(45) && !isRed(55))
        #expect(Self.rows(in: host) == ["row 0", "row 1"])
    }

    /// The rows follow a change of the list and of the height of a row: no
    /// height stays from the layout before.
    @Test
    func the_rows_follow_a_change_of_the_list() {
        let (window, host) = Self.show([0])
        defer { window.close() }
        #expect(Self.rows(in: host) == ["row 0"])

        host.rootView = Self.card([2, 0, 1])
        host.layoutSubtreeIfNeeded()
        #expect(Self.rows(in: host) == ["row 2", "row 0"])

        host.rootView = Self.card([2, 0, 1], rowHeight: 30)
        host.layoutSubtreeIfNeeded()
        #expect(Self.rows(in: host) == ["row 2"])
    }

    /// A click where a row was before does nothing.
    @Test
    func a_row_that_left_takes_no_click() throws {
        var clicked: [Int] = []
        let (window, host) = Self.show([0, 1]) { clicked.append($0) }
        defer { window.close() }
        try Self.click(y: 30, in: window)
        #expect(clicked == [1])

        host.rootView = Self.card([0, 1], rowHeight: 30) { clicked.append($0) }
        host.layoutSubtreeIfNeeded()
        try Self.click(y: 40, in: window)
        #expect(clicked == [1])
        try Self.click(y: 15, in: window)
        #expect(clicked == [1, 0])
    }

    // MARK: - Support

    /// Rows of buttons in a card that is 50 pt high, in a view of 120 pt.
    private static func card(_ items: [Int], rowHeight: CGFloat = 20, run: @escaping (Int) -> Void = { _ in }) -> AnyView {
        AnyView(RowsThatFit(items, id: \.self) { item in
            Button { run(item) } label: {
                Text(verbatim: "row \(item)")
                    .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight)
                    .background(Color.red)
            }
            .buttonStyle(.plain)
        }
        .frame(width: 100, height: 50, alignment: .top)
        .frame(width: 100, height: 120, alignment: .top)
        .background(Color.white)
        .environment(\.accessibilityEnabled, true))
    }

    private static func show(_ items: [Int], run: @escaping (Int) -> Void = { _ in }) -> (NSWindow, NSHostingView<AnyView>) {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 100, height: 120),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: card(items, run: run))
        window.contentView = host
        window.alphaValue = 0
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        return (window, host)
    }

    /// A click at `y` from the top of the view.
    private static func click(y: CGFloat, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            try window.sendEvent(#require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 50, y: 120 - y), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )))
        }
    }

    private static func rows(in host: NSView) -> [String] {
        host.accessibilityElements.map(\.text).filter { $0.hasPrefix("row") }
    }
}
