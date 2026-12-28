import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The layout of a row of the bar on the project screen, from its pixels.
@MainActor
struct LostHostRowTests {
    private static let longName = "build-runner-production-eu-central-1.internal.example.com"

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

    @Test(arguments: [600, 190, 120])
    func the_name_of_the_host_does_not_move_with_the_state(width: CGFloat) throws {
        let places = try Pane.RemoteLinkBadge.allCases
            .map { try difference(picture("box", $0, width: width), picture("", $0, width: width)) }
        #expect(!places[0].isNull)
        #expect(places[0] == places[1])
    }

    @Test(arguments: Pane.RemoteLinkBadge.allCases)
    func connect_keeps_its_whole_title_in_a_narrow_window(badge: Pane.RemoteLinkBadge) throws {
        let wide = try picture(Self.longName, badge, width: 600)
        let button: CGFloat = 60
        for width: CGFloat in [390, 190, 120] {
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

    @Test
    func a_narrow_row_takes_two_lines_and_the_state_breaks_only_between_words() throws {
        let one = try picture(Self.longName, .lost, width: 600).pixelsHigh
        #expect(try picture(Self.longName, .lost, width: 390).pixelsHigh == one)
        #expect(try picture(Self.longName, .lost, width: 190).pixelsHigh > one)
        // The state takes a second line between its words, never a third.
        #expect(try picture(Self.longName, .lost, width: 120).pixelsHigh < 3 * one)
    }
}
