import Accelerate
import AppKit
import CoreGraphics
import IOSurface
import os

private let logger = Logger(subsystem: appBundleID, category: "PanePreview")

/// A visual snapshot of one pane's contents, cheap enough to render in a
/// transient overlay (the tab switcher) and re-sampled a few times a second
/// while that overlay is up.
///
/// The picture is the rendered frame: ghostty's surface layer is an
/// `IOSurfaceLayer` whose `contents` is the last frame it drew (the same
/// handle `AdaptiveTerminalChrome` samples for the adaptive background), so a
/// thumbnail needs no renderer of our own — just a downsampled copy.
///
/// **Only a pane whose renderer is awake has one.** Measured: an inactive
/// tab's panes keep their NSView (it is pane-owned, warmed by
/// `SurfaceIncubator`) but their `layer.contents` is nil — ghostty does not
/// leave a frame parked in an occluded surface. So the switcher sets
/// `GhosttyTerminalNSView.rendersForPreview` on every pane it offers, which
/// reports the surface visible so libghostty draws it again, and samples them
/// all on a timer until the gesture commits (`AppState.beginLivePreviews`).
/// A card therefore shows its tab as it is now; the only moment it has no
/// frame is the tick or two between the wake-up and the renderer's first
/// draw, which the overlay's fade-in covers. (An earlier design sampled the
/// visible tab from the foreground poll and typeset a viewport-text fallback
/// for tabs never seen; both existed only because off-screen panes could not
/// be sampled, and went when they could.)
///
/// Under `background-default-transparent`, unpainted cells arrive at alpha 0.
/// The live previews keep the frame so, and the view that shows one draws
/// `background` under it at the window opacity
/// (`PanePreviewCapture.translucentImage`).
struct PanePreview {
    /// Downsampled copy of the pane's last rendered frame, over `background`
    /// only when the capture filled it (`fillsBackground`). nil when nothing
    /// has rendered yet.
    let image: NSImage?
    /// The pane's effective background — the card's fill either way, so an
    /// image-less card still reads as that pane's terminal.
    let background: NSColor
    /// The frame's own width/height at capture time, so a card can be shaped
    /// to what was actually captured instead of cropping it to fit.
    let aspectRatio: CGFloat?
    /// The stamp of the frame that `image` was sampled from
    /// (`GhosttyTerminalNSView.shownFrame`), or of what a document showed
    /// (`MarkdownView.pictureStamp`). The same stamp means that nothing new
    /// was drawn, so the live sampling skips the copy for a pane that sits
    /// still. nil when there is no frame.
    let frame: Int?
    /// The display's backing scale when the frame was taken. `image.size` is
    /// in pixels; divided by this it is the size the pane occupied on screen
    /// in points — what a ghost must draw it at, since the pane may have been
    /// mid-resize and smaller than the tile the model gives it.
    let pixelsPerPoint: CGFloat
    /// Whether `background` is the opaque fill that the window draws under
    /// the pane (an adaptive background, `AdaptiveTerminalChrome.paneFill`).
    /// The window draws the theme's background at the window opacity, but
    /// such a fill at full strength, so a card does too.
    var paneFill = false
    /// The rows of the cursor's cell, as parts of the picture's height from
    /// its top (0 to 1). A card keeps this row in view
    /// (`PanePicturePlacement`). Nil for a document, for a terminal that the
    /// user scrolled back, and for a terminal whose cursor libghostty did not
    /// give.
    var cursorRow: ClosedRange<CGFloat>?
    /// The videos that play on the picture of a document (issue 1309). A
    /// card plays them over their stills (`PanePreviewVideoLayer`).
    var videos: [PanePreviewVideo] = []

    init(
        image: NSImage?,
        background: NSColor,
        aspectRatio: CGFloat?,
        frame: Int? = nil,
        pixelsPerPoint: CGFloat = 1
    ) {
        self.image = image
        self.background = background
        self.aspectRatio = aspectRatio
        self.frame = frame
        self.pixelsPerPoint = pixelsPerPoint
    }

