import AppKit

/// The swatch in front of each name of the theme menus (`TerminalThemePopUp`):
/// a tile of menu icon size in the theme's background color, with a letter in
/// its text color (Ethan, issue 1132).
///
/// The colors are the theme's own, the same in light and dark mode. The thin
/// border is the system separator color, so a theme with the background of
/// the menu still has an edge.
///
/// The image draws only when AppKit shows it (a drawing handler), so a menu
/// of about 900 themes costs no drawing for the items that are not on screen.
/// It has no accessibility description, so VoiceOver reads the name of the
/// item only.
enum TerminalThemeSwatch {
    static let size = NSSize(width: 16, height: 16)
    static let cornerRadius: CGFloat = 4
    static let letter = "A"
    static var font: NSFont {
        .monospacedSystemFont(ofSize: 11, weight: .bold)
    }

    static func image(_ colors: TerminalThemeCatalog.Colors) -> NSImage {
        NSImage(size: size, flipped: false) { bounds in
            let tile = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                xRadius: cornerRadius - 0.5,
                yRadius: cornerRadius - 0.5
            )
            TerminalThemeCatalog.color(rgb: colors.background).setFill()
            tile.fill()
            let text = NSAttributedString(string: letter, attributes: [
                .font: font,
                .foregroundColor: TerminalThemeCatalog.color(rgb: colors.foreground),
            ])
            text.draw(at: letterOrigin(width: text.size().width, in: bounds))
            NSColor.separatorColor.setStroke()
            tile.lineWidth = 1
            tile.stroke()
            return true
        }
    }

    /// The origin that puts the letter in the middle of `bounds`, by the
    /// height of the capital and not of the line, which has space for
    /// descenders.
    static func letterOrigin(width: CGFloat, in bounds: NSRect) -> NSPoint {
        let baseline = bounds.midY - font.capHeight / 2
        return NSPoint(x: bounds.midX - width / 2, y: baseline + font.descender)
    }
}
