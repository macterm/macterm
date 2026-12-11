import AppKit
import SwiftUI
import Testing

/// The pixels of a SwiftUI view, drawn with `ImageRenderer` in one color
/// scheme, on white in light and on black in dark.
struct ViewPixels {
    let width: Int
    let height: Int
    /// The red, green and blue (0 to 1) of each pixel, one after the other.
    let channels: [CGFloat]

    @MainActor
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
        var channels: [CGFloat] = []
        for y in 0 ..< rep.pixelsHigh {
            for x in 0 ..< rep.pixelsWide {
                let color = try #require(rep.colorAt(x: x, y: y))
                channels += [color.redComponent, color.greenComponent, color.blueComponent]
            }
        }
        self.channels = channels
    }

    /// The largest difference of one channel of one pixel, or 1 when the
    /// sizes are not the same. The edges of an SF Symbol change by 1/255
    /// from one drawing to the next, so a check of a color asks for a
    /// difference below about 0.02, not for equal pixels.
    func difference(from other: ViewPixels) -> CGFloat {
        guard width == other.width, height == other.height else { return 1 }
        return zip(channels, other.channels).map { abs($0 - $1) }.max() ?? 0
    }

    private var grays: [CGFloat] {
        stride(from: 0, to: channels.count, by: 3).map { (channels[$0] + channels[$0 + 1] + channels[$0 + 2]) / 3 }
    }

    /// The gray of the darkest pixel: the ink of text on white.
    var darkest: CGFloat { grays.min() ?? 1 }
    /// The gray of the brightest pixel: the ink of text on black.
    var brightest: CGFloat { grays.max() ?? 0 }
}