    /// `image`'s on-screen size in points, or nil without an image.
    var pointSize: CGSize? {
        image.map { CGSize(width: $0.size.width / pixelsPerPoint, height: $0.size.height / pixelsPerPoint) }
    }
}

enum PanePreviewCapture {
    /// Long edge of the stored thumbnail, in points. Cards render far smaller;
    /// the headroom keeps a 2x display sharp without holding a full frame.
    static let thumbnailLongEdge: CGFloat = 480

    /// Snapshot `pane` for display in an overlay. Main-actor and synchronous:
    /// it locks the IOSurface read-only for the length of one copy, the same
    /// way the adaptive-background sampler does, and is called per pane a few
    /// times a second while a switcher gesture is held rather than per frame.
    ///
    /// `previous` is the preview last stored for this pane: when the frame
    /// on the layer is the one it was sampled from, nothing has been drawn
    /// since and it is returned as is — the live sampling's whole cost is
    /// the copy, and a pane at rest should cost it nothing.
    ///
    /// A frame that came while the renderer slept
    /// (`GhosttyTerminalNSView.frameIsWhole`) gives a preview with no image.
    ///
    /// `longEdge` bounds the stored image; nil keeps the frame's own pixel
    /// size. `fillsBackground` paints the pane's background under the frame
    /// (Capture Pane needs an opaque image); false keeps the frame as the
    /// renderer wrote it — unpainted cells transparent, painted ones at the
    /// user's `background-opacity` — so drawn over the window's own tint it
    /// looks exactly like the live pane did. The closing-pane ghost in
    /// `AnimatedSplitView` takes both: full size, no fill, because an opaque
    /// ghost in a translucent window flashes to full opacity for the slide.
    @MainActor
    static func capture(
        _ pane: Pane,
        reusing previous: PanePreview? = nil,
        longEdge: CGFloat? = thumbnailLongEdge,
        fillsBackground: Bool = true
    ) -> PanePreview {
        capture(SurfaceRegistry.shared.preferredSurface(of: pane), reusing: previous, longEdge: longEdge, fillsBackground: fillsBackground)
    }

    /// The picture of one host's view of a pane, through its content
    /// (`PaneContent.preview`): the frame of a terminal, a bitmap of a
    /// document.
    @MainActor
    static func capture(
        _ surface: PaneSurface,
        reusing previous: PanePreview? = nil,
        longEdge: CGFloat? = thumbnailLongEdge,
        fillsBackground: Bool = true
    ) -> PanePreview {
        if let view = surface.terminal?.nsView {
            AdaptiveTerminalChrome.shared.previewWillCapture(view)
        }
        var preview = surface.content.preview(
            reusing: previous, background: background(of: surface), longEdge: longEdge, fillsBackground: fillsBackground
        )
        preview.paneFill = surface.adaptiveBackgroundColor.map { $0.alpha >= 0.999 } ?? false
        return preview
    }

    /// The last frame of a terminal view. When the frame on the layer is the
    /// one that `previous` was sampled from (`GhosttyTerminalNSView.shownFrame`),
    /// nothing was drawn since, and `previous` comes back as it is.
    @MainActor
    static func frame(
        of view: GhosttyTerminalNSView,
        reusing previous: PanePreview?,
        background: NSColor,
        longEdge: CGFloat?,
        fillsBackground: Bool
    ) -> PanePreview {
        let shown = view.shownFrame
        if let previous, previous.image != nil, previous.frame == shown, previous.background == background {
            return previous
        }
        // A frame that a sleeping renderer drew can show the old grid.
        // `TabCycler.store` keeps the last picture until a whole frame comes.
        guard view.frameIsWhole else {
            return PanePreview(image: nil, background: background, aspectRatio: nil)
        }
        let surface = view.layer?.contents as? IOSurface
        let image = surface.flatMap {
            thumbnail(
                from: $0, colorSpace: RendererFrameColorSpace.of($0),
                over: fillsBackground ? background : nil, longEdge: longEdge
            )
        }
        let aspect = image.map { $0.size.width / max($0.size.height, 1) }
        var preview = PanePreview(
            image: image,
            background: background,
            aspectRatio: aspect,
            frame: image == nil ? nil : shown,
            pixelsPerPoint: view.window?.backingScaleFactor ?? 1
        )
        // Read once for each new frame: it takes the terminal's lock.
        if image != nil { preview.cursorRow = cursorRow(of: view) }
        return preview
    }

