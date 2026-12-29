import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The layout of a row of the bar on the project screen, from its pixels.
@MainActor
struct LostHostRowTests {
    private static let longName = "build-runner-production-eu-central-1.internal.example.com"

    /// The least width of the row: "Reconnecting" is the longest word of a title.
    nonisolated private static let narrowest = LostHostRow.width(ofLongestWordIn: Pane.RemoteLinkBadge.allCases.map(\.title))

    /// The row at `width`, as high as it needs to be, at one pixel a point.
    private func picture(_ name: String, _ badge: Pane.RemoteLinkBadge, width: CGFloat) throws -> NSBitmapImageRep {
        let view = NSHostingView(
            rootView: LostHostRow(name: name, badge: badge, connect: {})
                .frame(width: width)
                .background(Color.white)
        )
        view.appearance = NSAppearance(named: .aqua)
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        let picture = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(width), pixelsHigh: Int(view.frame.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        view.cacheDisplay(in: view.bounds, to: picture)
        return picture
    }

    /// The columns and rows where two pictures differ. Rows count from the bottom.
    private func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> CGRect {
        var box = CGRect.null
        let height = min(a.pixelsHigh, b.pixelsHigh)
        for x in 0 ..< a.pixelsWide {
            for y in 1 ... height
                where a.colorAt(x: x, y: a.pixelsHigh - y) != b.colorAt(x: x, y: b.pixelsHigh - y)
            {
                box = box.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        return box
    }

    @Test(arguments: [600, 190, 140, 100, narrowest])
    func the_name_of_the_host_does_not_move_with_the_state(width: CGFloat) throws {
        let places = try Pane.RemoteLinkBadge.allCases
            .map { try difference(picture("box", $0, width: width), picture(" ", $0, width: width)) }
        #expect(!places[0].isNull)
        #expect(places[0] == places[1])
    }

    @Test(arguments: Pane.RemoteLinkBadge.allCases)
    func connect_keeps_its_whole_title_in_a_narrow_window(badge: Pane.RemoteLinkBadge) throws {
        let wide = try picture(Self.longName, badge, width: 600)
        let button: CGFloat = 60
        for width: CGFloat in [390, 190] {
            let narrow = try picture(Self.longName, badge, width: width)
            for x in 1 ... Int(button) {
                for y in 1 ... wide.pixelsHigh {
                    let same = narrow.colorAt(x: Int(width) - x, y: narrow.pixelsHigh - y) == wide.colorAt(
                        x: 600 - x,
                        y: wide.pixelsHigh - y
                    )
                    try #require(same, "width \(width), \(x) from the right, \(y) from the bottom")
                }
            }
        }
    }

    /// Connect starts its own line there.
    @Test(arguments: Pane.RemoteLinkBadge.allCases)
    func connect_keeps_its_whole_title_in_the_narrowest_window(badge: Pane.RemoteLinkBadge) throws {
        let wide = try picture(Self.longName, badge, width: 600)
        let button = Int(NSHostingView(rootView: Button("Connect") {}.fixedSize()).fittingSize.width)
        for width: CGFloat in [140, 100, Self.narrowest] {
            let narrow = try picture(Self.longName, badge, width: width)
            for x in 0 ..< button {
                for y in 1 ... wide.pixelsHigh {
                    let same = narrow.colorAt(x: x, y: narrow.pixelsHigh - y) == wide.colorAt(
                        x: 600 - button + x,
                        y: wide.pixelsHigh - y
                    )
                    try #require(same, "width \(width), \(x) from the left, \(y) from the bottom")
                }
            }
        }
    }

    @Test
    func a_narrow_row_takes_two_lines_then_three_and_no_line_breaks() throws {
        let one = try picture(Self.longName, .lost, width: 600).pixelsHigh
        #expect(try picture(Self.longName, .lost, width: 390).pixelsHigh == one)
        let two = try picture(Self.longName, .lost, width: 190).pixelsHigh
        #expect(two > one)
        // 100 pt is the row in a window of 360 pt with the sidebar open.
        let three = try picture(Self.longName, .lost, width: 100).pixelsHigh
        #expect(three > two)
        // A title or a name that takes a second line makes the row higher.
        #expect(try picture("box", .reconnecting, width: 100).pixelsHigh == three)
    }

    @Test
    func the_row_is_never_too_narrow_for_a_word_of_the_state() {
        let row = NSHostingController(rootView: LostHostRow(name: Self.longName, badge: .lost, connect: {}))
        #expect(row.sizeThatFits(in: CGSize(width: 0, height: 1000)).width == Self.narrowest)
        // A title with no space is one word.
        #expect(LostHostRow.width(ofLongestWordIn: ["正在重新连接"]) > LostHostRow.width(ofLongestWordIn: ["正在重新"]))
        #expect(LostHostRow.width(ofLongestWordIn: ["다시 연결 중"]) == LostHostRow.width(ofLongestWordIn: ["다시", "연결"]))
    }

    /// The first word has the same pixels in the narrowest row, where "Lost"
    /// is on a second line, as at 100 pt, where the title is on one line.
    @Test(arguments: Pane.RemoteLinkBadge.allCases)
    func the_state_keeps_its_size_in_the_narrowest_window(badge: Pane.RemoteLinkBadge) throws {
        let word = try #require(badge.title.split(separator: " ").first)
        let columns = Int(LostHostRow.width(ofLongestWordIn: [String(word)]))
        let wide = try picture("box", badge, width: 100)
        let narrow = try picture("box", badge, width: Self.narrowest)
        // The second line is there in both states, so nothing moves.
        #expect(narrow.pixelsHigh > wide.pixelsHigh)
        for x in 0 ..< columns {
            for y in 0 ..< 16 {
                try #require(narrow.colorAt(x: x, y: y) == wide.colorAt(x: x, y: y), "\(x) from the left, \(y) from the top")
            }
        }
    }

    /// Two hosts with a long name differ in the picture at each width.
    @Test(arguments: [390, 190, 100, narrowest])
    func the_name_tells_two_hosts_apart_in_a_narrow_window(width: CGFloat) throws {
        let other = Self.longName.replacingOccurrences(of: "build", with: "atlas")
        let change = try difference(picture(Self.longName, .lost, width: width), picture(other, .lost, width: width))
        #expect(!change.isNull)
    }
}
