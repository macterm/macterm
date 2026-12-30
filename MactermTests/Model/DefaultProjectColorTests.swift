import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct DefaultProjectColorTests {
    @Test
    func the_choices_are_system_random_and_the_project_colors() {
        #expect(DefaultProjectColor.allCases.prefix(2) == [.system, .random])
        #expect(DefaultProjectColor.allCases.dropFirst(2).map(\.color) == ProjectColor.choices)
        #expect(DefaultProjectColor.system.color == nil)
        #expect(DefaultProjectColor.random.color == nil)
        let names = DefaultProjectColor.allCases.map(\.displayName)
        #expect(Set(names).count == names.count)
    }

    /// System shows one color, and Random shows more than one.
    @Test
    func the_system_swatch_does_not_look_like_the_random_one() throws {
        #expect(try colors(of: .system).count == 1)
        #expect(try colors(of: .graphite).count == 1)
        #expect(try colors(of: .random).count > 1)
    }

    /// The highlight of the menu has the accent color, as the System swatch.
    @Test
    func every_swatch_has_a_white_ring() throws {
        for choice in DefaultProjectColor.allCases {
            let rep = try bitmap(of: choice)
            let edge = try #require(rep.colorAt(x: 28, y: 1)?.usingColorSpace(.sRGB))
            #expect([edge.redComponent, edge.greenComponent, edge.blueComponent].allSatisfy { $0 > 0.95 }, "\(choice)")
        }
    }

    /// The selection can have the same color as the project.
    @Test
    func a_colored_icon_is_white_on_the_selected_row_of_a_focused_sidebar() {
        let white = Color(nsColor: .alternateSelectedControlTextColor)
        for color in ProjectColor.allCases {
            #expect(color.iconColor(onProminentSelection: true) == white)
            #expect(color.iconColor(onProminentSelection: false) == color.color)
            // Random gives a project a color of its own.
            #expect(DefaultProjectColor.random.folderColor(own: color, onProminentSelection: true) == white)
        }
        #expect(DefaultProjectColor.purple.folderColor(own: nil, onProminentSelection: true) == white)
        #expect(DefaultProjectColor.purple.folderColor(own: nil, onProminentSelection: false) == ProjectColor.purple.color)
        #expect(DefaultProjectColor.purple.folderColor(own: .red, onProminentSelection: false) == ProjectColor.red.color)
        #expect(DefaultProjectColor.system.folderColor(own: nil, onProminentSelection: true) == nil)
    }

    /// The colors at four points around the center of a swatch.
    private func colors(of choice: DefaultProjectColor) throws -> Set<[Int]> {
        let rep = try bitmap(of: choice)
        return try Set([(18, 18), (38, 18), (18, 38), (38, 38)].map { x, y in
            let color = try #require(rep.colorAt(x: x, y: y))
            return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        })
    }

    private func bitmap(of choice: DefaultProjectColor) throws -> NSBitmapImageRep {
        let side = 56
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let circle = NSRect(x: 0, y: 0, width: DefaultProjectColor.swatchSize, height: DefaultProjectColor.swatchSize)
        choice.swatch.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: circle, operation: .copy, fraction: 1)
        return rep
    }
}
