import AppKit

/// The swatch in front of each name of the theme menus (`TerminalThemePopUp`):
/// a tile of menu icon size in the theme's background color, with a letter in
/// its text color (Ethan, issue 1132).
///
/// The colors are the theme's own, the same in light and dark mode, in the
/// color space of the Display P3 setting, as in the terminal. The thin
/// border is the system separator color, so a theme with the background of
/// the menu still has an edge.
///
/// The middle of the tile is about 0.5 pt above the middle of the lowercase
/// letters of the name (the x-height), which are most of each name: there it
/// looks centered (UI reviews 1180 and 1200). A menu row and the closed button
/// center the image on the line of the title, whose middle is higher, so the
/// tile goes lower in each:
/// - A menu row centers the whole image: the image is `menuDrop` × 2 taller
///   than the tile, with the tile at its bottom.
/// - The closed button centers the image's alignment rect, `buttonDrop` above
///   the tile, and puts the title after it: the rect is `buttonGap` wider than
///   the tile, so the gap to the name is the same as in a menu row.
///
/// A menu row does not read the alignment rect. Both were measured in a
/// render of a real pop-up button and its open menu on macOS 27.
///
/// The image draws only when AppKit shows it (a drawing handler), so a menu
/// of more than 1000 themes costs no drawing for the items that are not on screen.
/// It has no accessibility description, so VoiceOver reads the name of the
/// item only.
///
/// The letter is one glyph, found one time (`Glyph`). The handler makes no
/// font and no string. A handler that made the font and measured a string at
/// each draw stopped the app in a fast scroll of the open menu: the text
/// engine threw on a nil value in the attributes of the string (issue 1582).
enum TerminalThemeSwatch {
    static let tileSize = NSSize(width: 16, height: 16)
    static let menuDrop: CGFloat = 1
    static let buttonDrop: CGFloat = 1
    static let buttonGap: CGFloat = 5
    static let cornerRadius: CGFloat = 4
    static let letter = "A"
    static var font: NSFont {
        .monospacedSystemFont(ofSize: 11, weight: .bold)
    }

    /// The size of the image: the tile and the space above it.
    static let size = NSSize(width: tileSize.width, height: tileSize.height + 2 * menuDrop)
    /// The tile in the image.
    static let tileRect = NSRect(origin: .zero, size: tileSize)
    /// The rect that the closed button centers and puts the title after.
    static let alignmentRect = NSRect(
        x: 0,
        y: buttonDrop,
        width: tileSize.width + buttonGap,
        height: tileSize.height
    )

    static func image(_ colors: TerminalThemeCatalog.Colors, in space: NSColorSpace = .sRGB) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            let tile = NSBezierPath(
                roundedRect: tileRect.insetBy(dx: 0.5, dy: 0.5),
                xRadius: cornerRadius - 0.5,
                yRadius: cornerRadius - 0.5
            )
            TerminalThemeCatalog.color(rgb: colors.background).withNumbers(in: space).setFill()
            tile.fill()
            TerminalThemeCatalog.color(rgb: colors.foreground).withNumbers(in: space).setFill()
            Glyph.letter.draw()
            NSColor.separatorColor.setStroke()
            tile.lineWidth = 1
            tile.stroke()
            return true
        }
        image.alignmentRect = alignmentRect
        return image
    }

    /// The glyph of `letter` in `font`, with its place in the tile, found one
    /// time. A draw gives the glyph and the stored font to Core Text in the
    /// current fill color, so the pixels are those of a drawn string.
    ///
    /// It is `@unchecked Sendable` because of the `CTFont`, which is immutable
    /// and safe to use from any thread.
    struct Glyph: @unchecked Sendable {
        let font: CTFont
        let glyph: CGGlyph
        /// The start of the baseline in `tileRect`.
        let position: CGPoint

        static let letter: Glyph = {
            let nsFont = TerminalThemeSwatch.font
            let font = nsFont as CTFont
            var characters = Array(TerminalThemeSwatch.letter.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count)
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advance, 1)
            let position = baseline(width: advance.width, font: nsFont, in: tileRect)
            return Glyph(font: font, glyph: glyphs[0], position: position)
        }()

        /// Draws the glyph in the tile, in the current fill color.
        func draw() {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            var glyph = glyph
            var position = position
            // The graphics state does not hold the text matrix.
            let textMatrix = context.textMatrix
            context.textMatrix = .identity
            CTFontDrawGlyphs(font, &glyph, &position, 1, context)
            context.textMatrix = textMatrix
        }
    }

    /// The start of the baseline of a letter `width` wide in `bounds`, at the
    /// place where the string draw of UI reviews 1180 and 1200 put it.
    ///
    /// That draw put the bottom of its line at
    /// `bounds.midY - capHeight / 2 + descender`. The text engine puts the
    /// baseline above the bottom of the line by the descent, rounded up to a
    /// whole point.
    static func baseline(width: CGFloat, font: NSFont, in bounds: NSRect) -> CGPoint {
        let lineBottom = bounds.midY - font.capHeight / 2 + font.descender
        return CGPoint(x: bounds.midX - width / 2, y: lineBottom + (-font.descender).rounded(.up))
    }
}
