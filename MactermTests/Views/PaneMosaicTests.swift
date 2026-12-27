import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The pictures of a tab in the sidebar's hover card and in the tab switcher
/// (`PaneMosaic`).
@MainActor
struct PaneMosaicTests {
    /// A square opaque picture, red in its top half and blue in its bottom
    /// half, as of a pane that another window draws at another shape.
    private static func squareRedOverBlue() -> NSImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 80, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        )!
        // The origin of a context is its bottom-left corner.
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 10, width: 20, height: 10))
        return NSImage(cgImage: ctx.makeImage()!, size: CGSize(width: 20, height: 20))
    }

    /// The color at a point of the view (top-left origin, in points).
    private func color(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) throws -> NSColor {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        return try #require(rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
    }

    /// The card of a tab that another window shows: its picture has another
    /// shape than the card's box, and it fills the box (issue 1219).
    @Test
    func a_picture_of_another_shape_fills_its_box() throws {
        let state = TestModel.appState()
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        state.tabCycler.store(PanePreview(image: Self.squareRedOverBlue(), background: white, aspectRatio: 1, frame: 1), for: pane.id)
        // The mosaic is at the top of a taller view, so a part of the picture
        // that the leaf does not cut would show under it.
        let view = PaneMosaic(node: .pane(pane))
            .frame(width: 80, height: 40)
            .frame(width: 80, height: 60, alignment: .top)
            .environment(state)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 80, height: 60)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        // The picture is 80 x 80 pt from the top-left corner, so the box
        // shows its red top half only. With `.fit`, the right half was the
        // white background; centered, the bottom of the box was blue.
        for (x, y) in [(4.0, 4.0), (40.0, 20.0), (76.0, 4.0), (76.0, 36.0)] {
            let pixel = try color(rep, x, y)
            #expect(pixel.redComponent > 0.9 && pixel.blueComponent < 0.3, "at \(x), \(y)")
        }
        // The leaf cuts the rest.
        let below = try color(rep, 40, 52)
        #expect(below.redComponent < 0.5 && below.blueComponent < 0.5)
    }
}
