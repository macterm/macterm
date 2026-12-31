#if DEBUG
import AppKit
import GhosttyKit
import IOSurface
@testable import Macterm
import Testing

/// The colors that a program set (OSC 4, 10 and 11) over a reload of the
/// config (issue 1463), on a manual surface
/// (`makeManualSurfaceForTesting`) with no pty and no session. The tests are
/// `async`, because the callbacks give a report to the main queue. A reload
/// gives the app's config again to the probe's surface only, as
/// `GhosttyApp.reloadConfig` gives it to each surface: a reload of the app
/// would touch the surfaces of the tests that run between the waits.
@MainActor
struct GhosttyTerminalNSViewProgramColorTests {
    private typealias Pixel = (r: Int, g: Int, b: Int)

    @MainActor
    private struct Probe {
        let view: GhosttyTerminalNSView

        /// libghostty sends `GHOSTTY_ACTION_CONFIG_CHANGE` for this update.
        func reload() {
            guard let surface = view.surface, let config = GhosttyApp.shared.config else { return }
            ghostty_surface_update_config(surface, config)
        }

        let window: NSWindow
        let surface: ghostty_surface_t

        func feed(_ text: String) {
            let bytes = Array(text.utf8)
            bytes.withUnsafeBytes { buffer in
                guard let base = buffer.bindMemory(to: CChar.self).baseAddress else { return }
                ghostty_surface_feed(surface, base, UInt(buffer.count))
            }
        }

        /// Runs the app and draws until `done`, for 5 s at most.
        func wait(until done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !done(), ContinuousClock.now < deadline {
                GhosttyApp.shared.tick()
                ghostty_surface_draw(surface)
                try await Task.sleep(for: .milliseconds(20))
            }
        }

        /// Runs the app and draws for `seconds`.
        func settle(_ seconds: Double = 0.5) async throws {
            let end = Date(timeIntervalSinceNow: seconds)
            try await wait { Date() > end }
        }

        /// A pixel of the first rows of the last frame, which the test fills
        /// with full blocks.
        func pixel() -> Pixel? {
            guard let frame = view.layer?.contents as? IOSurface else { return nil }
            frame.lock(options: .readOnly, seed: nil)
            defer { frame.unlock(options: .readOnly, seed: nil) }
            let x = frame.width / 5
            let y = frame.height / 10
            let p = frame.baseAddress.assumingMemoryBound(to: UInt8.self) + y * frame.bytesPerRow + x * 4
            return (Int(p[2]), Int(p[1]), Int(p[0]))
        }

        func close() {
            view.destroySurface()
            window.close()
        }
    }

    private func probe() throws -> Probe {
        let frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "color-test")
        view.frame = frame
        view.holdSurfaceCreation()
        let window = NSWindow(
            contentRect: frame.offsetBy(dx: -10000, dy: -10000),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        // The callbacks give the view the reports of the surface.
        try #require(view.makeManualSurfaceForTesting(callbacks: true))
        let surface = try #require(view.surface)
        // The window is not on screen, so the renderer sleeps without this.
        view.rendersForPreview = true
        return Probe(view: view, window: window, surface: surface)
    }

    /// Five rows of full blocks after `prefix`, with the cursor hidden.
    private static func blocks(_ prefix: String) -> String {
        let row = String(repeating: "█", count: 60)
        return "\u{1B}[?25l\u{1B}[H\(prefix)" + Array(repeating: row, count: 5).joined(separator: "\r\n") + "\u{1B}[0m"
    }

    private static func near(_ a: Pixel?, _ b: Pixel?) -> Bool {
        guard let a, let b else { return false }
        return abs(a.r - b.r) <= 3 && abs(a.g - b.g) <= 3 && abs(a.b - b.b) <= 3
    }

    /// A program sets the background (Helix at `:theme`), and the config
    /// reloads (Display P3 colors, Reload Ghostty Config). The terminal
    /// still draws the program's color, so the pane keeps its report, which
    /// the pane fill and the window tint take.
    @Test
    func a_program_background_stays_over_a_reload() async throws {
        let probe = try probe()
        defer { probe.close() }
        // A full block in reverse video draws in the background color.
        probe.feed("\u{1B}]11;rgb:20/a0/40\u{1B}\\" + Self.blocks("\u{1B}[7m"))
        try await probe.wait { probe.view.reportedBackgroundColor != nil }
        try await probe.settle()
        let reported = try #require(probe.view.reportedBackgroundColor)
        #expect(!probe.view.reportFollowsConfig)
        let before = try #require(probe.pixel())
        #expect(before.g > before.r + 40 && before.g > before.b + 40)

        probe.reload()
        try await probe.settle(1)

        #expect(probe.view.reportedBackgroundColor == reported)
        #expect(Self.near(probe.pixel(), before))
    }

    /// A program resets the background (OSC 111). libghostty reports the
    /// config's color, and that report goes when the config has another
    /// background.
    @Test
    func a_reset_report_follows_the_config() async throws {
        let probe = try probe()
        defer { probe.close() }
        probe.feed("\u{1B}]11;rgb:20/a0/40\u{1B}\\")
        try await probe.wait { probe.view.reportedBackgroundColor != nil }
        probe.feed("\u{1B}]111\u{1B}\\")
        try await probe.wait { probe.view.reportFollowsConfig }
        #expect(probe.view.reportFollowsConfig)
        let reset = try #require(probe.view.reportedBackgroundColor)
        #expect(GhosttyTerminalNSView.sameNumbers(reset, GhosttyApp.shared.backgroundColor))

        probe.view.surfaceConfigDidChange(backgroundColor: reset)
        #expect(probe.view.reportedBackgroundColor == reset)
        probe.view.surfaceConfigDidChange(backgroundColor: NSColor(srgbRed: 0.5, green: 0.1, blue: 0.6, alpha: 1))
        #expect(probe.view.reportedBackgroundColor == nil)
    }

    /// A color that a program set stays when a surface of a changed config
    /// reports another background.
    @Test
    func a_set_report_stays_when_the_config_background_changes() async throws {
        let probe = try probe()
        defer { probe.close() }
        probe.feed("\u{1B}]11;rgb:20/a0/40\u{1B}\\")
        try await probe.wait { probe.view.reportedBackgroundColor != nil }
        let reported = try #require(probe.view.reportedBackgroundColor)
        probe.view.surfaceConfigDidChange(backgroundColor: NSColor(srgbRed: 0.5, green: 0.1, blue: 0.6, alpha: 1))
        #expect(probe.view.reportedBackgroundColor == reported)
    }

    /// libghostty keeps a palette color (OSC 4) and the foreground (OSC 10)
    /// that a program set over a reload: Macterm has no copy of them.
    @Test(arguments: [
        (set: "\u{1B}]4;1;rgb:20/40/e0\u{1B}\\", prefix: "\u{1B}[31m"),
        (set: "\u{1B}]10;rgb:20/40/e0\u{1B}\\", prefix: ""),
    ])
    func a_program_color_stays_in_the_frame_over_a_reload(set: String, prefix: String) async throws {
        let probe = try probe()
        defer { probe.close() }
        probe.feed(set + Self.blocks(prefix))
        try await probe.wait { probe.pixel().map { $0.b > $0.r + 60 && $0.b > $0.g + 60 } == true }
        let before = try #require(probe.pixel())
        #expect(before.b > before.r + 60 && before.b > before.g + 60)

        probe.reload()
        try await probe.settle(1)

        #expect(Self.near(probe.pixel(), before))
    }
}
#endif
