import AppKit
import GhosttyKit
import IOSurface
@testable import Macterm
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

    private func window(with views: [NSView]) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300 * views.count, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        for (index, view) in views.enumerated() {
            if !(view is NSScrollView) { view.frame = NSRect(x: 300 * index, y: 0, width: 292, height: 72) }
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
        // The window is not on the screen and not key.
        ghostty_surface_set_occlusion(surface, true)
        ghostty_surface_set_focus(surface, true)
        let cells = ghostty_surface_size(surface)
        let cell = CGSize(width: Int(cells.cell_width_px), height: Int(cells.cell_height_px))
        var drawn: CursorShape?
        let deadline = ContinuousClock.now + .seconds(5)
        while drawn != expected, ContinuousClock.now < deadline {
            ghostty_surface_draw(surface)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
            guard let frame = preview.layer?.contents as? IOSurface, let area = redArea(of: frame) else { continue }
            drawn = area.height < cell.height / 2 ? .underline : area.width < cell.width / 2 ? .bar : .block
        }
        return drawn
    }

    /// The bounds of the red pixels of a BGRA8 frame.
    private func redArea(of frame: IOSurface) -> CGRect? {
        frame.lock(options: .readOnly, seed: nil)
        defer { frame.unlock(options: .readOnly, seed: nil) }
        let base = frame.baseAddress.assumingMemoryBound(to: UInt8.self)
        var area: CGRect?
        for y in 0 ..< frame.height {
            for x in 0 ..< frame.width {
                let pixel = base + y * frame.bytesPerRow + x * 4
                guard pixel[2] > 150, pixel[1] < 60, pixel[0] < 60 else { continue }
                let point = CGRect(x: x, y: y, width: 1, height: 1)
                area = area?.union(point) ?? point
            }
        }
        return area
    }
}
