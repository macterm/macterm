import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The colors of a palette row and a notice, drawn with `ImageRenderer`:
/// system colors, not the terminal theme. A disabled row is dimmer than an
/// enabled row, and the warning glyph and the failure glyph are system red.
@MainActor
struct CommandPaletteRowTests {
    /// The pixels of `view`, drawn in the light appearance on white.
    private static func pixels(of view: some View) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view
            .frame(width: 360)
            .background(Color.white)
            .environment(\.colorScheme, .light))
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        return try #require(rep.converting(to: .sRGB, renderingIntent: .default))
    }

    private static func colors(_ rep: NSBitmapImageRep) -> [NSColor] {
        var out: [NSColor] = []
        for y in 0 ..< rep.pixelsHigh {
            for x in 0 ..< rep.pixelsWide {
                if let color = rep.colorAt(x: x, y: y) { out.append(color) }
            }
        }
        return out
    }

    /// The darkest gray of a drawing: the ink of its text on white.
    private static func darkest(_ rep: NSBitmapImageRep) -> CGFloat {
        colors(rep).map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 }.min() ?? 1
    }

    /// The pixels that are clearly red: the warning glyph.
    private static func reds(_ rep: NSBitmapImageRep) -> [NSColor] {
        colors(rep).filter { $0.redComponent > 0.8 && $0.greenComponent < 0.45 && $0.blueComponent < 0.45 }
    }

    /// System red in the light appearance.
    private static var systemRed: NSColor {
        var red = NSColor.red
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            red = NSColor.systemRed.usingColorSpace(.sRGB) ?? .red
        }
        return red
    }

    private static func isSystemRed(_ color: NSColor) -> Bool {
        let red = systemRed
        return abs(color.redComponent - red.redComponent) < 0.08
            && abs(color.greenComponent - red.greenComponent) < 0.08
            && abs(color.blueComponent - red.blueComponent) < 0.08
    }

    private static func row(enabled: Bool = true, warning: String? = nil) -> CommandPaletteRow {
        CommandPaletteRow(
            item: PaletteItem(title: "Split Right", isEnabled: enabled, warning: warning, action: {}),
            isSelected: false,
            optionHeld: false
        )
    }

    @Test
    func a_disabled_row_is_dimmer_than_an_enabled_row() throws {
        let enabled = try Self.darkest(Self.pixels(of: Self.row()))
        let disabled = try Self.darkest(Self.pixels(of: Self.row(enabled: false)))
        // .primary is near black; .tertiary is about a quarter of it.
        #expect(enabled < 0.2)
        #expect(disabled > enabled + 0.3)
        #expect(disabled < 0.95)
    }

    @Test
    func the_warning_glyph_of_a_row_is_system_red() throws {
        #expect(try Self.reds(Self.pixels(of: Self.row())).isEmpty)
        let reds = try Self.reds(Self.pixels(of: Self.row(warning: "The command failed.")))
        #expect(reds.count > 20)
        #expect(reds.contains(where: Self.isSystemRed))
    }

    @Test
    func the_glyph_of_a_failure_notice_is_system_red() throws {
        let notice = PaletteNoticeView(
            notice: .failure(PaletteFailure(title: "The listing failed.", detail: "exit 1")),
            retry: {}
        )
        let reds = try Self.reds(Self.pixels(of: notice))
        #expect(reds.count > 20)
        #expect(reds.contains(where: Self.isSystemRed))
    }
}
