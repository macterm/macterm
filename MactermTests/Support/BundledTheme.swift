import AppKit
@testable import Macterm
import Testing

/// A theme that Ghostty bundles (`Macterm/Resources/ghostty/themes`, from
/// `mise run setup`), read into the colors that a live surface reports.
enum BundledTheme {
    /// Two light and two dark themes, for a check that a view does not
    /// follow the terminal theme.
    static let lightAndDark = ["Apple System Colors Light", "Catppuccin Latte", "Apple System Colors", "Dracula"]

    /// The background, the foreground and the palette of the theme `name`.
    static func colors(named name: String) throws -> GhosttyApp.ResolvedColors {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Macterm/Resources/ghostty/themes/\(name)")
        var colors = GhosttyApp.ResolvedColors(palette: Array(repeating: nil, count: 256))
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "background": colors.background = hex(parts[1])
            case "foreground": colors.foreground = hex(parts[1])
            case "palette":
                let entry = parts[1].split(separator: "=", maxSplits: 1)
                if entry.count == 2, let index = Int(entry[0]), (0 ..< 256).contains(index) {
                    colors.palette[index] = hex(String(entry[1]))
                }
            default: break
            }
        }
        return colors
    }

    /// Runs `body` once with each theme in `names` as the live theme, then
    /// puts back the theme and the tint that were live before.
    @MainActor
    static func forEach(_ names: [String], _ body: (String) throws -> Void) throws {
        let previous = GhosttyApp.shared.resolvedColors
        defer { GhosttyApp.shared.adoptResolvedColors(previous) }
        // `MactermTheme.nsFg` reads the tint. A change of a tint drops the
        // tints of closed windows, so after it no tint is live.
        let window = NSWindow()
        GhosttyApp.shared.adoptAdaptiveBackgroundColor(.black, for: window)
        GhosttyApp.shared.adoptAdaptiveBackgroundColor(nil, for: window)
        #expect(GhosttyApp.shared.adaptiveBackgroundColor == nil)
        for name in names {
            try GhosttyApp.shared.adoptResolvedColors(colors(named: name))
            try body(name)
        }
    }

    static func rgb(_ rgb: GhosttyApp.ResolvedColors.RGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
    }

    private static func hex(_ text: String) -> GhosttyApp.ResolvedColors.RGB? {
        guard let value = UInt32(text.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else { return nil }
        return .init(r: UInt8(value >> 16 & 0xFF), g: UInt8(value >> 8 & 0xFF), b: UInt8(value & 0xFF))
    }
}
