#if DEBUG
import AppKit
import GhosttyKit
import IOSurface

/// The debug probes of the pane zoom (design/012 §4): `pane capture` writes
/// the frame that a pane draws, and `pane hit` gives the word that
/// libghostty finds under a point. A test checks with them that a zoomed
/// picture is sharp and that a click goes to the cell that the picture
/// shows. Only a Debug build has them.
@MainActor
enum PaneProbe {
    /// The longest time that a capture waits for the pane to draw.
    static let frameTimeout: Duration = .seconds(3)
    /// A frame counts as the last one when no new frame comes for this long.
    static let quietTime: Duration = .milliseconds(150)

    struct Failure: Error {
        var code: String
        var message: String
    }

    struct Frame {
        var width: Int
        var height: Int
        /// The pixels in one point.
        var scale: Double
    }

    struct Hit {
        var text: String
        /// The left edge of the word as the picture draws it, in points from
        /// the left of the view.
        var x: Double
        /// The bottom edge of the word's row as the picture draws it, in
        /// points from the top of the view (`ghostty_text_s.tl_px_y`).
        var y: Double
    }

    /// Write the pane's next frame to `path` as a binary PPM (P6): the
    /// color bytes as the renderer wrote them, with no alpha. With
    /// `fontSize`, the pane first draws at that font size, and gets the font
    /// size of the config again after the capture. With `cell` (pixels,
    /// only with `fontSize`), each cell has that size. The zoomed picture
    /// draws the font at size × zoom in cells of zoom × the 1x cell.
    /// libghostty centers a glyph in its cell. A reference for the zoomed
    /// picture therefore needs the same cell.
    static func capture(
        _ view: GhosttyTerminalNSView,
        to path: String,
        fontSize: Double?,
        cell: (width: Int, height: Int)? = nil
    ) async throws -> Frame {
        guard let surface = view.surface, let layer = view.layer else {
            throw Failure(code: "refused", message: "The pane has no surface.")
        }
        guard cell == nil || fontSize != nil else {
            throw Failure(code: "invalid_args", message: "A cell size needs a font size.")
        }
        // A covered window draws no frame.
        let rendered = view.rendersForPreview
        view.rendersForPreview = true
        defer { view.rendersForPreview = rendered }
        if let fontSize {
            view.sendBindingAction("set_font_size:\(fontSize)")
        }
        defer { if fontSize != nil { view.sendBindingAction("reset_font_size") } }
        // The surface gets its config back after the frame is read. This
        // defer is in the function's scope, not in the `if` below.
        defer {
            if cell != nil, let config = GhosttyApp.shared.config(disabledCursor: view.isCursorDisabled) {
                ghostty_surface_update_config(surface, config)
            }
        }
        if let cell {
            try await setCell(cell, of: view, surface: surface, layer: layer)
        }
        try await waitForFrames(of: view, layer: layer)

        guard let surface = layer.contents as? IOSurface else {
            throw Failure(code: "refused", message: "The pane has no frame.")
        }
        do {
            try ppm(of: surface).write(to: URL(fileURLWithPath: path), options: .atomic)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure(code: "refused", message: "Cannot write \(path): \(EnglishErrorText.describe(error))")
        }
        let scale = Double(view.window?.backingScaleFactor ?? layer.contentsScale)
        return Frame(width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface), scale: scale)
    }

    /// The word under `point` (points, top-left origin), through the path
    /// of a mouse event: the mouse moves there, and libghostty finds the
    /// cell. The zoom of the picture applies. The mouse then leaves the
    /// pane, as when the pointer exits it.
    static func hit(_ view: GhosttyTerminalNSView, at point: CGPoint) throws -> Hit {
        guard let surface = view.surface else {
            throw Failure(code: "refused", message: "The pane has no surface.")
        }
        ghostty_surface_mouse_pos(surface, point.x, point.y, GHOSTTY_MODS_NONE)
        defer { ghostty_surface_mouse_pos(surface, -1, -1, GHOSTTY_MODS_NONE) }
        var text = ghostty_text_s()
        guard ghostty_surface_quicklook_word(surface, &text) else {
            throw Failure(code: "not_found", message: "No text is under the point.")
        }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let bytes = text.text, text.text_len > 0 else {
            throw Failure(code: "not_found", message: "No text is under the point.")
        }
        let word = String(decoding: UnsafeRawBufferPointer(start: bytes, count: Int(text.text_len)), as: UTF8.self)
        return Hit(text: word, x: text.tl_px_x, y: text.tl_px_y)
    }

    // MARK: - Private

    /// Counts the frames that libghostty sets on the layer. It sets them on
    /// the main thread (`IOSurfaceLayer.setSurface`).
    @MainActor
    private final class FrameCounter {
        var frames = 0
        var lastChange = ContinuousClock.now
    }

    /// Give the surface cells of `cell` pixels with `adjust-cell-width` and
    /// `adjust-cell-height`, as the zoomed glyph grid does
    /// (`SharedGrid.initZoomed`). The modifiers are a difference from the
    /// font's own cell, so the probe first reads that cell with both at 0.
    private static func setCell(
        _ cell: (width: Int, height: Int),
        of view: GhosttyTerminalNSView,
        surface: ghostty_surface_t,
        layer: CALayer
    ) async throws {
        func apply(_ width: Int, _ height: Int) async throws {
            guard let config = GhosttyApp.shared.config(
                withLastLayer: "adjust-cell-width = \(width)\nadjust-cell-height = \(height)\n"
            )
            else {
                throw Failure(code: "refused", message: "Cannot make the config of the cell size.")
            }
            defer { ghostty_config_free(config) }
            ghostty_surface_update_config(surface, config)
            try await waitForFrames(of: view, layer: layer)
        }
        try await apply(0, 0)
        let natural = ghostty_surface_size(surface)
        try await apply(cell.width - Int(natural.cell_width_px), cell.height - Int(natural.cell_height_px))
        let size = ghostty_surface_size(surface)
        guard Int(size.cell_width_px) == cell.width, Int(size.cell_height_px) == cell.height else {
            throw Failure(
                code: "refused",
                message: "The cell is \(size.cell_width_px)x\(size.cell_height_px) pixels, not \(cell.width)x\(cell.height)."
            )
        }
    }

    /// Ask for a frame, then wait until frames stop: a font size change
    /// can draw more than one frame.
    private static func waitForFrames(of view: GhosttyTerminalNSView, layer: CALayer) async throws {
        let counter = FrameCounter()
        let observation = layer.observe(\.contents, options: []) { _, _ in
            MainActor.assumeIsolated {
                counter.frames += 1
                counter.lastChange = .now
            }
        }
        defer { observation.invalidate() }
        if let surface = view.surface { ghostty_surface_refresh(surface) }
        let deadline = ContinuousClock.now + frameTimeout
        while counter.frames == 0 || ContinuousClock.now - counter.lastChange < quietTime {
            guard ContinuousClock.now < deadline else {
                throw Failure(code: "refused", message: "The pane drew no frame.")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// The frame as a P6 PPM. The renderer writes BGRA8 (a private detail
    /// of ghostty's macOS renderer), so another layout fails.
    private static func ppm(of surface: IOSurface) throws -> Data {
        let width = IOSurfaceGetWidth(surface)
        let height = IOSurfaceGetHeight(surface)
        guard width > 0, height > 0,
              IOSurfaceGetPixelFormat(surface) == kCVPixelFormatType_32BGRA,
              IOSurfaceGetBytesPerElement(surface) == 4
        else {
            throw Failure(code: "refused", message: "The frame is not BGRA8.")
        }
        var seed: UInt32 = 0
        guard IOSurfaceLock(surface, [.readOnly], &seed) == kIOReturnSuccess else {
            throw Failure(code: "refused", message: "Cannot read the frame.")
        }
        defer { IOSurfaceUnlock(surface, [.readOnly], &seed) }
        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        let base = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        var data = Data("P6\n\(width) \(height)\n255\n".utf8)
        var row = [UInt8](repeating: 0, count: width * 3)
        for y in 0 ..< height {
            let line = base + y * bytesPerRow
            for x in 0 ..< width {
                row[x * 3] = line[x * 4 + 2]
                row[x * 3 + 1] = line[x * 4 + 1]
                row[x * 3 + 2] = line[x * 4]
            }
            data.append(contentsOf: row)
        }
        return data
    }
}
#endif
