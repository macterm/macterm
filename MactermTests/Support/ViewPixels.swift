import AppKit
import SwiftUI
import Testing

/// The pixels of a SwiftUI view, drawn with `ImageRenderer` in one color
/// scheme, on white in light and on black in dark.
@MainActor
struct ViewPixels: Equatable {
    let width: Int
    let height: Int
    let bytes: Data
    /// The gray (0 to 1) of each pixel.
    let grays: [CGFloat]

    init(of view: some View, scheme: ColorScheme) throws {
        let renderer = ImageRenderer(content: view
            .background(scheme == .light ? Color.white : Color.black)
            .environment(\.colorScheme, scheme))
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let rep = try #require(image.tiffRepresentation
            .flatMap(NSBitmapImageRep.init(data:))?
            .converting(to: .sRGB, renderingIntent: .default))
        width = rep.pixelsWide
        height = rep.pixelsHigh
        bytes = try Data(bytes: #require(rep.bitmapData), count: rep.bytesPerRow * rep.pixelsHigh)
        var grays: [CGFloat] = []
        for y in 0 ..< rep.pixelsHigh {
            for x in 0 ..< rep.pixelsWide {
                if let color = rep.colorAt(x: x, y: y) {
                    grays.append((color.redComponent + color.greenComponent + color.blueComponent) / 3)
                }
            }
        }
        self.grays = grays
    }

    static func == (lhs: ViewPixels, rhs: ViewPixels) -> Bool {
        lhs.width == rhs.width && lhs.height == rhs.height && lhs.bytes == rhs.bytes
    }

    /// The gray of the darkest pixel: the ink of text on white.
    var darkest: CGFloat { grays.min() ?? 1 }
    /// The gray of the brightest pixel: the ink of text on black.
    var brightest: CGFloat { grays.max() ?? 0 }
}
