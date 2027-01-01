import Accelerate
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
        return rects(
            in: Pixels(
                base: UnsafeRawPointer(IOSurfaceGetBaseAddress(surface)), width: width, height: height, bytesPerRow: bytesPerRow,
                minimumAlpha: max(1, minimumAlpha)
            ),
            cell: cell
        )
    }

    /// The pixels of a frame, 4 bytes for each, with the alpha as the last one.
    struct Pixels {
        let base: UnsafeRawPointer
        let width: Int
        let height: Int
        let bytesPerRow: Int
        let minimumAlpha: UInt8

        func isPainted(_ x: Int, _ y: Int) -> Bool {
            base.load(fromByteOffset: y * bytesPerRow + x * 4 + 3, as: UInt8.self) >= minimumAlpha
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

    /// The pixel rows that are read of each row of cells, at least. Paint must
    /// fill this number of them.
    private static let linesPerCell = 5

    /// The rects of a frame. It reads some lines of pixels for each row of cells,
    /// and then the lines at the edges that these find. A program that scrolls
    /// runs this for each frame, so Accelerate does the work on the pixels: it
    /// is also fast in a Debug build, where a loop over them takes 30 times as
    /// long.
    static func rects(in pixels: Pixels, cell: (width: Int, height: Int)) -> [CGRect] {
        let step = max(1, cell.height / linesPerCell)
        // The smallest paint: most of the width of a cell, and its lines. Both
        // are odd, as Accelerate needs them.
        let smallest = (width: max(1, cell.width * 3 / 4) | 1, lines: linesPerCell)
        let bands = bands(in: pixels, step: step, smallest: smallest)
        let xStep = max(1, cell.width / 4)

        /// Whether the line `y` has paint at points of each span, the ends too.
        func isPainted(_ spans: [Range<Int>], _ y: Int) -> Bool {
            spans.allSatisfy { span in
                let step = max(xStep, span.count / 16)
                return pixels.isPainted(span.upperBound - 1, y)
                    && stride(from: span.lowerBound, to: span.upperBound, by: step).allSatisfy { pixels.isPainted($0, y) }
            }
        }

        /// The first line of the later one of two bands.
        func edge(_ above: Band, _ below: Band) -> Int {
            let ending = subtract(below.spans, from: above.spans)
            if !ending.isEmpty {
                var y = above.last + 1
                while y < below.first, isPainted(ending, y) {
                    y += 1
                }
                return y
            }
            let starting = subtract(above.spans, from: below.spans)
            var y = below.first
            while y - 1 > above.last, isPainted(starting, y - 1) {
                y -= 1
            }
            return y
        }

        var result: [CGRect] = []
        var top = 0
        for (index, band) in bands.enumerated() {
            // The last lines of the frame can be after the last one that is read.
            let next = index + 1 < bands.count ? bands[index + 1] : Band(spans: [], first: pixels.height, last: pixels.height)
            let bottom = edge(band, next)
            for span in band.spans {
                result.append(CGRect(x: span.lowerBound, y: top, width: span.count, height: bottom - top))
            }
            top = bottom
        }
        return result
    }

    /// Lines with the same paint.
    private struct Band {
        /// The columns of pixels with paint, in order.
        var spans: [Range<Int>]
        /// The first and the last line that was read.
        var first: Int
        var last: Int
    }

    /// The parts of `spans` that are not in `other`. Both are in order.
    private static func subtract(_ other: [Range<Int>], from spans: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for span in spans {
            var start = span.lowerBound
            for hole in other where hole.overlaps(span) {
                if hole.lowerBound > start { result.append(start ..< hole.lowerBound) }
                start = max(start, hole.upperBound)
            }
            if start < span.upperBound { result.append(start ..< span.upperBound) }
        }
        return result
    }

    /// Each `step`th line of `pixels`, without the paint that is smaller than
    /// `smallest`, in bands.
    private static func bands(in pixels: Pixels, step: Int, smallest: (width: Int, lines: Int)) -> [Band] {
        let lines = (pixels.height + step - 1) / step
        // A border without paint, so that paint at an edge of the frame must
        // have the smallest size too.
        let border = (x: smallest.width / 2, y: smallest.lines / 2)
        let rowBytes = pixels.width + 2 * border.x
        let size = rowBytes * (lines + 2 * border.y)
        guard let paint = calloc(size, 1), let scratch = calloc(size, 1) else { return [] }
        defer {
            free(paint)
            free(scratch)
        }
        func buffer(_ data: UnsafeMutableRawPointer, width: Int, lines: Int, rowBytes: Int) -> vImage_Buffer {
            vImage_Buffer(data: data, height: vImagePixelCount(lines), width: vImagePixelCount(width), rowBytes: rowBytes)
        }
        // This thread only: the work is less than a start of other threads.
        let flags = vImage_Flags(kvImageDoNotTile)
        let firstLine = paint + border.y * rowBytes + border.x
        var source = buffer(
            UnsafeMutableRawPointer(mutating: pixels.base), width: pixels.width, lines: lines, rowBytes: pixels.bytesPerRow * step
        )
        var inner = buffer(firstLine, width: pixels.width, lines: lines, rowBytes: rowBytes)
        let isPaint = (0 ... 255).map { UInt8($0) >= pixels.minimumAlpha ? UInt8.max : 0 }
        var all = buffer(paint, width: rowBytes, lines: lines + 2 * border.y, rowBytes: rowBytes)
        var eroded = buffer(scratch, width: rowBytes, lines: lines + 2 * border.y, rowBytes: rowBytes)
        guard vImageExtractChannel_ARGB8888(&source, &inner, 3, flags) == kvImageNoError,
              vImageTableLookUp_Planar8(&inner, &inner, isPaint, flags) == kvImageNoError
        else { return [] }

        // The search for the smallest paint costs more than all the rest, and
        // the painted rows of a diff do not need it: in equal lines that are
        // high enough, each span that is wide enough stays and each narrower
        // one is removed. A narrower span is in no smallest paint, so the
        // search in the other lines finds the same without it.
        var mixed: [Range<Int>] = []
        var line = 0
        while line < lines {
            let start = firstLine + line * rowBytes
            var end = line + 1
            while end < lines, memcmp(start, firstLine + end * rowBytes, pixels.width) == 0 {
                end += 1
            }
            if end - line >= smallest.lines {
                for span in spans(in: start, count: pixels.width) where span.count < smallest.width {
                    for equal in line ..< end {
                        memset(firstLine + equal * rowBytes + span.lowerBound, 0, span.count)
                    }
                }
            } else if let last = mixed.last, last.upperBound == line {
                mixed[mixed.count - 1] = last.lowerBound ..< end
            } else {
                mixed.append(line ..< end)
            }
            line = end
        }
        // The first pass keeps the centers of the smallest paint, and the second
        // one makes them as large as the paint again. So the first one must
        // also write the lines around those of the second one, which reads them.
        let (height, width) = (vImagePixelCount(smallest.lines), vImagePixelCount(smallest.width))
        for lines in mixed {
            let count = lines.count + 2 * border.y
            var centers = buffer(scratch + lines.lowerBound * rowBytes, width: rowBytes, lines: count, rowBytes: rowBytes)
            guard vImageMin_Planar8(&all, &centers, nil, 0, vImagePixelCount(lines.lowerBound), height, width, flags) == kvImageNoError
            else { return [] }
        }
        for lines in mixed {
            let first = lines.lowerBound + border.y
            var result = buffer(paint + first * rowBytes, width: rowBytes, lines: lines.count, rowBytes: rowBytes)
            guard vImageMax_Planar8(&eroded, &result, nil, 0, vImagePixelCount(first), height, width, flags) == kvImageNoError
            else { return [] }
        }

        var bands: [Band] = []
        for line in 0 ..< lines {
            let start = firstLine + line * rowBytes
            if line > 0, memcmp(start, start - rowBytes, pixels.width) == 0 {
                bands[bands.count - 1].last = line * step
            } else {
                bands.append(Band(spans: spans(in: start, count: pixels.width), first: line * step, last: line * step))
            }
        }
        return bands
    }

    /// The ranges of a line of bytes that are not 0. Each byte is 0 or 255.
    private static func spans(in line: UnsafeMutableRawPointer, count: Int) -> [Range<Int>] {
        var spans: [Range<Int>] = []
        var x = 0
        while x < count, let start = memchr(line + x, 255, count - x) {
            let first = start - line
            let last = memchr(start, 0, count - first).map { $0 - line } ?? count
            spans.append(first ..< last)
            x = last
        }
        return spans
    }
}
