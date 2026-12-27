import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The pictures of a tab in the sidebar's hover card and in the tab switcher
/// (`PaneMosaic`).
@MainActor
struct PaneMosaicTests {
    /// A square opaque red picture, as of a pane that another window draws
    /// at another shape.
    private static func squareRed() -> NSImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 80, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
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
        state.tabCycler.store(PanePreview(image: Self.squareRed(), background: white, aspectRatio: 1, frame: 1), for: pane.id)
        let view = PaneMosaic(node: .pane(pane))
            .frame(width: 80, height: 40)
            .environment(state)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 80, height: 40)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        // The picture is 80 x 80 pt from the top-left corner, so the whole
        // box is red. With `.fit`, the right half was the white background.
        for (x, y) in [(4.0, 4.0), (40.0, 20.0), (76.0, 4.0), (76.0, 36.0)] {
            let pixel = try color(rep, x, y)
            #expect(pixel.redComponent > 0.9 && pixel.greenComponent < 0.25, "at \(x), \(y)")
        }
    }
}
