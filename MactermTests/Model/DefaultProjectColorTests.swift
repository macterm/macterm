import AppKit
@testable import Macterm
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

    /// The colors at four points around the center of a swatch.
    private func colors(of choice: DefaultProjectColor) throws -> Set<[Int]> {
        let side = 56
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        choice.swatch.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        return try Set([(18, 18), (38, 18), (18, 38), (38, 38)].map { x, y in
            let color = try #require(rep.colorAt(x: x, y: y))
            return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
        })
    }
}