    /// The cursor's row in `view`, as parts of its height from the top. Nil
    /// for a view that the user scrolled back: libghostty gives the cursor's
    /// place on the screen, not in the scrolled view, and a card then shows
    /// the top of what the user reads.
    @MainActor
    static func cursorRow(of view: GhosttyTerminalNSView) -> ClosedRange<CGFloat>? {
        if let bar = view.scrollbarSnapshot, bar.offset < bar.maxScrollableRow { return nil }
        guard let cell = view.cursorCellRect() else { return nil }
        return cursorRow(cell: cell, height: view.bounds.height)
    }

    /// `cell` is in the view's coordinates, whose origin is at the bottom.
    static func cursorRow(cell: NSRect, height: CGFloat) -> ClosedRange<CGFloat>? {
        guard height > 0, cell.height > 0 else { return nil }
        let top = max(0, 1 - cell.maxY / height)
        let bottom = min(1, 1 - cell.minY / height)
        return top <= bottom ? top ... bottom : nil
    }

    /// The background that a picture of `surface` gets now: the pane's own.
    /// This is the fill of the pane with no transparency, else the color of the
    /// program in it (a program that paints at the window opacity gets no fill), else
    /// the theme's background. Never the tint of a window (`MactermTheme.nsBg`):
    /// with a dark program in the shown tab, the card of each other tab was
    /// dark too, and its text could not be read (issue 1378).
    @MainActor
    static func background(of surface: PaneSurface) -> NSColor {
        surface.adaptiveBackgroundColor.flatMap { NSColor(cgColor: $0)?.withAlphaComponent(1) }
            ?? surface.terminal?.nsView.flatMap { AdaptiveTerminalChrome.shared.programBackground(of: $0) }
            ?? MactermTheme.nsConfiguredBg
    }

    /// The picture of `preview` for a card (the tab switcher's, the sidebar's
    /// hover card): `preview.image`, taken with no fill, over the pane's
    /// background at the window `opacity`, as the window shows the pane over what is behind it.
    ///
    /// A cell that a program painted already has the window opacity
    /// (`background-opacity-cells`, on in Macterm's defaults), and it must not
    /// get the opacity again (issue 1136). So only a pixel whose alpha is
    /// below the opacity (an unpainted cell, or the edge of a glyph on one)
    /// gets the background. A pixel at the opacity or above stays as it is: a
    /// painted cell, an opaque cell, the body of a glyph. In the window, the
    /// tint is also under a painted cell, unless adaptive background cut it
    /// (`AdaptiveTerminalChrome.paintRegion`), so there such a cell is a
    /// little stronger than in the card.
    ///
    /// Nil at full opacity, for an opaque pane fill (`PanePreview.paneFill`)
    /// and with no image: the card then draws the image on the opaque
    /// background.
    static func translucentImage(of preview: PanePreview, opacity: CGFloat) -> NSImage? {
        guard opacity < 0.999, !preview.paneFill, let image = preview.image,
              let frame = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        let (width, height) = (frame.width, frame.height)
        let space = frame.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard let space, width > 0, height > 0, let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        ),
            let data = ctx.data
        else { return nil }
        ctx.draw(frame, in: CGRect(x: 0, y: 0, width: width, height: height))

