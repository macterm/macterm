import AppKit
import GhosttyKit
import IOSurface
@testable import Macterm
import SwiftUI
import Testing

/// The two previews of Settings → Appearance → Cursor, with real manual
/// surfaces in a window off the screen: the drawn shape is a fact of
/// libghostty. The test that changes the cursor settings, which all suites
/// share, is not `async`, so no other test runs before it puts them back.
@MainActor
@Suite(.serialized)
struct CursorPreviewTests {
    /// With Default, the prompt has a bar and a program has a block. A chosen
    /// shape shows in both, in the surfaces that are open.
    @Test
    func the_previews_follow_the_shape_of_the_settings() throws {
        let preferences = Preferences.shared
        let original = (preferences.terminalCursorShape, preferences.terminalCursorBlink)
        defer { (preferences.terminalCursorShape, preferences.terminalCursorBlink) = original }
        // A cursor that blinks is not in each frame.
        (preferences.terminalCursorShape, preferences.terminalCursorBlink) = (.default, .off)

        let prompt = PreviewSurfaceContainer(kind: .prompt), program = PreviewSurfaceContainer(kind: .program)
        let window = window(with: [prompt, program])
        defer { window.close() }
        for container in [prompt, program] {
            // A red cursor, because the color of the theme can be one of the text.
            try feed("\u{1B}]12;#ff0000\u{07}", to: #require(container.preview.surface))
        }
        #expect(shape(of: prompt.preview, expecting: .bar) == .bar)
        #expect(shape(of: program.preview, expecting: .block) == .block)
        for chosen in [CursorShape.underline, .block, .bar, .underline] {
            preferences.terminalCursorShape = chosen
            #expect(shape(of: prompt.preview, expecting: chosen) == chosen)
            #expect(shape(of: program.preview, expecting: chosen) == chosen)
        }
        preferences.terminalCursorShape = .default
        #expect(shape(of: prompt.preview, expecting: .bar) == .bar)
        #expect(shape(of: program.preview, expecting: .block) == .block)
    }

    /// Settings opens with no surface for a preview that is further down. A
    /// scroll and a larger window both bring it into view.
    @Test(arguments: [false, true])
    func a_preview_starts_when_it_comes_into_view(byResize: Bool) async {
        let container = PreviewSurfaceContainer(kind: .program)
        let document = FlippedView(frame: NSRect(x: 0, y: 0, width: 300, height: 2000))
        container.frame = NSRect(x: 0, y: 450, width: 300, height: 72)
        document.addSubview(container)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 400))
        scroll.documentView = document
        let window = window(with: [scroll])
        defer { window.close() }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(container.preview.surface == nil)

