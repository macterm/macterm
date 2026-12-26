import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The pictures of a tab in the sidebar's hover card and in the tab switcher
/// (`PaneMosaic`, issue 1136): the card draws each pane's background at the
/// window opacity, one time, and the switcher stays opaque.
@MainActor
struct PaneMosaicTests {
    /// A pane's background in the tests: white.
    private static let paneColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    /// A frame as the renderer writes it, with no fill: the left half has
    /// unpainted cells (alpha 0), the right half has cells that a program
    /// painted red at `painted` alpha (`background-opacity-cells`).
    static func frame(width: Int = 40, height: Int = 20, painted: CGFloat) -> NSImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: painted))
        ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return NSImage(cgImage: ctx.makeImage()!, size: CGSize(width: width, height: height))
    }

    /// The mosaic of `node` with `frame` as the stored picture of each pane,
    /// as a card draws it (80 x 40 pt, 8 pt of padding), rendered with its
    /// alpha.
    private func render(
        frame: NSImage, opacity: CGFloat, paneFill: Bool = false, node: SplitNode? = nil
    ) throws -> NSBitmapImageRep {
        let state = TestModel.appState()
        let node = node ?? .pane(Pane(projectPath: "/tmp", projectID: UUID()))
        for pane in node.allPanes() {
            var preview = PanePreview(image: frame, background: Self.paneColor, aspectRatio: 2, frame: 1)
            preview.paneFill = paneFill
            state.tabCycler.store(preview, for: pane.id)
        }
        let view = PaneMosaic(node: node, fillsSafeArea: true, backgroundOpacity: opacity, dividerColor: .black)
            .frame(width: 80, height: 40)
            .safeAreaPadding(8)
            .environment(state)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 96, height: 56)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// The color at a point of the view (top-left origin, in points).
    private func color(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) throws -> NSColor {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        return try #require(rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
    }

    @Test
    func the_card_draws_the_background_at_the_opacity_one_time() throws {
        let rep = try render(frame: Self.frame(painted: 0.5), opacity: 0.5)
        // An unpainted cell, a painted cell and the padding all let through
        // what is behind the card as the window does: alpha 0.5, not 0.75.
        let unpainted = try color(rep, 28, 28)
        let painted = try color(rep, 68, 28)
        #expect(abs(unpainted.alphaComponent - 0.5) < 0.03)
        #expect(abs(painted.alphaComponent - 0.5) < 0.03)
        // The padding at each edge and at a corner.
        for (x, y) in [(3.0, 28.0), (92.0, 28.0), (48.0, 3.0), (48.0, 52.0), (3.0, 3.0), (92.0, 52.0)] {
            #expect(try abs(color(rep, x, y).alphaComponent - 0.5) < 0.03, "padding at \(x), \(y)")
        }
        // The painted cell keeps its own color: no white under it. (The
        // profile of the bitmap moves pure red a little.)
        #expect(painted.greenComponent < 0.25)
        #expect(unpainted.greenComponent > 0.95)
    }

    @Test
    func a_split_tab_has_its_gap_and_one_fill_under_each_pane() throws {
        let tree = build(H(pane("a"), pane("b"))).tree
        let rep = try render(frame: Self.frame(painted: 0.5), opacity: 0.5, node: tree)
        // Each pane is 39 x 40 pt; its picture fills the top 19.5 pt, and its
        // own fill the rest, at the opacity.
        for (x, y) in [(12.0, 14.0), (12.0, 40.0), (60.0, 14.0), (60.0, 40.0), (20.0, 3.0)] {
            #expect(try abs(color(rep, x, y).alphaComponent - 0.5) < 0.03, "pane at \(x), \(y)")
        }
        // The gap between them has the divider's color.
        let gap = try color(rep, 48, 40)
        #expect(gap.alphaComponent > 0.95)
        #expect(gap.greenComponent < 0.05)
    }

    @Test
    func at_full_opacity_and_for_the_switcher_the_card_is_opaque() throws {
        let rep = try render(frame: Self.frame(painted: 1), opacity: 1)
        for (x, y) in [(28.0, 28.0), (68.0, 28.0), (3.0, 28.0)] {
            #expect(try color(rep, x, y).alphaComponent > 0.99)
        }
    }

    @Test
    func an_opaque_pane_fill_stays_opaque() throws {
        let rep = try render(frame: Self.frame(painted: 1), opacity: 0.5, paneFill: true)
        #expect(try color(rep, 28, 28).alphaComponent > 0.99)
        #expect(try color(rep, 3, 28).alphaComponent > 0.99)
    }
}
