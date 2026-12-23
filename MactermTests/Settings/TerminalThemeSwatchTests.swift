import AppKit
@testable import Macterm
import Testing

@MainActor
struct TerminalThemeSwatchTests {
    /// The sRGB pixel at `point` of the swatch, drawn in `appearance`.
    private func pixel(_ image: NSImage, at point: NSPoint, in appearance: NSAppearance.Name) throws -> UInt32 {
        let size = TerminalThemeSwatch.size
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )?.retagging(with: .sRGB))
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
            image.draw(in: NSRect(origin: .zero, size: size))
        }
        NSGraphicsContext.restoreGraphicsState()
        let color = try #require(bitmap.colorAt(x: Int(point.x), y: Int(size.height) - 1 - Int(point.y)))
        let components = [color.redComponent, color.greenComponent, color.blueComponent]
        return components.reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
    }

    /// The tile and each bar have the theme's own colors, the same in light
    /// and dark mode.
    @Test
    func the_colors_are_the_same_in_light_and_dark_mode() throws {
        let colors = TerminalThemeCatalog.Colors(
            background: 0x21222C,
            palette: [0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD]
        )
        let image = TerminalThemeSwatch.image(colors)
        let bounds = NSRect(origin: .zero, size: TerminalThemeSwatch.size)
        let points = [NSPoint(x: 3, y: bounds.midY)] + TerminalThemeSwatch.barFrames(in: bounds)
            .map { NSPoint(x: $0.midX, y: $0.midY) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let drawn = try points.map { try pixel(image, at: $0, in: appearance) }
            #expect(drawn == [colors.background] + colors.palette, "\(appearance.rawValue)")
        }
    }
}