        if byResize {
            scroll.setFrameSize(NSSize(width: 300, height: 600))
        } else {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: 200))
        }
        #expect(container.preview.surface != nil)
    }

    /// A large font shows both lines whole, and the cursor in its place, in the
    /// previews that are open and in those that open with that font.
    @Test
    func no_font_size_cuts_the_text() throws {
        let preferences = Preferences.shared
        let original = (
            preferences.terminalCursorShape, preferences.terminalCursorBlink, preferences.terminalFontSize, preferences.terminalPaddingY
        )
        defer {
            (
                preferences.terminalCursorShape, preferences.terminalCursorBlink, preferences.terminalFontSize, preferences.terminalPaddingY
            ) = original
        }
        (preferences.terminalCursorShape, preferences.terminalCursorBlink) = (.block, .off)
        let kinds: [PreviewSurfaceView.Kind] = [.prompt, .program, .cursor]
        let open = kinds.map { PreviewSurfaceContainer(kind: $0) }
        let window = window(with: open)
        defer { window.close() }
        var cellHeights: [Double: UInt32] = [:]
        for (size, padding) in [(13.0, 12), (24, 12), (28, 12), (36, 12), (128, 12), (36, 40), (4, 12), (13, 12)] {
            (preferences.terminalFontSize, preferences.terminalPaddingY) = (size, padding)
            let height = PreviewSurfaceText.fittedHeight(settings: preferences.terminalSettings)
            for container in open {
                container.setFrameSize(NSSize(width: 292, height: height))
            }
            let new = kinds.map { PreviewSurfaceContainer(kind: $0) }
            let newWindow = self.window(with: new, height: height)
            defer { newWindow.close() }
            for container in open + new {
                try feed("\u{1B}]12;#ff0000\u{07}", to: #require(container.preview.surface))
            }
            for shape in [CursorShape.block, .underline] {
                preferences.terminalCursorShape = shape
                for (container, age) in open.map({ ($0, "open") }) + new.map({ ($0, "new") }) {
                    let isWhole = isWhole(container.preview, padding: padding)
                    #expect(isWhole, "\(container.preview.kind), \(age), \(size) pt, padding \(padding), \(shape)")
                }
            }
            for (old, new) in zip(open, new) {
                let cells = try ghostty_surface_size(#require(old.preview.surface))
                let newCells = try ghostty_surface_size(#require(new.preview.surface))
                #expect(cells.cell_height_px == newCells.cell_height_px, "the size does not depend on the sizes before")
                // The sentence does not wrap over the cursor.
                #expect(try Int(cells.columns) >= #require(old.preview.kind.fittedColumns))
                if old.preview.kind == .program { cellHeights[size] = cells.cell_height_px }
            }
        }
        // A size that fits is the one of the user.
        let small = try #require(cellHeights[4]), usual = try #require(cellHeights[13]), large = try #require(cellHeights[24])
        #expect(small < usual && usual < large)
    }

    /// The text ends in its last row and the cursor is in its row, in some
    /// frames one after the other: a resize of the grid can still be on its way.
    private func isWhole(_ preview: PreviewSurfaceView, padding: Int) -> Bool {
        guard let surface = preview.surface, let scale = preview.window?.backingScaleFactor else { return false }
        let cell = CGFloat(ghostty_surface_size(surface).cell_height_px)
        let top = CGFloat(padding) * scale
        let rows: CGFloat = preview.kind == .prompt ? 1 : 2
        let cursorRow: CGFloat = preview.kind == .cursor ? 2 : 1
        var frames = 0
        return wait(for: preview) { frame in
            let cursor = area(of: frame, where: Self.isRed) ?? .zero
            let text = area(of: frame, where: Self.isText) ?? .zero
            let isGood = cursor.minY >= top + (cursorRow - 1) * cell - 1 && cursor.maxY <= top + cursorRow * cell + 1
                && cursor.maxX < CGFloat(frame.width)
                && text.maxY > top + (rows - 1) * cell && text.maxY <= top + rows * cell + 1
                && text.maxY <= CGFloat(frame.height) - top + 1
            frames = isGood ? frames + 1 : 0
            return frames == 4
        }
    }

    @Test
    func a_wide_character_has_two_columns() {
        #expect(PreviewSurfaceText.columns(of: "Click.") == 6)
        #expect(PreviewSurfaceText.columns(of: "커서 이동。") == 11)
    }

    /// The prompt needs 15 columns, and the editor two rows.
    @Test
    func the_text_size_is_the_largest_that_fits() {
        func size(wanted: Double, width: Double = 600, height: Double = 96, from current: Double = 20) -> Double {
            PreviewSurfaceView.TextFit(
                columns: 15, wanted: wanted, cell: CGSize(width: 24, height: 48), area: CGSize(width: width, height: height)
            ).size(from: current)
        }
        #expect(size(wanted: 36) == 20)
        #expect(size(wanted: 13.5) == 13.5)
        #expect(size(wanted: 36, height: 72) == 15)
        #expect(size(wanted: 36, width: 180) == 10)
        #expect(size(wanted: 36, height: -8) == 4)
    }

    /// VoiceOver reads each preview as one picture. SwiftUI makes its elements
    /// only while an assistive app runs, which the environment value says.
    @Test
    func each_preview_is_one_element_with_a_label() {
        let host = NSHostingView(rootView: CursorPreviews().environment(\.accessibilityEnabled, true))
        let window = window(with: [host])
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        func get(_ name: String, of element: NSObject) -> Any? {
            let selector = Selector(name)
            return element.responds(to: selector) ? element.perform(selector)?.takeUnretainedValue() : nil
        }
        func elements(in element: NSObject) -> [String] {
            (get("accessibilityChildren", of: element) as? [NSObject] ?? []).flatMap { child in
                ["\(get("accessibilityRole", of: child) ?? "") \(get("accessibilityLabel", of: child) ?? "")"] + elements(in: child)
            }
        }
        #expect(elements(in: host) == [
            "AXImage Preview of the cursor at a prompt", "AXImage Preview of the cursor in a program",
        ])
    }

    @Test
    func the_prompt_has_the_cursor_of_shell_integration() {
        var behavior = TerminalBehavior.defaults
        #expect(PreviewSurfaceText.promptCursor(for: behavior) == "\u{1B}[5 q")
        behavior.cursorBlink = .on
        #expect(PreviewSurfaceText.promptCursor(for: behavior) == "\u{1B}[5 q")
        behavior.cursorBlink = .off
        #expect(PreviewSurfaceText.promptCursor(for: behavior) == "\u{1B}[6 q")
        behavior.cursorShape = .block
        #expect(PreviewSurfaceText.promptCursor(for: behavior) == "\u{1B}[0 q")
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private func window(with views: [NSView], height: CGFloat = 72) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300 * views.count, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        for (index, view) in views.enumerated() {
            if !(view is NSScrollView) { view.frame = NSRect(x: CGFloat(300 * index), y: 0, width: 292, height: height) }
            window.contentView?.addSubview(view)
        }
        return window
    }

    private func feed(_ text: String, to surface: ghostty_surface_t) {
        Array(text.utf8).withUnsafeBytes { buffer in
            guard let base = buffer.bindMemory(to: CChar.self).baseAddress else { return }
            ghostty_surface_feed(surface, base, UInt(buffer.count))
        }
    }

    /// The shape that the preview draws: `expected` as soon as a frame has it,
    /// else what the last frame has after some seconds.
    private func shape(of preview: PreviewSurfaceView, expecting expected: CursorShape) -> CursorShape? {
        guard let surface = preview.surface else { return nil }
        let cells = ghostty_surface_size(surface)
        let cell = CGSize(width: Int(cells.cell_width_px), height: Int(cells.cell_height_px))
        var drawn: CursorShape?
        _ = wait(for: preview) { frame in
            guard let area = area(of: frame, where: Self.isRed) else { return false }
            drawn = area.height < cell.height / 2 ? .underline : area.width < cell.width / 2 ? .bar : .block
            return drawn == expected
        }
        return drawn
    }

    /// Draws until a frame is as `isDone` says, for some seconds.
    private func wait(for preview: PreviewSurfaceView, until isDone: (IOSurface) -> Bool) -> Bool {
        guard let surface = preview.surface else { return false }
        // The window is not on the screen and not key.
        ghostty_surface_set_occlusion(surface, true)
        ghostty_surface_set_focus(surface, true)
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            ghostty_surface_draw(surface)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            if let frame = preview.layer?.contents as? IOSurface, isDone(frame) { return true }
        }
        return false
    }

    private static func isRed(_ pixel: UnsafePointer<UInt8>) -> Bool {
        pixel[2] > 150 && pixel[1] < 60 && pixel[0] < 60
    }

    /// The default background is transparent, so each pixel that is not is of
    /// the text or the cursor.
    private static func isText(_ pixel: UnsafePointer<UInt8>) -> Bool {
        pixel[3] > 60
    }

    /// The bounds of the pixels of a BGRA8 frame that `isWanted` takes.
    private func area(of frame: IOSurface, where isWanted: (UnsafePointer<UInt8>) -> Bool) -> CGRect? {
        frame.lock(options: .readOnly, seed: nil)
        defer { frame.unlock(options: .readOnly, seed: nil) }
        let base = frame.baseAddress.assumingMemoryBound(to: UInt8.self)
        var area: CGRect?
        for y in 0 ..< frame.height {
            for x in 0 ..< frame.width where isWanted(base + y * frame.bytesPerRow + x * 4) {
                let point = CGRect(x: x, y: y, width: 1, height: 1)
                area = area?.union(point) ?? point
            }
        }
        return area
    }
}
