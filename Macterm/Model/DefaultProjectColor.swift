import AppKit
import SwiftUI

/// The color of the folder icon of each project with no color of its own
/// (`Preferences.defaultProjectColor`, Settings → Appearance → Sidebar).
///
/// It colors the folder only: the tabs of a project with no color stay gray.
/// The raw value is stored, and a color has the raw value of its
/// `ProjectColor`.
enum DefaultProjectColor: String, CaseIterable, Identifiable, PreferenceValue {
    /// The accent color that macOS gives Macterm.
    case system
    /// Each new project gets the least used color (`ProjectColor.leastUsed`)
    /// as its own. A project with no color looks as with `system`.
    case random
    case blue
    case purple
    case pink
    case red
    case orange
    case yellow
    case green
    case graphite

    var id: String { rawValue }

    /// The fixed color, or nil for `system` and `random`.
    var color: ProjectColor? { ProjectColor(rawValue: rawValue) }

    /// The color of a project's folder icon: the project's own color, else
    /// the fixed default color. Nil for the accent color of the system.
    func folderColor(own: ProjectColor?, onProminentSelection: Bool) -> Color? {
        (own ?? color)?.iconColor(onProminentSelection: onProminentSelection)
    }

    var displayName: String {
        switch self {
        case .system: String(
                localized: "System",
                comment: "A choice in Settings that follows macOS: its language or its accent color"
            )
        case .random: String(localized: "Random", comment: "Default project color: each new project gets a different color")
        default: color?.displayName ?? rawValue
        }
    }

    static let swatchSize: CGFloat = 16
    /// Clear space after the circle. The closed pop-up button puts the name
    /// right after the image.
    static let swatchGap: CGFloat = 2

    /// The circle of the choice in Settings. `random` has a sector of each
    /// color, as Multicolor has in System Settings. The white ring keeps the
    /// swatch visible on the highlight of the menu, which has the accent color
    /// (ui-review 1471).
    @MainActor
    var swatch: NSImage {
        let colors: [NSColor] = switch self {
        case .system: [.controlAccentColor]
        case .random: ProjectColor.choices.filter { $0 != .graphite }.map(\.nsColor)
        default: color.map { [$0.nsColor] } ?? []
        }
        return NSImage(size: NSSize(width: Self.swatchSize + Self.swatchGap, height: Self.swatchSize), flipped: false) { _ in
            let rect = NSRect(x: 0, y: 0, width: Self.swatchSize, height: Self.swatchSize).insetBy(dx: 0.5, dy: 0.5)
            let center = NSPoint(x: rect.midX, y: rect.midY)
            let angle = 360 / CGFloat(colors.count)
            for (index, color) in colors.enumerated() {
                color.setFill()
                guard colors.count > 1 else {
                    NSBezierPath(ovalIn: rect).fill()
                    break
                }
                let sector = NSBezierPath()
                sector.move(to: center)
                sector.appendArc(
                    withCenter: center,
                    radius: rect.width / 2,
                    startAngle: 90 + CGFloat(index) * angle,
                    endAngle: 90 + CGFloat(index + 1) * angle
                )
                sector.close()
                sector.fill()
            }
            NSColor.white.setStroke()
            let ring = NSBezierPath(ovalIn: rect)
            ring.lineWidth = 1
            ring.stroke()
            return true
        }
    }
}