        let level = Double(max(0, min(1, opacity)))
        let color = NSColorSpace(cgColorSpace: space).flatMap { preview.background.usingColorSpace($0) } ?? preview.background
        // The background at the opacity, premultiplied, in 0...255.
        let strength = level * Double(color.alphaComponent) * 255
        let fill = [color.blueComponent, color.greenComponent, color.redComponent, 1].map {
            UInt8(max(0, min(255, (Double($0) * strength).rounded())))
        }
        // A painted cell has the opacity exactly; one step under it allows
        // for rounding.
        let painted = Int((level * 255).rounded()) - 1
        guard underlay(fill, below: painted, in: data, width: width, height: height) else { return nil }
        guard let out = ctx.makeImage() else { return nil }
        return NSImage(cgImage: out, size: image.size)
    }

    /// Put `fill` (premultiplied BGRA) under each pixel of `pixels` whose
    /// alpha is less than `painted`. `pixels` is premultiplied BGRA with no
    /// padding between the rows. False when vImage refuses the work.
    ///
    /// vImage does the work, not a loop over the pixels. A card needs this for
    /// each new frame of its pane, and in a Debug build the loop took 34 ms
    /// for one picture: the switcher used a core with 4 panes that print (UI
    /// review 1363).
    private static func underlay(
        _ fill: [UInt8], below painted: Int, in pixels: UnsafeMutableRawPointer, width: Int, height: Int
    ) -> Bool {
        let count = width * height
        let flags = vImage_Flags(kvImageNoFlags)
        func buffer(_ data: UnsafeMutableRawPointer, bytesPerPixel: Int) -> vImage_Buffer {
            vImage_Buffer(
                data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * bytesPerPixel
            )
        }
        // The alpha, the 4 channels of the layer under the picture, then that
        // layer in one buffer.
        let scratch = UnsafeMutableRawPointer.allocate(byteCount: count * 9, alignment: 64)
        defer { scratch.deallocate() }
        var picture = buffer(pixels, bytesPerPixel: 4)
        var alpha = buffer(scratch, bytesPerPixel: 1)
        var channels = (1 ... 4).map { buffer(scratch + $0 * count, bytesPerPixel: 1) }
        var under = buffer(scratch + 5 * count, bytesPerPixel: 4)

        guard vImageExtractChannel_ARGB8888(&picture, &alpha, 3, flags) == kvImageNoError else { return false }
        for index in channels.indices {
            // The fill for an alpha below `painted`, and nothing for the rest.
            let table = (0 ..< 256).map { $0 < painted ? fill[index] : 0 }
            guard vImageTableLookUp_Planar8(&alpha, &channels[index], table, flags) == kvImageNoError else { return false }
        }
        return vImageConvert_Planar8toARGB8888(&channels[0], &channels[1], &channels[2], &channels[3], &under, flags) == kvImageNoError
            && vImagePremultipliedAlphaBlend_BGRA8888(&picture, &under, &picture, flags) == kvImageNoError
    }

    /// A preview of a bitmap that AppKit drew, such as a document
    /// (`MarkdownView.picture`). The view draws no background, so
    /// `background` goes under it, as under a frame. `frame` is the stamp of
    /// what the bitmap shows.
    static func preview(
        of rep: NSBitmapImageRep, background: NSColor, fillsBackground: Bool, longEdge: CGFloat?, frame: Int?
    ) -> PanePreview {
        let pixels = CGSize(width: CGFloat(rep.pixelsWide), height: CGFloat(rep.pixelsHigh))
        // The bitmap has the size of the view in points.
        let scale = rep.size.width > 0 ? pixels.width / rep.size.width : 1
        let shrink = longEdge.map { min(1, $0 * scale / max(pixels.width, pixels.height)) } ?? 1
        let size = CGSize(width: (pixels.width * shrink).rounded(), height: (pixels.height * shrink).rounded())
        let image = NSImage(size: size, flipped: false) { rect in
            if fillsBackground {
                background.setFill()
                rect.fill()
            }
            rep.draw(in: rect)
            return true
        }
        return PanePreview(
            image: image,
            background: background,
            aspectRatio: size.width / max(size.height, 1),
            frame: frame,
            pixelsPerPoint: scale * shrink
        )
    }

    /// Downsample the surface's last frame over `background`.
    ///
    /// Validates the pixel format the way `AdaptiveTerminalBackgroundDetector`
    /// does and fails closed: this reads a private detail of ghostty's macOS
    /// renderer, so a layout change must degrade to the text fallback rather
    /// than misinterpret bytes.
    private static func thumbnail(
        from surface: IOSurface,
        colorSpace: NSColorSpace,
        over background: NSColor?,
        longEdge: CGFloat?
    ) -> NSImage? {
        let width = IOSurfaceGetWidth(surface)
        let height = IOSurfaceGetHeight(surface)
        guard width > 0, height > 0,
              IOSurfaceGetPixelFormat(surface) == kCVPixelFormatType_32BGRA,
              IOSurfaceGetBytesPerElement(surface) == 4,
              let cgColorSpace = colorSpace.cgColorSpace
        else {
            logger.debug("thumbnail: unexpected surface layout, falling back to text")
            return nil
        }

        var seed: UInt32 = 0
        guard IOSurfaceLock(surface, [.readOnly], &seed) == kIOReturnSuccess else { return nil }
        defer { IOSurfaceUnlock(surface, [.readOnly], &seed) }
        // The frame is wrapped, not copied: the provider reads the locked
        // surface memory directly and the only pixels written are the
        // thumbnail's own. `composite` draws synchronously into its own
        // context, so nothing reads through the provider after the unlock.
        // An earlier cut went through `CGContext.makeImage`, a full-frame copy
        // that at several megabytes per pane, several times a second, was
        // most of what the live sampling cost.
        let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
        guard let provider = CGDataProvider(
            dataInfo: nil,
            data: IOSurfaceGetBaseAddress(surface),
            size: bytesPerRow * height,
            releaseData: { _, _, _ in }
        ),
            let frame = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: cgColorSpace,
                // BGRA, premultiplied — what the renderer writes.
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGImageByteOrderInfo.order32Little.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        else { return nil }

        return composite(frame, over: background, colorSpace: cgColorSpace, longEdge: longEdge)
    }

    /// Scale `frame` down to `longEdge` (nil: keep its size) and paint it over
    /// the pane's background so transparent (unpainted) cells read as the
    /// terminal's own color instead of the glass behind the card — or over
    /// nothing (nil), keeping the frame's own alpha.
    private static func composite(
        _ frame: CGImage,
        over background: NSColor?,
        colorSpace: CGColorSpace,
        longEdge: CGFloat?
    ) -> NSImage? {
        let scale = longEdge.map { min(1, $0 / CGFloat(max(frame.width, frame.height))) } ?? 1
        let size = CGSize(
            width: max(1, (CGFloat(frame.width) * scale).rounded()),
            height: max(1, (CGFloat(frame.height) * scale).rounded())
        )
        guard let ctx = CGContext(
            data: nil,
            width: Int(size.width),
            height: Int(size.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                | CGImageByteOrderInfo.order32Little.rawValue
        )
        else { return nil }

        let rect = CGRect(origin: .zero, size: size)
        if let background {
            ctx.setFillColor((background.usingColorSpace(.sRGB) ?? background).cgColor)
            ctx.fill(rect)
        }
        // Medium, not high: the card shows this at a fraction of its size
        // again, and high-quality resampling of a full retina frame was the
        // other half of the live sampling's cost.
        ctx.interpolationQuality = .medium
        ctx.draw(frame, in: rect)
        guard let out = ctx.makeImage() else { return nil }
        // Point size == pixel size: the card scales it down further, and NSImage
        // needs a size for layout regardless of the display's backing scale.
        return NSImage(cgImage: out, size: size)
    }
}
