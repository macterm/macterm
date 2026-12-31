import CoreVideo
import Foundation
import IOSurface

/// Where the cells of a drawn terminal frame have paint of their own.
///
/// The renderer gives no color to the default background, so a cell without
/// paint has alpha 0, and one with paint has the opacity of the window or more.
/// The tint of the window goes from under the paint and from nowhere else
/// (`TintCutout`), so a place that is wrong here shows the desktop or has two
/// layers of a color.
///
/// **A doubtful place has no paint.** Two layers are hard to see, and a hole to
/// the desktop is not. So the paint must fill about a cell: the letters of a
/// cell without paint are solid pixels too, but smaller.
enum TerminalFramePaint {
    /// The painted rects of `surface` in pixels, with a top-left origin. No two
    /// of them overlap. Empty when the surface is not readable. `cell` is the
    /// size of a cell in pixels.
    static func rects(in surface: IOSurface, cell: (width: Int, height: Int), minimumAlpha: UInt8) -> [CGRect] {
        let width = IOSurfaceGetWidth(surface)
        let height = IOSurfaceGetHeight(surface)
        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        guard IOSurfaceGetPixelFormat(surface) == kCVPixelFormatType_32BGRA,
              IOSurfaceGetBytesPerElement(surface) == 4,
              width > 0, height > 0, bytesPerRow / 4 >= width,
              IOSurfaceGetAllocSize(surface) / height >= bytesPerRow
        else { return [] }
        var seed: UInt32 = 0
        guard IOSurfaceLock(surface, [.readOnly], &seed) == kIOReturnSuccess else { return [] }
        defer { IOSurfaceUnlock(surface, [.readOnly], &seed) }
        let alpha = UnsafeRawPointer(IOSurfaceGetBaseAddress(surface)) + 3
        let minimum = max(1, minimumAlpha)
        return rects(width: width, height: height, cell: cell) { x, y in
            alpha.load(fromByteOffset: y * bytesPerRow + x * 4, as: UInt8.self) >= minimum
        }
    }

    /// Where a rect of a frame shows in a view with `bounds` (y goes up). The
    /// frame starts at the top left corner of the view, also when it has another
    /// size: libghostty draws the new size later. `map` is the zoom that the
    /// layer adds to the frame (`PaneZoomController.layerMap`).
    static func rect(ofPixels pixels: CGRect, in bounds: CGRect, scale: CGFloat, map: PaneZoom.View = .identity) -> CGRect {
        let x = pixels.minX / scale * map.scaleX + map.offsetX
        let y = pixels.minY / scale * map.scaleY + map.offsetY
        let height = pixels.height / scale * map.scaleY
        return CGRect(
            x: bounds.minX + x,
            y: bounds.maxY - y - height,
            width: pixels.width / scale * map.scaleX,
            height: height
        )
    }

    /// The points in each direction that a cell has at least. The paint must
    /// cover a square of them.
    private static let pointsPerCell = 4

