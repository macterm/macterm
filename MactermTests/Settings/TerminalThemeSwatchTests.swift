import AppKit
@testable import Macterm
import Testing

@MainActor
struct TerminalThemeSwatchTests {
    /// The pixels drawn at this many pixels for each point, so that the
    /// strokes of the letter fill whole pixels.
    private let scale = 4

    /// The sRGB pixels of the swatch, drawn in `appearance`, as `0xRRGGBB`, a
    /// row at a time from the top.
    private func pixels(_ image: NSImage, in appearance: NSAppearance.Name, scale: Int? = nil) throws -> [[UInt32]] {
        let scale = scale ?? self.scale
        let size = TerminalThemeSwatch.size
        let width = Int(size.width) * scale
        let height = Int(size.height) * scale
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        )?.retagging(with: .sRGB))
        bitmap.size = size
        let context = try #require(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
            image.draw(in: NSRect(origin: .zero, size: size))
        }
        NSGraphicsContext.restoreGraphicsState()
        return try (0 ..< height).map { y in
            try (0 ..< width).map { x in
                let color = try #require(bitmap.colorAt(x: x, y: y))
                let components = [color.redComponent, color.greenComponent, color.blueComponent]
                return components.reduce(0) { $0 << 8 | UInt32(($1 * 255).rounded()) }
            }
        }
    }

    /// The tile has the theme's background and the letter its text color,
    /// the same in light and dark mode.
    @Test
    func the_colors_are_the_same_in_light_and_dark_mode() throws {
        let colors = TerminalThemeCatalog.Colors(background: 0x21222C, foreground: 0xF8F8F2)
        let image = TerminalThemeSwatch.image(colors)
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let drawn = try pixels(image, in: appearance)
            // Inside the border, at the side of the letter.
            #expect(drawn[tileMiddleRow][2 * scale] == colors.background, "\(appearance.rawValue)")
            let letter = drawn.joined().count(where: { $0 == colors.foreground })
            #expect(letter > 2 * scale * scale, "\(appearance.rawValue)")
        }
    }

    /// With Display P3 colors on, the numbers of the theme are Display P3, as
    /// in the terminal: a saturated tile is brighter than its sRGB numbers.
    @Test
    func the_tile_is_in_the_color_space_of_the_setting() throws {
        let ocean = TerminalThemeCatalog.Colors(background: 0x224FBC, foreground: 0xFFFFFF)
        let drawn = try pixels(TerminalThemeSwatch.image(ocean, in: .displayP3), in: .aqua)
        let expected = try #require(
            TerminalThemeCatalog.color(rgb: ocean.background).withNumbers(in: .displayP3).usingColorSpace(.sRGB)
        )
        let pixel = drawn[tileMiddleRow][2 * scale]
        let blue = Int(pixel & 0xFF)
        #expect(abs(blue - Int((expected.blueComponent * 255).rounded())) <= 1)
        #expect(blue > 0xBC)
    }

    /// The row of the middle of the tile, which is at the bottom of the image.
    private var tileMiddleRow: Int {
        Int((TerminalThemeSwatch.size.height - TerminalThemeSwatch.tileRect.midY) * CGFloat(scale))
    }

    /// The letter is in the middle of the tile.
    @Test
    func the_letter_is_in_the_middle() throws {
        let colors = TerminalThemeCatalog.Colors(background: 0x000000, foreground: 0xFFFFFF)
        let drawn = try pixels(TerminalThemeSwatch.image(colors), in: .aqua)
        var rows: [Int] = []
        var columns: [Int] = []
        for (y, row) in drawn.enumerated() {
            for (x, pixel) in row.enumerated() where pixel == colors.foreground {
                rows.append(y)
                columns.append(x)
            }
        }
        let rowCenter = try Double(#require(rows.min()) + #require(rows.max()) + 1) / 2
        let columnCenter = try Double(#require(columns.min()) + #require(columns.max()) + 1) / 2
        #expect(abs(rowCenter - Double(tileMiddleRow)) <= Double(scale))
        #expect(abs(columnCenter - Double(TerminalThemeSwatch.tileRect.midX) * Double(scale)) <= Double(scale))
    }

    /// The image is taller than the tile, with the tile at its bottom, so a
    /// menu row puts the tile lower. The alignment rect is above the tile and
    /// wider, for the closed button.
    @Test
    func the_tile_is_at_the_bottom_of_the_image() {
        let image = TerminalThemeSwatch.image(.ghosttyDefault)
        #expect(image.size.height == TerminalThemeSwatch.tileSize.height + 2 * TerminalThemeSwatch.menuDrop)
        #expect(TerminalThemeSwatch.tileRect.minY == 0)
        #expect(image.alignmentRect == TerminalThemeSwatch.alignmentRect)
        #expect(image.alignmentRect.minY == TerminalThemeSwatch.buttonDrop)
        #expect(image.alignmentRect.width == TerminalThemeSwatch.tileSize.width + TerminalThemeSwatch.buttonGap)
    }

    /// The tile is drawn at the bottom of the image, and the space above it
    /// is empty.
    @Test
    func the_tile_is_drawn_at_the_bottom() throws {
        let colors = TerminalThemeCatalog.Colors(background: 0x21222C, foreground: 0xF8F8F2)
        let drawn = try pixels(TerminalThemeSwatch.image(colors), in: .aqua)
        let side = 2 * scale
        // 2 pt above the bottom edge, inside the border.
        #expect(drawn[drawn.count - 1 - side][side] == colors.background)
        // Above the tile.
        let space = Int(TerminalThemeSwatch.size.height - TerminalThemeSwatch.tileSize.height) * scale
        #expect(drawn[space / 2][side] != colors.background)
    }

    /// The font of `textDrawnSwatch`, made one time: a font made at each draw
    /// is what made the string draw throw.
    private let textFont = TerminalThemeSwatch.font

    /// The swatch as a string draw made it before issue 1582: the letter
    /// measured and drawn by the text engine.
    private func textDrawnSwatch(_ colors: TerminalThemeCatalog.Colors, in space: NSColorSpace) -> NSImage {
        let font = textFont
        let image = NSImage(size: TerminalThemeSwatch.size, flipped: false) { _ in
            let rect = TerminalThemeSwatch.tileRect
            let radius = TerminalThemeSwatch.cornerRadius - 0.5
            let tile = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
            TerminalThemeCatalog.color(rgb: colors.background).withNumbers(in: space).setFill()
            tile.fill()
            let text = NSAttributedString(string: TerminalThemeSwatch.letter, attributes: [
                .font: font,
                .foregroundColor: TerminalThemeCatalog.color(rgb: colors.foreground).withNumbers(in: space),
            ])
            let width = text.size().width
            let baseline = rect.midY - font.capHeight / 2
            text.draw(at: NSPoint(x: rect.midX - width / 2, y: baseline + font.descender))
            NSColor.separatorColor.setStroke()
            tile.lineWidth = 1
            tile.stroke()
            return true
        }
        image.alignmentRect = TerminalThemeSwatch.alignmentRect
        return image
    }

    /// The glyph draw has the pixels of the string draw that it replaced, at
    /// 1x, 2x and 4x, with Display P3 colors off and on, in light and dark
    /// mode.
    @Test
    func the_letter_has_the_pixels_of_a_drawn_string() throws {
        let themes = [
            TerminalThemeCatalog.Colors(background: 0x21222C, foreground: 0xF8F8F2),
            TerminalThemeCatalog.Colors(background: 0xFDF6E3, foreground: 0x657B83),
            TerminalThemeCatalog.Colors(background: 0x224FBC, foreground: 0xFF5555),
        ]
        for colors in themes {
            for space in [NSColorSpace.sRGB, .displayP3] {
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    for scale in [1, 2, 4] {
                        let drawn = try pixels(TerminalThemeSwatch.image(colors, in: space), in: appearance, scale: scale)
                        let expected = try pixels(textDrawnSwatch(colors, in: space), in: appearance, scale: scale)
                        #expect(drawn == expected, "\(colors) \(space.localizedName ?? "") \(appearance.rawValue) \(scale)x")
                    }
                }
            }
        }
    }

    /// A fast scroll of the open menu draws many swatches, each in new
    /// colors, in the image view of a menu item. The string draw of issue 1582
    /// threw in this loop within 2,000 draws in each of 4 runs of a scratch
    /// program; the glyph draw gave no exception in 600,000.
    @Test(.timeLimit(.minutes(1)))
    func many_swatches_draw() throws {
        let view = NSImageView(frame: NSRect(origin: .zero, size: TerminalThemeSwatch.size))
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        for index in 0 ..< 20000 {
            let value = UInt32(index) &* 2_654_435_761
            let colors = TerminalThemeCatalog.Colors(background: value & 0xFFFFFF, foreground: ~value & 0xFFFFFF)
            autoreleasepool {
                view.image = TerminalThemeSwatch.image(colors, in: index.isMultiple(of: 2) ? .sRGB : .displayP3)
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
        }
        #expect(TerminalThemeSwatch.Glyph.letter.glyph != 0)
    }
}
