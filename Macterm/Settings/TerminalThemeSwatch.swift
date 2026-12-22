import AppKit

/// The swatch in front of each name of the theme menus (`TerminalThemePopUp`):
/// a tile in the theme's background color with a bar for each of its palette
/// colors 1 to 6 (Ethan, issue 1132).
///
/// The colors are the theme's own, the same in light and dark mode. The thin
/// border is the system separator color, so a theme with the background of
/// the menu still has an edge.
///
/// The image draws only when AppKit shows it (a drawing handler), so a menu
/// of about 900 themes costs no drawing for the items that are not on screen.
enum TerminalThemeSwatch {
    static let size = NSSize(width: 48, height: 16)
    static let cornerRadius: CGFloat = 4
    static let barSize = NSSize(width: 5, height: 8)
    static let barSpacing: CGFloat = 2

    static func image(_ colors: TerminalThemeCatalog.Colors) -> NSImage {
        let image = NSImage(size: size, flipped: false) { bounds in
            let tile = NSBezierPath(
                roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                xRadius: cornerRadius - 0.5,
                yRadius: cornerRadius - 0.5
            )
            TerminalThemeCatalog.color(rgb: colors.background).setFill()
            tile.fill()
            for (frame, rgb) in zip(barFrames(in: bounds), colors.palette) {
                TerminalThemeCatalog.color(rgb: rgb).setFill()
                NSBezierPath(roundedRect: frame, xRadius: 1, yRadius: 1).fill()
            }
            NSColor.separatorColor.setStroke()
            tile.lineWidth = 1
            tile.stroke()
            return true
        }
        // VoiceOver reads the name of the item only.
        image.accessibilityDescription = nil
        return image
    }

    /// The bars, side by side in the middle of `bounds`.
    static func barFrames(in bounds: NSRect) -> [NSRect] {
        let count = TerminalThemeCatalog.Colors.paletteIndexes.count
        let width = CGFloat(count) * barSize.width + CGFloat(count - 1) * barSpacing
        let x = bounds.midX - width / 2
        let y = bounds.midY - barSize.height / 2
        return (0 ..< count).map { index in
            NSRect(
                x: x + CGFloat(index) * (barSize.width + barSpacing),
                y: y,
                width: barSize.width,
                height: barSize.height
            )
        }
    }
}
