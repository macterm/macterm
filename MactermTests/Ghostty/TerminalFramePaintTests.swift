import CoreVideo
import Foundation
import IOSurface
@testable import Macterm
import Testing

struct TerminalFramePaintTests {
    /// A frame of cells with a margin of 5 pixels, as `window-padding` leaves
    /// it. `#` is a cell with paint, `.` is an empty cell without paint, and
    /// each other letter is a glyph in a cell without paint.
    private struct Frame {
        let rows: [String]
        var cell = (width: 8, height: 17)
        let margin = 5

        var width: Int { rows[0].count * cell.width + 2 * margin }
        var height: Int { rows.count * cell.height + 2 * margin }

        func mark(_ x: Int, _ y: Int) -> Character {
            let column = (x - margin) / cell.width
            let row = (y - margin) / cell.height
            guard x >= margin, y >= margin, row < rows.count, column < rows[row].count else { return "." }
            return Array(rows[row])[column]
        }

        func isPainted(_ x: Int, _ y: Int) -> Bool {
            let (inX, inY) = ((x - margin) % cell.width, (y - margin) % cell.height)
            switch mark(x, y) {
            case "#": return true
            case ".": return false
            // Two stems and a bar, 2 pixels wide.
            case "H": return (3 ..< 14).contains(inY) && (inX == 1 || inX == 2 || inX == 5 || inX == 6 || inY == 8)
            // A bold underline through the cell, and a line of a box.
            case "_": return (14 ..< 17).contains(inY)
            case "|": return (3 ..< 6).contains(inX)
            default: return false
            }
        }

        func rects() -> [CGRect] {
            paintedRects(width: width, height: height, cell: cell, isPainted: isPainted)
        }

