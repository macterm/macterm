import AppKit
import GhosttyKit
@testable import Macterm
import Testing
import UniformTypeIdentifiers

/// The size of each pane of a tab that no window shows (`BackgroundTabLayout`).
@MainActor
struct BackgroundTabLayoutTests {
    private func tab(_ spec: TreeSpec) -> (TerminalTab, [String: UUID]) {
        let (tree, ids) = build(spec)
        return (TerminalTab(id: UUID(), splitRoot: tree, focusedPaneID: tree.allPanes().first?.id), ids)
    }

    /// The leaves of the window's own layout, with the hairline between them.
    @Test
    func a_split_gives_each_pane_its_part_of_the_pane_area() {
        let (tab, ids) = tab(H(pane("left"), V(pane("top"), pane("bottom"))))
        let sizes = BackgroundTabLayout.paneSizes(of: tab, in: CGSize(width: 801, height: 501))
        #expect(ids["left"].flatMap { sizes[$0] } == CGSize(width: 400, height: 501))
        #expect(ids["top"].flatMap { sizes[$0] } == CGSize(width: 400, height: 250))
        #expect(ids["bottom"].flatMap { sizes[$0] } == CGSize(width: 400, height: 250))
    }

    @Test
    func a_zoomed_pane_fills_the_pane_area() throws {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let left = Pane(projectPath: "/tmp", projectID: project.id)
        let right = Pane(projectPath: "/tmp", projectID: project.id)
        let root = SplitNode.split(SplitBranch(direction: .horizontal, first: .pane(left), second: .pane(right)))
        let created = try #require(state.writer.tabCreate(in: project.id, root: root))
        state.writer.paneZoom(tab: created.id, pane: right.id)
        let tab = try #require(state.model.tabs(of: project.id).first { $0.id == created.id })
        let sizes = BackgroundTabLayout.paneSizes(of: tab, in: CGSize(width: 800, height: 500))
        #expect(sizes[right.id] == CGSize(width: 800, height: 500))
        #expect(sizes[left.id] == CGSize(width: 399.5, height: 500))
    }

    @Test
    func an_empty_pane_area_gives_no_size() {
        let (tab, _) = tab(pane("only"))
        #expect(BackgroundTabLayout.paneSizes(of: tab, in: .zero).isEmpty)
    }

