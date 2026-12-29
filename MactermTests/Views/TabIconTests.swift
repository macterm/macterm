import CoreGraphics
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct TabIconTests {
    /// The two kinds of metrics: a symbol badge, and the spinner, which
    /// has a larger minimum side. At the small, medium and large scales.
    private static let cases: [(ProgramBadge, CGFloat)] = [
        (.done, 0.85), (.done, 1), (.done, 1.25),
        (.working, 0.85), (.working, 1), (.working, 1.25),
    ]

    /// The center of the badge: `tabStatusBadge` puts a badge of
    /// `metrics.side` in the bottom-trailing corner, moved by
    /// `metrics.overhang`.
    private func badgeCenter(_ metrics: TabStatusBadge.Metrics, _ icon: CGRect) -> CGPoint {
        CGPoint(
            x: icon.maxX + metrics.overhang.width - metrics.side / 2,
            y: icon.maxY + metrics.overhang.height - metrics.side / 2
        )
    }

    /// The hole is the badge with its ring around it, on the badge's center.
    @Test
    func the_hole_is_the_badge_and_its_ring() {
        for (badge, scale) in Self.cases {
            let metrics = TabStatusBadge.Metrics(scale: scale, badge: badge)
            let icon = CGRect(x: 0, y: 0, width: 16 * scale, height: 16 * scale)
            let hole = TabStatusBadge.Cutout(metrics: metrics).hole(in: icon)
            let center = badgeCenter(metrics, icon)
            #expect(abs(hole.midX - center.x) < 0.001)
            #expect(abs(hole.midY - center.y) < 0.001)
            #expect(abs(hole.width - (metrics.side + 2 * metrics.ring)) < 0.001)
        }
    }

    /// The clip cuts the hole out of the icon, keeps the rest of the icon,
    /// and crops what draws outside the icon's bounds, as the old mask did.
    @Test
    func the_clip_is_the_icon_less_the_hole() {
        for (badge, scale) in Self.cases {
            let metrics = TabStatusBadge.Metrics(scale: scale, badge: badge)
            for side in [12.75, 16 * scale] {
                let icon = CGRect(x: 0, y: 0, width: side, height: side)
                let path = TabStatusBadge.Cutout(metrics: metrics).path(in: icon)
                let center = badgeCenter(metrics, icon)
                let insideHole = CGPoint(x: min(center.x, icon.maxX - 0.5), y: min(center.y, icon.maxY - 0.5))
                #expect(!path.contains(insideHole))
                #expect(path.contains(CGPoint(x: icon.minX + 0.5, y: icon.minY + 0.5)))
                #expect(path.contains(CGPoint(x: icon.maxX - 0.5, y: icon.minY + 0.5)))
                #expect(path.contains(CGPoint(x: icon.minX + 0.5, y: icon.maxY - 0.5)))
                #expect(!path.contains(CGPoint(x: icon.minX - 0.5, y: icon.midY)))
                #expect(!path.contains(CGPoint(x: icon.midX, y: icon.minY - 0.5)))
            }
        }
    }

    /// The sidebar row and the switcher's card take the symbol from here. The
    /// card has no override.
    @Test
    func a_tab_on_a_markdown_file_has_the_document_icon() {
        let document = Pane(projectPath: "/tmp", projectID: UUID(), markdown: "/tmp/a.md")
        let shell = Pane(projectPath: "/tmp", projectID: UUID())
        let tree = SplitNode.split(SplitBranch(
            id: UUID(),
            direction: .horizontal,
            ratio: 0.5,
            first: .pane(document),
            second: .pane(shell)
        ))
        func symbol(focused: Pane, override: String? = nil, preference: String = "terminal") -> String {
            TabGlyph.symbol(
                for: TerminalTab(id: UUID(), splitRoot: tree, focusedPaneID: focused.id), override: override, preference: preference
            )
        }
        #expect(symbol(focused: document) == "doc.text")
        #expect(symbol(focused: shell) == "terminal")
        #expect(symbol(focused: document, override: PinnedTabs.iconSymbol) == PinnedTabs.iconSymbol)
        #expect(symbol(focused: document, preference: Preferences.noIcon) == Preferences.noIcon)
    }
}
