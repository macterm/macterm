import CoreGraphics
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct TabIconTests {
    private let icon = CGRect(x: 0, y: 0, width: 16, height: 16)

    private func cutout(_ badge: ProgramBadge, scale: CGFloat = 1) -> (path: Path, metrics: TabStatusBadge.Metrics) {
        let metrics = TabStatusBadge.Metrics(scale: scale, badge: badge)
        return (TabStatusBadge.Cutout(metrics: metrics).path(in: icon), metrics)
    }

    /// The clip keeps the icon and cuts the badge's hole out of its corner.
    @Test
    func the_cutout_keeps_the_icon_and_cuts_the_hole() {
        for badge in [ProgramBadge.done, .working, .blocked(.permission)] {
            for scale in [CGFloat(0.85), 1, 1.25] {
                let (path, metrics) = cutout(badge, scale: scale)
                let center = CGPoint(
                    x: icon.maxX - metrics.hole / 2 + metrics.overhang.width + metrics.ring,
                    y: icon.maxY - metrics.hole / 2 + metrics.overhang.height + metrics.ring
                )
                #expect(!path.contains(center, eoFill: true))
                #expect(path.contains(CGPoint(x: icon.midX, y: icon.midY), eoFill: true))
                #expect(path.contains(CGPoint(x: icon.minX + 0.5, y: icon.minY + 0.5), eoFill: true))
                #expect(path.contains(CGPoint(x: icon.maxX - 0.5, y: icon.minY + 0.5), eoFill: true))
            }
        }
    }

    /// The outer rectangle holds the whole hole, so the even-odd rule cuts
    /// all of it: no part of the hole is kept as a filled crescent.
    @Test
    func the_outer_rectangle_holds_the_whole_hole() {
        let (path, metrics) = cutout(.done)
        let hole = CGRect(
            x: icon.maxX - metrics.hole + metrics.overhang.width + metrics.ring,
            y: icon.maxY - metrics.hole + metrics.overhang.height + metrics.ring,
            width: metrics.hole,
            height: metrics.hole
        )
        #expect(path.boundingRect.contains(hole))
        let edge = CGPoint(x: hole.maxX - 0.5, y: hole.midY)
        #expect(!path.contains(edge, eoFill: true))
    }
}
