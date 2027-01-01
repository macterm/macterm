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
            let text = NSAttributedString(string: letter, attributes: [
                .font: font,
                .foregroundColor: TerminalThemeCatalog.color(rgb: colors.foreground).withNumbers(in: space),
            ])
            text.draw(at: letterOrigin(width: text.size().width, in: tileRect))
            NSColor.separatorColor.setStroke()
            tile.lineWidth = 1
            tile.stroke()
            return true
        }
        image.alignmentRect = alignmentRect
        return image
    }

    /// The origin that puts the letter in the middle of `bounds`, by the
    /// height of the capital and not of the line, which has space for
    /// descenders.
    static func letterOrigin(width: CGFloat, in bounds: NSRect) -> NSPoint {
        let baseline = bounds.midY - font.capHeight / 2
        return NSPoint(x: bounds.midX - width / 2, y: baseline + font.descender)
    }
}