    #if DEBUG
    /// A real window that is never on screen, as a host that draws a pane.
    private func hostWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 1024, height: 768),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    /// A pane whose scroll view and manual surface (no pty, no shell) exist,
    /// made in `window` at 1024×768. The view stays in `window` while `keep`.
    private func paneWithSurface(in window: NSWindow, keep: Bool = false, lines: Int = 0) throws -> Pane {
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .incubator)
        let scroll = try #require(surface.terminal).ensureScrollView()
        let view = try #require(surface.terminal).ensureNSView()
        view.holdSurfaceCreation()
        scroll.frame = NSRect(x: 0, y: 0, width: 1024, height: 768)
        try #require(window.contentView).addSubview(scroll)
        scroll.layoutSubtreeIfNeeded()
        try #require(view.makeManualSurfaceForTesting())
        if lines > 0, let ghostty = view.surface {
            let text = (0 ..< lines).map { "line \($0) " + String(repeating: "lorem ipsum dolor sit amet ", count: 6) }
                .joined(separator: "\r\n")
            Array(text.utf8).withUnsafeBufferPointer { buffer in
                buffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: buffer.count) {
                    ghostty_surface_feed(ghostty, $0, UInt(buffer.count))
                }
            }
        }
        // A tab that a window stopped showing: its host left the window.
        if !keep { scroll.removeFromSuperview() }
        return pane
    }

    private func gridWidth(_ pane: Pane) -> UInt32? {
        SurfaceRegistry.shared.view(of: pane)?.surface.map { ghostty_surface_size($0).width_px }
    }

    /// A view that no window draws moves into the incubator's window at its
    /// size, and its surface takes that size.
    @Test
    func a_view_that_no_window_draws_takes_its_size() throws {
        let window = hostWindow()
        defer { window.close() }
        let pane = try paneWithSurface(in: window)
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let tab = TerminalTab(id: UUID(), splitRoot: .pane(pane), focusedPaneID: pane.id)
        let before = gridWidth(pane)
        let resized = BackgroundTabLayout.layOut(tab, in: CGSize(width: 620, height: 480))
        let scroll = try #require(SurfaceRegistry.shared.preferredSurface(of: pane).terminal?.scrollView)
        #expect(resized.map(\.id) == [pane.id])
        #expect(scroll.frame.size == CGSize(width: 620, height: 480))
        #expect(scroll.window is SurfaceIncubatorWindow)
        #expect(gridWidth(pane) != before)
        // The same size again moves nothing.
        #expect(BackgroundTabLayout.layOut(tab, in: CGSize(width: 620, height: 480)).isEmpty)
    }

    /// A view that a window draws stays where it is.
    @Test
    func a_view_in_a_window_stays() throws {
        let window = hostWindow()
        defer { window.close() }
        let pane = try paneWithSurface(in: window, keep: true)
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let tab = TerminalTab(id: UUID(), splitRoot: .pane(pane), focusedPaneID: pane.id)
        #expect(BackgroundTabLayout.layOut(tab, in: CGSize(width: 620, height: 480)).isEmpty)
        let scroll = try #require(SurfaceRegistry.shared.preferredSurface(of: pane).terminal?.scrollView)
        #expect(scroll.window === window)
        #expect(scroll.frame.size == CGSize(width: 1024, height: 768))
    }

    /// A view with no surface stays: a move into a window would start its
    /// shell.
    @Test
    func a_view_with_no_surface_stays() throws {
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .incubator)
        let scroll = try #require(surface.terminal).ensureScrollView()
        try #require(surface.terminal).ensureNSView().holdSurfaceCreation()
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let tab = TerminalTab(id: UUID(), splitRoot: .pane(pane), focusedPaneID: pane.id)
        #expect(BackgroundTabLayout.layOut(tab, in: CGSize(width: 620, height: 480)).isEmpty)
        #expect(scroll.window == nil)
        #expect(surface.terminal?.nsView?.surface == nil)
    }

    // MARK: - A Markdown pane

    /// A pane that shows a Markdown file of a few screens.
    private func documentPane() throws -> Pane {
        let file = TestModel.folder("background-document").appending(path: "a.md")
        try String(repeating: "Some text of the document.\n\n", count: 200).write(to: file, atomically: true, encoding: .utf8)
        return Pane(projectPath: "/tmp", projectID: UUID(), markdown: file.path(percentEncoded: false))
    }

    /// The picture of `pane` at full size, in points.
    private func pictureSize(_ pane: Pane) -> CGSize? {
        PanePreviewCapture.capture(pane, longEdge: nil).pointSize
    }

    /// A document of a tab that no window opened since the launch starts at
    /// its size in the pane area, and has no picture before its first read.
    @Test
    func a_new_document_starts_at_its_size_and_draws_after_its_read() async throws {
        let pane = try documentPane()
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        SurfaceIncubator.shared.warm(pane, size: CGSize(width: 620, height: 480))
        let document = try #require(SurfaceRegistry.shared.preferredSurface(of: pane).document)
        let view = try #require(document.markdownView)
        #expect(view.window is SurfaceIncubatorWindow)
        #expect(view.frame.size == CGSize(width: 620, height: 480))
        // The read runs off the main thread: no picture yet.
        #expect(!document.hasWholePicture)
        #expect(PanePreviewCapture.capture(pane).image == nil)
        await view.waitForLoad()
        #expect(document.hasWholePicture)
        #expect(pictureSize(pane) == CGSize(width: 620, height: 480))
    }

    /// A new size of the pane area (a window resize) gives the document view
    /// the new size, and the next picture has it.
    @Test
    func a_document_takes_a_new_size_of_the_pane_area() async throws {
        let pane = try documentPane()
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        SurfaceIncubator.shared.warm(pane, size: CGSize(width: 620, height: 480))
        let view = try #require(SurfaceRegistry.shared.preferredSurface(of: pane).document?.markdownView)
        await view.waitForLoad()
        let tab = TerminalTab(id: UUID(), splitRoot: .pane(pane), focusedPaneID: pane.id)
        let resized = BackgroundTabLayout.layOut(tab, in: CGSize(width: 900, height: 560))
        #expect(resized.map(\.id) == [pane.id])
        #expect(view.frame.size == CGSize(width: 900, height: 560))
        #expect(pictureSize(pane) == CGSize(width: 900, height: 560))
        #expect(BackgroundTabLayout.layOut(tab, in: CGSize(width: 900, height: 560)).isEmpty)
    }

    /// In a split beside a terminal, the document takes its part of the
    /// pane area, as the terminal does.
    @Test
    func a_document_beside_a_terminal_takes_its_part() async throws {
        let window = hostWindow()
        defer { window.close() }
        let terminal = try paneWithSurface(in: window)
        defer { SurfaceRegistry.shared.destroySurfaces(of: terminal) }
        let document = try documentPane()
        defer { SurfaceRegistry.shared.destroySurfaces(of: document) }
        SurfaceIncubator.shared.warm(document)
        let view = try #require(SurfaceRegistry.shared.preferredSurface(of: document).document?.markdownView)
        await view.waitForLoad()
        let root = SplitNode.split(SplitBranch(direction: .horizontal, first: .pane(terminal), second: .pane(document)))
        let tab = TerminalTab(id: UUID(), splitRoot: root, focusedPaneID: terminal.id)
        let area = CGSize(width: 1001, height: 600)
        let sizes = BackgroundTabLayout.paneSizes(of: tab, in: area)
        let resized = BackgroundTabLayout.layOut(tab, in: area)
        #expect(Set(resized.map(\.id)) == [terminal.id, document.id])
        #expect(view.frame.size == sizes[document.id])
        #expect(pictureSize(document) == sizes[document.id])
        let scroll = try #require(SurfaceRegistry.shared.preferredSurface(of: terminal).terminal?.scrollView)
        #expect(scroll.frame.size == sizes[terminal.id])
    }

    /// A document view that a window draws stays where it is.
    @Test
    func a_document_in_a_window_stays() throws {
        let window = hostWindow()
        defer { window.close() }
        let pane = try documentPane()
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let view = try #require(SurfaceRegistry.shared.surface(for: pane, in: .incubator).document?.ensureMarkdownView())
        view.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        try #require(window.contentView).addSubview(view)
        let tab = TerminalTab(id: UUID(), splitRoot: .pane(pane), focusedPaneID: pane.id)
        #expect(BackgroundTabLayout.layOut(tab, in: CGSize(width: 620, height: 480)).isEmpty)
        #expect(view.window === window)
        #expect(view.frame.size == CGSize(width: 700, height: 500))
    }

    /// A document at rest gives its last picture to each sample, so a card
    /// that stays up draws nothing. A scroll gives a new picture.
    @Test
    func a_document_at_rest_gives_its_last_picture() async throws {
        let pane = try documentPane()
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        SurfaceIncubator.shared.warm(pane, size: CGSize(width: 620, height: 480))
        let view = try #require(SurfaceRegistry.shared.preferredSurface(of: pane).document?.markdownView)
        await view.waitForLoad()
        let first = PanePreviewCapture.capture(pane)
        #expect(first.image != nil)
        // A picture that asked for a later change would show here.
        try await Task.sleep(for: .milliseconds(200))
        let again = PanePreviewCapture.capture(pane, reusing: first)
        #expect(again.image === first.image)
        view.textView.scroll(toCharacter: view.textView.string.count / 2, offset: 0)
        let scrolled = PanePreviewCapture.capture(pane, reusing: again)
        #expect(scrolled.image != nil)
        #expect(scrolled.image !== first.image)
    }

    /// A document of a tab that a window stopped showing is in no window.
    /// Its next sample puts it in the incubator's window at its size, so the
    /// picture has the look of the theme and the window's backing scale.
    @Test
    func a_document_that_a_window_left_draws_in_the_incubator() async throws {
        let window = hostWindow()
        defer { window.close() }
        let pane = try documentPane()
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let view = try #require(SurfaceRegistry.shared.surface(for: pane, in: .incubator).document?.ensureMarkdownView())
        view.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        try #require(window.contentView).addSubview(view)
        await view.waitForLoad()
        view.removeFromSuperview()
        #expect(pictureSize(pane) == CGSize(width: 700, height: 500))
        #expect(view.window is SurfaceIncubatorWindow)
        #expect(view.effectiveAppearance.name == SurfaceIncubator.shared.appearance?.name)
    }

    /// A document that a window showed and then left keeps its images in
    /// the next picture: a PNG and a GIF (UI review 1252). A window that
    /// leaves the view takes away the views of the images.
    @Test
    func a_document_that_a_window_left_keeps_its_images() async throws {
        let folder = TestModel.folder("background-document-images")
        try MarkdownMediaTests.writePNG(folder.appending(path: "red.png"), size: CGSize(width: 120, height: 80))
        try Self.writeGIF(folder.appending(path: "blue.gif"), size: CGSize(width: 120, height: 80))
        let file = folder.appending(path: "media.md")
        try "# Media\n\n![Red](red.png)\n\n![Blue](blue.gif)\n\nThe end.\n".write(to: file, atomically: true, encoding: .utf8)
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: file.path(percentEncoded: false))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let window = hostWindow()
        defer { window.close() }
        let view = try #require(SurfaceRegistry.shared.surface(for: pane, in: .incubator).document?.ensureMarkdownView())
        view.frame = NSRect(x: 0, y: 0, width: 700, height: 500)
        try #require(window.contentView).addSubview(view)
        await view.waitForLoad()
        window.displayIfNeeded()
        let shown = PanePreviewCapture.capture(pane, longEdge: nil)
        #expect(try Self.colors(in: #require(shown.image)) == [.red, .blue])
        // The window leaves the tab, as a switch to another tab does.
        view.removeFromSuperview()
        let left = PanePreviewCapture.capture(pane, reusing: shown, longEdge: nil)
        #expect(view.window is SurfaceIncubatorWindow)
        #expect(try Self.colors(in: #require(left.image)) == [.red, .blue])
        let again = PanePreviewCapture.capture(pane, reusing: left, longEdge: nil)
        #expect(try Self.colors(in: #require(again.image)) == [.red, .blue])
    }

    private enum Ink: Hashable { case red, blue }

    /// The colors of the images in `image`: many pixels of a pure red or blue.
    private static func colors(in image: NSImage) throws -> Set<Ink> {
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?
            .converting(to: .sRGB, renderingIntent: .default))
        var red = 0
        var blue = 0
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
                guard let color = rep.colorAt(x: x, y: y) else { continue }
                if color.redComponent > 0.8, color.greenComponent < 0.4, color.blueComponent < 0.4 { red += 1 }
                if color.blueComponent > 0.8, color.redComponent < 0.3, color.greenComponent < 0.5 { blue += 1 }
            }
        }
        var inks: Set<Ink> = []
        if red > 200 { inks.insert(.red) }
        if blue > 200 { inks.insert(.blue) }
        return inks
    }

    /// A GIF of two blue frames.
    private static func writeGIF(_ url: URL, size: CGSize) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, 2, nil))
        let context = try #require(CGContext(
            data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let frame = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
        for blue in [1.0, 0.9] {
            context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: blue, alpha: 1))
            context.fill(CGRect(origin: .zero, size: size))
            try CGImageDestinationAddImage(destination, #require(context.makeImage()), frame)
        }
        #expect(CGImageDestinationFinalize(destination))
    }

    /// The cost of one layout of many background panes, each with a long
    /// scrollback, on manual surfaces. A layout runs on the main thread when
    /// a window resize ends. The reflow of the scrollback is libghostty's.
    @Test
    func a_layout_of_many_background_panes_is_quick() throws {
        let window = hostWindow()
        defer { window.close() }
        let count = 24
        let lines = 3000
        var panes: [Pane] = []
        defer { panes.forEach { SurfaceRegistry.shared.destroySurfaces(of: $0) } }
        for _ in 0 ..< count {
            try panes.append(paneWithSurface(in: window, lines: lines))
        }
        let tabs = panes.map { TerminalTab(id: UUID(), splitRoot: .pane($0), focusedPaneID: $0.id) }
        let before = panes.map(gridWidth)
        let start = Date()
        for tab in tabs {
            BackgroundTabLayout.layOut(tab, in: CGSize(width: 620, height: 480))
        }
        let mainThread = Date().timeIntervalSince(start)
        let deadline = Date().addingTimeInterval(10)
        func settled() -> Bool {
            zip(panes, before).allSatisfy { gridWidth($0) != $1 }
        }
        while !settled(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let total = Date().timeIntervalSince(start)
        let times = "main thread \(Int(mainThread * 1000)) ms, all grids \(Int(total * 1000)) ms"
        print("BackgroundTabLayout: \(count) panes x \(lines) lines: \(times)")
        #expect(settled())
        #expect(mainThread < 2)
    }
    #endif
}