    /// The rects of a frame whose pixels `isPainted` tells. It reads a grid of
    /// points first, and then the pixels at the edges that the grid finds.
    static func rects(
        width: Int,
        height: Int,
        cell: (width: Int, height: Int),
        isPainted: (_ x: Int, _ y: Int) -> Bool
    ) -> [CGRect] {
        let xStep = max(1, cell.width / pointsPerCell)
        let yStep = max(1, cell.height / pointsPerCell)
        let columns = (width + xStep - 1) / xStep
        let rows = (height + yStep - 1) / yStep
        let spans = spans(columns: columns, rows: rows) { isPainted($0 * xStep, $1 * yStep) }

        // The rows of points with the same spans are one band.
        var bands: [Band] = []
        for (row, spans) in spans.enumerated() {
            if bands.last?.spans == spans {
                bands[bands.count - 1].last = row * yStep
            } else {
                bands.append(Band(spans: spans, first: row * yStep, last: row * yStep))
            }
        }

        /// The first pixel row of the later one of two bands.
        func edge(_ above: Band, _ below: Band) -> Int {
            func points(of spans: [Range<Int>], without other: [Range<Int>]) -> [Int] {
                spans.flatMap { span in
                    span.filter { column in !other.contains { $0.contains(column) } }.map { $0 * xStep }
                }
            }
            let ending = points(of: above.spans, without: below.spans)
            if !ending.isEmpty {
                var y = above.last + 1
                while y < below.first, ending.allSatisfy({ isPainted($0, y) }) {
                    y += 1
                }
                return y
            }
            let starting = points(of: below.spans, without: above.spans)
            var y = below.first
            while y - 1 > above.last, starting.allSatisfy({ isPainted($0, y - 1) }) {
                y -= 1
            }
            return y
        }

        var result: [CGRect] = []
        var top = 0
        for (index, band) in bands.enumerated() {
            let bottom: Int = if index + 1 < bands.count {
                edge(band, bands[index + 1])
            } else {
                // The last pixels are after the last point.
                edge(band, Band(spans: [], first: height, last: height))
            }
            let points = Array(stride(from: band.first, through: band.last, by: yStep))
            for span in band.spans {
                var left = span.lowerBound * xStep
                let before = left - xStep
                while left > 0, left - 1 > before, points.allSatisfy({ isPainted(left - 1, $0) }) {
                    left -= 1
                }
                var right = (span.upperBound - 1) * xStep
                let after = min(width, right + xStep)
                while right + 1 < after, points.allSatisfy({ isPainted(right + 1, $0) }) {
                    right += 1
                }
                result.append(CGRect(x: left, y: top, width: right + 1 - left, height: bottom - top))
            }
            top = bottom
        }
        return result
    }

    private struct Band {
        /// The columns of points with paint.
        var spans: [Range<Int>]
        /// The pixel rows of the first and the last points.
        var first: Int
        var last: Int
    }

    /// For each row of points, the columns that are in a painted square of
    /// `pointsPerCell` points.
    private static func spans(
        columns: Int,
        rows: Int,
        isPainted: (_ column: Int, _ row: Int) -> Bool
    ) -> [[Range<Int>]] {
        let side = pointsPerCell
        guard columns >= side, rows >= side else { return Array(repeating: [], count: rows) }
        // How many rows up to this one have paint at each column and at the
        // `side - 1` columns after it, `side` at most.
        var depth = [UInt8](repeating: 0, count: columns)
        // 1 at the first column of a painted square, in each row of the square.
        var cover = [UInt8](repeating: 0, count: columns * rows)
        // Each frame runs this for some 100,000 points, so without the checks
        // of an array.
        depth.withUnsafeMutableBufferPointer { depth in
            cover.withUnsafeMutableBufferPointer { cover in
                for row in 0 ..< rows {
                    let line = row * columns
                    var run = 0
                    for column in stride(from: columns - 1, through: 0, by: -1) {
                        run = isPainted(column, row) ? run + 1 : 0
                        depth[column] = run >= side ? min(depth[column] + 1, UInt8(side)) : 0
                        guard depth[column] == side else { continue }
                        cover[line + column] = 1
                        // The square of the row above covers the rows above.
                        guard cover[line - columns + column] == 0 else { continue }
                        for back in 1 ..< side {
                            cover[line - back * columns + column] = 1
                        }
                    }
                }
            }
        }
        return cover.withUnsafeBufferPointer { cover in
            (0 ..< rows).map { row in
                var spans: [Range<Int>] = []
                var column = 0
                while column < columns {
                    guard cover[row * columns + column] == 1 else {
                        column += 1
                        continue
                    }
                    // Two squares that touch are one span.
                    let start = column
                    var end = column + side
                    while column < columns, column <= end {
                        if cover[row * columns + column] == 1 { end = column + side }
                        column += 1
                    }
                    spans.append(start ..< end)
                }
                return spans
            }
        }
    }
}
