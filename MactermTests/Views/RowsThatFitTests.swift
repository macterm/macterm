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
        let rows = RowsThatFit(count: 16) { _ in Color.red.frame(height: 20) }
        #expect(Self.size(rows, height: 90).height == 80)
        #expect(Self.size(rows, height: 1000).height == 320)
    }

    /// A list of each length made 136 rows for 16 (issue 1613).
    @Test
    func each_row_is_made_one_time() {
        let made = Made()
        let rows = RowsThatFit(count: 16) { CountedRow(index: $0, made: made) }
        let host = NSHostingView(rootView: rows.frame(width: 100, height: 90, alignment: .top))
        host.frame = NSRect(x: 0, y: 0, width: 100, height: 90)
        host.layoutSubtreeIfNeeded()
        #expect(made.rows.sorted() == Array(0 ..< 16))
    }

    /// A row that does not fit draws nothing and is not an element that
    /// VoiceOver reads.
    @Test
    func a_row_that_does_not_fit_is_not_in_the_view() throws {
        let rows = RowsThatFit(count: 3) { index in
            Button("row \(index)") {}
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
                .background(Color.red)
        }
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 100, height: 120),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: rows
            .frame(width: 100, height: 50, alignment: .top)
            .frame(width: 100, height: 120, alignment: .top)
            .background(Color.white)
            .environment(\.accessibilityEnabled, true))
        window.contentView = host
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()

        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsHigh) / host.bounds.height
        func isRed(_ y: CGFloat) -> Bool {
            (rep.colorAt(x: 2, y: Int(y * scale))?.greenComponent ?? 1) < 0.6
        }
        #expect(isRed(10) && isRed(30))
        #expect(!isRed(45) && !isRed(55))

        let elements = host.accessibilityElements.map(\.text).filter { $0.hasPrefix("row") }
        #expect(elements == ["row 0", "row 1"])
    }
}
