import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The pictures of a tab in the sidebar's hover card and in the tab switcher
/// (`PaneMosaic`, issues 1136 and 1360): each card draws the background of a
/// pane at the window opacity, one time.
@MainActor
struct PaneMosaicTests {
    /// A pane's background in the tests: white.
    private static let paneColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    /// A frame as the renderer writes it, with no fill: the left half has
    /// unpainted cells (alpha 0), the right half has cells that a program
    /// painted red at `painted` alpha (`background-opacity-cells`).
    static func frame(width: Int = 40, height: Int = 20, painted: CGFloat) -> NSImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        )!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: painted))
        ctx.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        return NSImage(cgImage: ctx.makeImage()!, size: CGSize(width: width, height: height))
    }

    /// The mosaic of `node` with `frame` as the stored picture of each pane,
    /// as a card draws it (80 x 40 pt, 8 pt of padding), rendered with its
    /// alpha.
    private func render(
        frame: NSImage?, opacity: CGFloat, paneFill: Bool = false, node: SplitNode? = nil, asSwitcher: Bool = false,
        appearance: NSAppearance? = nil
    ) throws -> NSBitmapImageRep {
        let state = TestModel.appState()
        let node = node ?? .pane(Pane(projectPath: "/tmp", projectID: UUID()))
        for pane in node.allPanes() where frame != nil {
            var preview = PanePreview(image: frame, background: Self.paneColor, aspectRatio: 2, frame: 1)
            preview.paneFill = paneFill
            state.tabCycler.store(preview, for: pane.id)
        }
        // The tab switcher's card has no padding.
        let mosaic = asSwitcher
            ? PaneMosaic(node: node, backgroundOpacity: opacity)
            : PaneMosaic(node: node, fillsSafeArea: true, backgroundOpacity: opacity)
        let view = mosaic
            .frame(width: 80, height: 40)
            .safeAreaPadding(asSwitcher ? 0 : 8)
            .environment(state)
        let host = NSHostingView(rootView: view)
        host.appearance = appearance
        host.frame = NSRect(x: 0, y: 0, width: 96, height: 56)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return rep
    }

    /// The color at a point of the view (top-left origin, in points).
    private func color(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) throws -> NSColor {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        return try #require(rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
    }

    @Test
    func the_card_draws_the_background_at_the_opacity_one_time() throws {
        let rep = try render(frame: Self.frame(painted: 0.5), opacity: 0.5)
        // An unpainted cell, a painted cell and the padding all let through
        // what is behind the card as the window does: alpha 0.5, not 0.75.
        let unpainted = try color(rep, 28, 28)
        let painted = try color(rep, 68, 28)
        #expect(abs(unpainted.alphaComponent - 0.5) < 0.03)
        #expect(abs(painted.alphaComponent - 0.5) < 0.03)
        // The padding at each edge and at a corner.
        for (x, y) in [(3.0, 28.0), (92.0, 28.0), (48.0, 3.0), (48.0, 52.0), (3.0, 3.0), (92.0, 52.0)] {
            #expect(try abs(color(rep, x, y).alphaComponent - 0.5) < 0.03, "padding at \(x), \(y)")
        }
        // The painted cell keeps its own color: no white under it. (The
        // profile of the bitmap moves pure red a little.)
        #expect(painted.greenComponent < 0.25)
        #expect(unpainted.greenComponent > 0.95)
    }

    @Test
    func a_split_tab_has_one_fill_under_each_pane() throws {
        let tree = build(H(pane("a"), pane("b"))).tree
        let rep = try render(frame: Self.frame(painted: 0.5), opacity: 0.5, node: tree)
        // Each pane is 39 x 40 pt; its picture fills the top 19.5 pt, and its
        // own fill the rest, at the opacity.
        for (x, y) in [(12.0, 14.0), (12.0, 40.0), (60.0, 14.0), (60.0, 40.0), (20.0, 3.0)] {
            #expect(try abs(color(rep, x, y).alphaComponent - 0.5) < 0.03, "pane at \(x), \(y)")
        }
    }

    @Test
    func at_full_opacity_the_card_is_opaque() throws {
        let rep = try render(frame: Self.frame(painted: 1), opacity: 1)
        for (x, y) in [(28.0, 28.0), (68.0, 28.0), (3.0, 28.0)] {
            #expect(try color(rep, x, y).alphaComponent > 0.99)
        }
    }

    @Test
    func at_full_opacity_the_switcher_is_opaque_under_a_frame_with_no_fill() throws {
        let tree = build(H(pane("a"), pane("b"))).tree
        let rep = try render(frame: Self.frame(painted: 0.5), opacity: 1, node: tree, asSwitcher: true)
        // Unpainted and painted cells of each pane, and the part of a pane
        // under its picture.
        for (x, y) in [(12.0, 14.0), (32.0, 14.0), (60.0, 14.0), (80.0, 14.0), (12.0, 40.0)] {
            #expect(try color(rep, x, y).alphaComponent > 0.99, "switcher at \(x), \(y)")
        }
    }

    @Test
    func the_switcher_draws_the_background_at_the_opacity_one_time() throws {
        let tree = build(H(pane("a"), pane("b"))).tree
        let rep = try render(frame: Self.frame(painted: 0.5), opacity: 0.5, node: tree, asSwitcher: true)
        // Unpainted and painted cells of each pane, and the part of a pane
        // under its picture.
        for (x, y) in [(12.0, 14.0), (32.0, 14.0), (60.0, 14.0), (80.0, 14.0), (12.0, 40.0)] {
            #expect(try abs(color(rep, x, y).alphaComponent - 0.5) < 0.03, "switcher at \(x), \(y)")
        }
    }

    /// The gap has the separator color, so that a light card shows the line
    /// between its panes (UI review 1381).
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua], [1, 0.5])
    func each_card_draws_a_separator_between_the_panes(look: NSAppearance.Name, opacity: CGFloat) throws {
        let appearance = try #require(NSAppearance(named: look))
        var separator: NSColor?
        appearance.performAsCurrentDrawingAppearance { separator = NSColor.separatorColor.usingColorSpace(.sRGB) }
        let expected = try #require(separator)
        for tree in [build(H(pane("a"), pane("b"))).tree, build(V(pane("a"), pane("b"))).tree] {
            for asSwitcher in [true, false] {
                let rep = try render(
                    frame: Self.frame(painted: 0.5), opacity: opacity, node: tree, asSwitcher: asSwitcher,
                    appearance: appearance
                )
                let gap = try color(rep, 48, 28)
                #expect(abs(gap.alphaComponent - expected.alphaComponent) < 0.03)
                #expect(abs(gap.redComponent - expected.redComponent) < 0.1)
            }
        }
    }

    /// A dark program in the shown tab tints its window. The card of another
    /// tab keeps the theme's background, and the program's own card has the
    /// program's color, also while no window shows it (issue 1378).
    @Test(arguments: [1, 0.5] as [CGFloat], [false, true])
    func each_pane_is_on_its_own_background_and_not_on_the_window_tint(opacity: CGFloat, asSwitcher: Bool) throws {
        let theme = try #require(MactermTheme.nsConfiguredBg.usingColorSpace(.sRGB))
        let tint = theme.brightnessComponent > 0.5 ? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1) : NSColor(
            srgbRed: 1,
            green: 1,
            blue: 1,
            alpha: 1
        )
        // Not the tint, so that a card that reads the tint fails here too.
        let green = NSColor(srgbRed: 0, green: 0.5, blue: 0, alpha: 1)
        let window = NSWindow()
        window.isReleasedWhenClosed = false
        let saved = Preferences.shared.adaptiveTerminalChromeEnabled
        Preferences.shared.adaptiveTerminalChromeEnabled = true
        GhosttyApp.shared.adoptAdaptiveBackgroundColor(tint, for: window)
        let plain = Pane(projectPath: "/tmp", projectID: UUID())
        let program = Pane(projectPath: "/tmp", projectID: UUID())
        defer {
            GhosttyApp.shared.forgetAdaptiveBackgroundColor(for: window)
            for pane in [plain, program] {
                SurfaceRegistry.shared.destroySurfaces(of: pane)
            }
            Preferences.shared.adaptiveTerminalChromeEnabled = saved
        }
        #expect(MactermTheme.nsBg.isVisuallyEqual(to: tint))
        // The program paints its cells at the window opacity, so its pane has
        // no opaque fill: only its detected color.
        for pane in [plain, program] {
            let terminal = try #require(SurfaceRegistry.shared.surface(for: pane, in: .incubator).terminal)
            terminal.ensureNSView().sampledDominantBackgroundColor = pane === program ? green.withAlphaComponent(0.5) : nil
        }

        for (pane, expected) in [(plain, theme), (program, green)] {
            let state = TestModel.appState()
            let preview = PanePreviewCapture.capture(pane, fillsBackground: false)
            #expect(preview.background.isVisuallyEqual(to: expected))
            #expect(!preview.paneFill)
            state.tabCycler.store(preview, for: pane.id)
            let mosaic = PaneMosaic(node: .pane(pane), fillsSafeArea: !asSwitcher, backgroundOpacity: opacity)
                .frame(width: 80, height: 40)
                .environment(state)
            let host = NSHostingView(rootView: mosaic)
            host.frame = NSRect(x: 0, y: 0, width: 80, height: 40)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let drawn = try color(rep, 40, 20)
            #expect(abs(drawn.brightnessComponent - expected.brightnessComponent) < 0.05)
            #expect(abs(drawn.alphaComponent - opacity) < 0.03)
        }

        // With the setting off, a color that is left gives nothing.
        Preferences.shared.adaptiveTerminalChromeEnabled = false
        let surface = SurfaceRegistry.shared.surface(for: program, in: .incubator)
        surface.terminal?.nsView?.sampledDominantBackgroundColor = green
        #expect(PanePreviewCapture.background(of: surface).isVisuallyEqual(to: theme))
    }

    /// The card of the switcher takes the opacity from the setting. The
    /// selection is a ring around the picture and does not tint it (UI
    /// review 1363).
    @Test(arguments: [false, true])
    func a_card_of_the_switcher_follows_the_window_opacity(isSelected: Bool) throws {
        let saved = Preferences.shared.windowOpacity
        defer { Preferences.shared.windowOpacity = saved }
        let state = TestModel.appState()
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let preview = PanePreview(image: Self.frame(painted: 0.5), background: Self.paneColor, aspectRatio: 2, frame: 1)
        state.tabCycler.store(preview, for: pane.id)
        let tab = TerminalTab(id: UUID(), splitRoot: .pane(pane), focusedPaneID: pane.id)
        for opacity in [1, 0.5] {
            Preferences.shared.windowOpacity = opacity
            let card = TabSwitcherCard(tab: tab, number: 1, isSelected: isSelected, paneAspect: 2).environment(state)
            let host = NSHostingView(rootView: card)
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            // An unpainted cell, in the left half of the preview.
            let expected = PaneMosaic.opacity(
                window: opacity, reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            )
            #expect(try abs(color(rep, 60, 70).alphaComponent - expected) < 0.03, "opacity \(opacity)")
            // The space around the picture.
            #expect(try (color(rep, 2, 70).alphaComponent > 0.05) == isSelected, "opacity \(opacity)")
        }
    }

    /// A click on the picture of a card that is not selected picks its tab,
    /// also where the fill has its hole. The setting stays at its default,
    /// which is below 100%.
    @Test
    func a_click_on_the_picture_of_a_card_picks_it() async throws {
        let state = TestModel.appState()
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let preview = PanePreview(image: Self.frame(painted: 0.5), background: Self.paneColor, aspectRatio: 2, frame: 1)
        state.tabCycler.store(preview, for: pane.id)
        let tab = TerminalTab(id: UUID(), splitRoot: .pane(pane), focusedPaneID: pane.id)
        var clicks = 0
        let card = TabSwitcherCard(tab: tab, number: 1, isSelected: false, paneAspect: 2)
            .onTapGesture { clicks += 1 }
            .environment(state)
        let host = NSHostingView(rootView: card)
        let size = host.fittingSize
        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: 60, y: size.height - 70), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        try window.sendEvent(event(.leftMouseDown))
        try window.sendEvent(event(.leftMouseUp))
        for _ in 0 ..< 50 where clicks == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(clicks == 1)
    }

    @Test
    func reduce_transparency_makes_the_cards_opaque() {
        #expect(PaneMosaic.opacity(window: 0.5, reduceTransparency: true) == 1)
        #expect(PaneMosaic.opacity(window: 0.5, reduceTransparency: false) == 0.5)
        #expect(PaneMosaic.opacity(window: 1, reduceTransparency: false) == 1)
    }

    @Test
    func a_pane_with_no_picture_yet_has_one_fill() throws {
        let rep = try render(frame: nil, opacity: 0.5)
        for (x, y) in [(48.0, 28.0), (3.0, 28.0), (48.0, 3.0)] {
            #expect(try abs(color(rep, x, y).alphaComponent - 0.5) < 0.03, "at \(x), \(y)")
        }
    }

    /// A one-pixel frame of the given premultiplied BGRA bytes.
    private static func pixel(blue: UInt8, green: UInt8, red: UInt8, alpha: UInt8) -> NSImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        )!
        let bytes = ctx.data!.bindMemory(to: UInt8.self, capacity: 4)
        (bytes[0], bytes[1], bytes[2], bytes[3]) = (blue, green, red, alpha)
        return NSImage(cgImage: ctx.makeImage()!, size: CGSize(width: 1, height: 1))
    }

    /// The premultiplied BGRA bytes of the card's picture of one pixel over a
    /// blue background at 50%.
    private static func card(of image: NSImage) throws -> [Int] {
        let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let preview = PanePreview(image: image, background: blue, aspectRatio: 1)
        let out = try #require(PanePreviewCapture.translucentImage(of: preview, opacity: 0.5))
        let frame = try #require(out.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let ctx = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        ))
        ctx.setBlendMode(.copy)
        ctx.draw(frame, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(ctx.data).bindMemory(to: UInt8.self, capacity: 4)
        return (0 ..< 4).map { Int(bytes[$0]) }
    }

    @Test
    func the_picture_fills_only_the_pixels_under_the_opacity() throws {
        // Unpainted: the background at 50% (blue 128, alpha 128).
        #expect(try Self.card(of: Self.pixel(blue: 0, green: 0, red: 0, alpha: 0)) == [128, 0, 0, 128])
        // The edge of a green glyph at alpha 64: green over the background,
        // blue 128 * (255 - 64) / 255 = 96, alpha 64 + 96 = 160.
        #expect(try Self.card(of: Self.pixel(blue: 0, green: 64, red: 0, alpha: 64)) == [96, 64, 0, 160])
        // A red cell that a program painted at 50% stays as it is.
        #expect(try Self.card(of: Self.pixel(blue: 0, green: 0, red: 128, alpha: 128)) == [0, 0, 128, 128])
        // The body of a glyph stays as it is.
        #expect(try Self.card(of: Self.pixel(blue: 0, green: 255, red: 0, alpha: 255)) == [0, 255, 0, 255])
    }

    /// Each alpha from 0 to 255, over a background with three different
    /// channels. The width is odd and each row starts at another alpha, so a
    /// mix-up of channels, rows or the end of a row shows.
    @Test
    func the_picture_fills_each_alpha_of_a_wide_picture() throws {
        let (width, height) = (259, 3)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        func context() throws -> CGContext {
            try #require(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
            ))
        }
        func pictureAlpha(at pixel: Int) -> Int {
            (pixel % width + pixel / width * 85) % 256
        }
        let source = try context()
        let bytes = try #require(source.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        for pixel in 0 ..< width * height {
            // Green text, premultiplied: green is the alpha.
            let alpha = UInt8(pictureAlpha(at: pixel))
            (bytes[pixel * 4], bytes[pixel * 4 + 1], bytes[pixel * 4 + 2], bytes[pixel * 4 + 3]) = (0, alpha, 0, alpha)
        }
        let image = try NSImage(cgImage: #require(source.makeImage()), size: CGSize(width: width, height: height))
        let background = NSColor(srgbRed: 0.2, green: 0.4, blue: 1, alpha: 1)
        let preview = PanePreview(image: image, background: background, aspectRatio: 1)
        let out = try #require(PanePreviewCapture.translucentImage(of: preview, opacity: 0.5))
        let result = try context()
        result.setBlendMode(.copy)
        try result.draw(
            #require(out.cgImage(forProposedRect: nil, context: nil, hints: nil)),
            in: CGRect(x: 0, y: 0, width: width, height: height)
        )
        let drawn = try #require(result.data).bindMemory(to: UInt8.self, capacity: width * height * 4)
        for pixel in 0 ..< width * height {
            let alpha = pictureAlpha(at: pixel)
            // 50% is 128, and one step under it counts as painted.
            let under = alpha < 127 ? 127.5 * Double(255 - alpha) / 255 : 0
            let expected = [under, Double(alpha) + under * 0.4, under * 0.2, Double(alpha) + under]
            let actual = (0 ..< 4).map { Int(drawn[pixel * 4 + $0]) }
            #expect(zip(expected, actual).allSatisfy { abs($0 - Double($1)) <= 1.5 }, "alpha \(alpha): \(actual), not \(expected)")
        }
    }

    @Test
    func full_opacity_and_an_opaque_fill_make_no_card_picture() {
        let image = Self.pixel(blue: 0, green: 0, red: 0, alpha: 0)
        let preview = PanePreview(image: image, background: Self.paneColor, aspectRatio: 1)
        #expect(PanePreviewCapture.translucentImage(of: preview, opacity: 1) == nil)
        var filled = preview
        filled.paneFill = true
        #expect(PanePreviewCapture.translucentImage(of: filled, opacity: 0.5) == nil)
    }

    @Test
    func an_opaque_pane_fill_stays_opaque() throws {
        let rep = try render(frame: Self.frame(painted: 1), opacity: 0.5, paneFill: true)
        #expect(try color(rep, 28, 28).alphaComponent > 0.99)
        #expect(try color(rep, 3, 28).alphaComponent > 0.99)
    }

    /// A square opaque picture, red in its top half and blue in its bottom
    /// half, as of a pane that another window draws at another shape.
    private static func squareRedOverBlue() -> NSImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 80, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGImageByteOrderInfo.order32Little.rawValue
        )!
        // The origin of a context is its bottom-left corner.
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 10, width: 20, height: 10))
        return NSImage(cgImage: ctx.makeImage()!, size: CGSize(width: 20, height: 20))
    }

    /// The card of a tab that another window shows: its picture has another
    /// shape than the card's box, and it fills the box (issue 1219).
    @Test(arguments: [CGFloat(1), 0.5])
    func a_picture_of_another_shape_fills_its_box(opacity: CGFloat) throws {
        let state = TestModel.appState()
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        state.tabCycler.store(PanePreview(image: Self.squareRedOverBlue(), background: white, aspectRatio: 1, frame: 1), for: pane.id)
        // The mosaic is at the top of a taller view, so a part of the picture
        // that the leaf does not cut would show under it.
        let view = PaneMosaic(node: .pane(pane), backgroundOpacity: opacity)
            .frame(width: 80, height: 40)
            .frame(width: 80, height: 60, alignment: .top)
            .environment(state)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(x: 0, y: 0, width: 80, height: 60)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        // The picture is 80 x 80 pt from the top-left corner, so the box
        // shows its red top half only. With `.fit`, the right half was the
        // white background; centered, the bottom of the box was blue.
        for (x, y) in [(4.0, 4.0), (40.0, 20.0), (76.0, 4.0), (76.0, 36.0)] {
            let pixel = try color(rep, x, y)
            #expect(pixel.redComponent > 0.9 && pixel.blueComponent < 0.3, "at \(x), \(y)")
        }
        // The leaf cuts the rest.
        let below = try color(rep, 40, 52)
        #expect(below.redComponent < 0.5 && below.blueComponent < 0.5)
    }
}