        /// The number of rects that cover a pixel.
        func layers(_ rects: [CGRect], _ x: Int, _ y: Int) -> Int {
            rects.count { $0.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) }
        }
    }

    /// Each pixel of a painted cell is in one rect, and no other pixel is in
    /// one: not the margin, an empty row, or a cell with only a glyph.
    @Test(arguments: [
        ["########", "########", "########"],
        // A diff: rows with paint, and an empty row between them.
        ["########", "........", "########", "########", "HH.H....", "########"],
        // Rows of different widths, and gaps in a row.
        ["####....", "########", "..##..##", "#.#.#.#.", ".#.#.#.#"],
        // A single cell, and glyphs next to paint.
        ["........", "...#....", "H##H_#|#", "HHHHHHHH", "________", "||||||||"],
        ["........", "........"],
    ], [8, 13, 17])
    func the_rects_are_the_painted_cells(rows: [String], cellWidth: Int) {
        var frame = Frame(rows: rows)
        frame.cell = (cellWidth, cellWidth * 2 + 1)
        let rects = frame.rects()
        var wrong: [String] = []
        for y in 0 ..< frame.height {
            for x in 0 ..< frame.width where frame.layers(rects, x, y) != (frame.mark(x, y) == "#" ? 1 : 0) {
                wrong.append("\(x),\(y)")
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) pixels, first \(wrong.prefix(5)), in \(rects)")
    }

    /// The smallest paint is 15 pixels wide and 5 read lines high here. Equal
    /// lines take a shorter way than lines that differ, and both ways must find
    /// the same.
    @Test(arguments: [
        ([CGRect(x: 10, y: 0, width: 15, height: 50)], true),
        ([CGRect(x: 10, y: 0, width: 14, height: 50)], false),
        ([CGRect(x: 10, y: 5, width: 40, height: 25)], true),
        ([CGRect(x: 10, y: 5, width: 40, height: 20)], false),
        // Lines with both columns and lines with one: no five of them are equal,
        // but the end of the right column is.
        ([CGRect(x: 0, y: 0, width: 20, height: 35), CGRect(x: 40, y: 20, width: 20, height: 55)], true),
    ])
    func paint_counts_from_the_smallest_size_up(columns: [CGRect], isPaint: Bool) {
        let rects = paintedRects(width: 80, height: 75, cell: (20, 25)) { x, y in
            columns.contains { $0.contains(CGPoint(x: x, y: y)) }
        }
        var wrong: [String] = []
        for y in 0 ..< 75 {
            for x in 0 ..< 80 {
                let point = CGPoint(x: x, y: y)
                let count = rects.count { $0.contains(point) }
                if count != (isPaint && columns.contains { $0.contains(point) } ? 1 : 0) { wrong.append("\(x),\(y)") }
            }
        }
        #expect(wrong.isEmpty, "\(wrong.count) pixels, first \(wrong.prefix(5)), in \(rects)")
    }

    /// Paint up to each edge of the frame leaves no edge open, also when the
    /// size is no multiple of a cell.
    @Test
    func paint_goes_up_to_the_edges_of_the_frame() {
        let rects = paintedRects(width: 101, height: 67, cell: (8, 17)) { _, _ in true }
        #expect(rects == [CGRect(x: 0, y: 0, width: 101, height: 67)])
    }

    /// A pane that changes its size shows its last frame at its top left corner
    /// until the next one comes.
    @Test
    func a_frame_stays_at_the_top_left_corner_of_its_pane() {
        let pixels = CGRect(x: 8, y: 20, width: 600, height: 400)
        for size in [CGSize(width: 320, height: 220), CGSize(width: 420, height: 270), CGSize(width: 160, height: 120)] {
            let rect = TerminalFramePaint.rect(ofPixels: pixels, in: CGRect(origin: .zero, size: size), scale: 2)
            #expect(rect == CGRect(x: 4, y: size.height - 210, width: 300, height: 200))
        }
    }

    /// A pinch moves the frame on the layer, and the paint goes with it.
    @Test
    func the_paint_goes_with_the_zoom_of_the_layer() {
        let map = PaneZoom.View(scaleX: 2, scaleY: 3, offsetX: -10, offsetY: -20)
        let rect = TerminalFramePaint.rect(
            ofPixels: CGRect(x: 8, y: 20, width: 100, height: 40), in: CGRect(x: 0, y: 0, width: 320, height: 220),
            scale: 2, map: map
        )
        // From the top: 20 / 2 * 3 - 20 = 10, and 40 / 2 * 3 = 60 high.
        #expect(rect == CGRect(x: -2, y: 150, width: 100, height: 60))
    }

    /// The paint is told by its alpha: a cell at the opacity of the window has
    /// paint, and a cell at alpha 0 has none.
    @Test
    func the_rects_come_from_the_alpha_of_a_surface() throws {
        let painted = CGRect(x: 60, y: 30, width: 80, height: 40)
        let surface = try #require(IOSurfaceCreate([
            kIOSurfaceWidth: 200,
            kIOSurfaceHeight: 100,
            kIOSurfaceBytesPerElement: 4,
            kIOSurfacePixelFormat: kCVPixelFormatType_32BGRA,
        ] as CFDictionary))
        #expect(IOSurfaceLock(surface, [], nil) == kIOReturnSuccess)
        let base = IOSurfaceGetBaseAddress(surface)
        for y in 0 ..< 100 {
            for x in 0 ..< 200 {
                let alpha: UInt8 = painted.contains(CGPoint(x: x, y: y)) ? 229 : 0
                base.storeBytes(of: alpha, toByteOffset: y * IOSurfaceGetBytesPerRow(surface) + x * 4 + 3, as: UInt8.self)
            }
        }
        #expect(IOSurfaceUnlock(surface, [], nil) == kIOReturnSuccess)

        let minimum = AdaptiveTerminalBackgroundDetector.minimumPaintedAlpha(windowOpacity: 0.9)
        #expect(TerminalFramePaint.rects(in: surface, cell: (8, 16), minimumAlpha: minimum) == [painted])
        #expect(TerminalFramePaint.rects(in: surface, cell: (8, 16), minimumAlpha: 240).isEmpty)
    }
}

/// The rects of a frame that has paint where `isPainted` says so.
private func paintedRects(
    width: Int, height: Int, cell: (width: Int, height: Int), isPainted: (_ x: Int, _ y: Int) -> Bool
) -> [CGRect] {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0 ..< height {
        for x in 0 ..< width where isPainted(x, y) {
            bytes[(y * width + x) * 4 + 3] = 204
        }
    }
    return bytes.withUnsafeBytes { bytes in
        guard let base = bytes.baseAddress else { return [] }
        return TerminalFramePaint.rects(
            in: .init(base: base, width: width, height: height, bytesPerRow: width * 4, minimumAlpha: 196), cell: cell
        )
    }
}
