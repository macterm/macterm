#if DEBUG
import AppKit
import GhosttyKit
import IOSurface
@testable import Macterm
import Testing

/// A window with a given number of pixels for each point, or that of the
/// screen. A CI runner has a 1x screen.
private final class ScaledWindow: NSWindow {
    var scale: CGFloat?
    override var backingScaleFactor: CGFloat { scale ?? super.backingScaleFactor }
}

/// The colors that a program set or reset (OSC 4, 10, 11, 21 and their
/// resets), over a reload of the config and with no output after a reset, on
/// a manual surface (`makeManualSurfaceForTesting`) with no pty and no
/// session. The tests are `async`, because the callbacks give a report to
/// the main queue. A reload gives the app's config again to the probe's
/// surface only, as
/// `GhosttyApp.reloadConfig` gives it to each surface: a reload of the app
/// would touch the surfaces of the tests that run between the waits. The
/// tests run one at a time, because two of them change shared state: the
/// theme that a surface reports, and the adaptive background setting.
@MainActor
@Suite(.serialized)
struct GhosttyTerminalNSViewProgramColorTests {
    private typealias Pixel = (r: Int, g: Int, b: Int)

    @MainActor
    private struct Probe {
        let view: GhosttyTerminalNSView

        /// libghostty sends `GHOSTTY_ACTION_CONFIG_CHANGE` for this update.
        func reload(_ config: ghostty_config_t? = GhosttyApp.shared.config) {
            guard let surface = view.surface, let config else { return }
            ghostty_surface_update_config(surface, config)
        }

        /// Gives the surface's callback a background report, as libghostty
        /// gives it.
        func report(_ color: (r: UInt8, g: UInt8, b: UInt8), reset: Bool) {
            let target = ghostty_target_s(tag: GHOSTTY_TARGET_SURFACE, target: ghostty_target_u(surface: surface))
            let change = ghostty_action_color_change_s(
                kind: GHOSTTY_ACTION_COLOR_KIND_BACKGROUND, r: color.r, g: color.g, b: color.b, reset: reset
            )
            let action = ghostty_action_s(tag: GHOSTTY_ACTION_COLOR_CHANGE, action: ghostty_action_u(color_change: change))
            _ = GhosttyApp.sharedCallbacks.action(target: target, action: action)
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

        /// `wait`, with adaptive background on: a test of another suite can turn
        /// it off meanwhile, and that clears the color of every pane.
        func waitForChrome(until done: () -> Bool) async throws {
            try await wait {
                if !Preferences.shared.adaptiveTerminalChromeEnabled {
                    Preferences.shared.adaptiveTerminalChromeEnabled = true
                    return false
                }
                return done()
            }
        }

        /// Runs the app and draws for `seconds`.
        func settle(_ seconds: Double = 0.5) async throws {
            let end = Date(timeIntervalSinceNow: seconds)
            try await wait { Date() > end }
        }

        /// A pixel of the first rows of the last frame, which the test fills
        /// with full blocks. It is the same point at 1x and 2x, in the second
        /// of five rows of one color, so no edge between two colors is near
        /// it.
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

    private func probe(width: CGFloat = 300, height: CGFloat = 200, scale: CGFloat? = nil) throws -> Probe {
        let frame = NSRect(x: 0, y: 0, width: width, height: height)
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "color-test")
        view.frame = frame
        view.holdSurfaceCreation()
        let window = ScaledWindow(
            contentRect: frame.offsetBy(dx: -10000, dy: -10000),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.scale = scale
        window.isReleasedWhenClosed = false
        window.contentView = view
        // The callbacks give the view the reports of the surface.
        try #require(view.makeManualSurfaceForTesting(callbacks: true))
        let surface = try #require(view.surface)
        // The window is not on screen, so the renderer sleeps without this.
        view.rendersForPreview = true
        return Probe(view: view, window: window, surface: surface)
    }

    /// A finalized config with `background`, which the probe's surface can
    /// take as a change of the theme. The caller frees it.
    private func config(background: String, colorSpace: String = "srgb") throws -> ghostty_config_t {
        let file = TestRunFolder.url
            .appendingPathComponent("macterm-program-color-\(UUID().uuidString).conf")
        try "background = \(background)\nwindow-colorspace = \(colorSpace)\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let config = try #require(ghostty_config_new())
        ghostty_config_load_file(config, file.path)
        ghostty_config_finalize(config)
        return config
    }

    /// The 8-bit numbers of `color` in sRGB.
    private static func numbers(_ color: NSColor) throws -> (r: UInt8, g: UInt8, b: UInt8) {
        let srgb = try #require(color.usingColorSpace(.sRGB))
        func byte(_ value: CGFloat) -> UInt8 {
            UInt8((value * 255).rounded())
        }
        return (byte(srgb.redComponent), byte(srgb.greenComponent), byte(srgb.blueComponent))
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
        let before = try #require(probe.pixel())
        #expect(before.g > before.r + 40 && before.g > before.b + 40)

        probe.reload()
        try await probe.settle(1)

        #expect(probe.view.reportedBackgroundColor == reported)
        #expect(Self.near(probe.pixel(), before))
    }

    /// A program resets the background (OSC 111): the pane has no report.
    @Test
    func a_reset_drops_the_report() async throws {
        let probe = try probe()
        defer { probe.close() }
        probe.feed("\u{1B}]11;rgb:20/a0/40\u{1B}\\")
        try await probe.wait { probe.view.reportedBackgroundColor != nil }
        try #require(probe.view.reportedBackgroundColor != nil)
        probe.feed("\u{1B}]111\u{1B}\\")
        try await probe.wait { probe.view.reportedBackgroundColor == nil }
        #expect(probe.view.reportedBackgroundColor == nil)
    }

    /// A program sets exactly the color of the theme, and the theme changes.
    /// The terminal still draws the program's color, so the pane keeps it.
    @Test
    func a_program_that_sets_the_theme_color_keeps_it_over_a_theme_change() async throws {
        let probe = try probe()
        defer { probe.close() }
        let resolved = GhosttyApp.shared.resolvedColors
        defer { GhosttyApp.shared.resolvedColors = resolved }
        let theme = try Self.numbers(GhosttyApp.shared.backgroundColor)
        try #require(theme.r != 0x5A || theme.g != 0x1A || theme.b != 0x99)
        let hex = String(format: "%02x/%02x/%02x", theme.r, theme.g, theme.b)
        probe.feed("\u{1B}]11;rgb:\(hex)\u{1B}\\")
        try await probe.wait { probe.view.reportedBackgroundColor != nil }
        let reported = try #require(probe.view.reportedBackgroundColor)

        let other = try config(background: "#5a1a99")
        defer { ghostty_config_free(other) }
        probe.reload(other)
        try await probe.settle(1)

        #expect(probe.view.reportedBackgroundColor == reported)
    }

    /// The theme background that the pane fill and the frame take is the color
    /// that the renderer draws, and the color of a program with the same
    /// numbers, with Display P3 colors off and on (issue 1519).
    @Test(arguments: [false, true])
    func the_theme_background_is_the_color_that_the_renderer_draws(displayP3: Bool) async throws {
        let probe = try probe()
        defer { probe.close() }
        let theme = try config(background: "#224fbc", colorSpace: displayP3 ? "display-p3" : "srgb")
        defer { ghostty_config_free(theme) }
        probe.reload(theme)
        // A full block in reverse video draws in the background color.
        probe.feed(Self.blocks("\u{1B}[7m"))
        try await probe.settle(1)
        let drawn = try #require(probe.pixel())

        // No wait from here: the settings are shared with the other tests.
        let preferences = Preferences.shared
        let app = GhosttyApp.shared
        let saved = (preferences.terminalDisplayP3Colors, app.resolvedColors)
        defer {
            preferences.terminalDisplayP3Colors = saved.0
            app.resolvedColors = saved.1
        }
        preferences.terminalDisplayP3Colors = displayP3
        var colors = GhosttyApp.readColors(from: theme)
        colors.unfocusedSplitFill = colors.background
        app.resolvedColors = colors

        // The frame of the renderer is Display P3.
        let background = try #require(app.backgroundColor.usingColorSpace(.displayP3))
        let shown: Pixel = (
            Int((background.redComponent * 255).rounded()),
            Int((background.greenComponent * 255).rounded()),
            Int((background.blueComponent * 255).rounded())
        )
        #expect(Self.near(shown, drawn), "\(shown), the renderer draws \(drawn)")
        let program = NSColor(srgbRed: 0x22 / 255, green: 0x4F / 255, blue: 0xBC / 255, alpha: 1)
            .withNumbers(in: app.programColorSpace)
        #expect(app.backgroundColor.distance(to: program) < 0.001)
        #expect(app.unfocusedSplitFill.distance(to: program) < 0.001)
        #expect(app.foregroundColor.colorSpace == app.programColorSpace)
        #expect(app.paletteColor(at: 4)?.colorSpace == app.programColorSpace)
        // With no color from a surface, the config of the app gives them.
        app.resolvedColors = nil
        #expect(app.backgroundColor.colorSpace == app.programColorSpace)
        #expect(app.paletteColor(at: 4)?.colorSpace == app.programColorSpace)
    }

    /// A reset and a reload cross on the main queue: the reset still drops
    /// the report.
    @Test
    func a_reset_that_crosses_a_reload_drops_the_report() async throws {
        let probe = try probe()
        defer { probe.close() }
        probe.feed("\u{1B}]11;rgb:20/a0/40\u{1B}\\")
        try await probe.wait { probe.view.reportedBackgroundColor != nil }
        try #require(probe.view.reportedBackgroundColor != nil)

        probe.feed("\u{1B}]111\u{1B}\\")
        probe.reload()
        try await probe.settle(1)

        #expect(probe.view.reportedBackgroundColor == nil)
    }

    /// A program sets and resets the background with the kitty color
    /// protocol (OSC 21), as with OSC 11 and 111.
    @Test
    func a_kitty_color_set_and_reset_reach_the_report() async throws {
        let probe = try probe()
        defer { probe.close() }
        probe.feed("\u{1B}]21;background=rgb:20/a0/40\u{1B}\\")
        try await probe.wait { probe.view.reportedBackgroundColor != nil }
        let reported = try Self.numbers(#require(probe.view.reportedBackgroundColor))
        #expect(reported.r == 0x20 && reported.g == 0xA0 && reported.b == 0x40)

        probe.feed("\u{1B}]21;background=\u{1B}\\")
        try await probe.wait { probe.view.reportedBackgroundColor == nil }
        #expect(probe.view.reportedBackgroundColor == nil)
    }

    /// A reset report drops the report whatever its numbers are (here a
    /// saturated blue), and the chrome shows the color that it sampled.
    @Test
    func a_reset_report_keeps_the_sampled_color() async throws {
        let numbers = (r: UInt8(0x22), g: UInt8(0x4F), b: UInt8(0xBC))
        let enabled = Preferences.shared.adaptiveTerminalChromeEnabled
        Preferences.shared.adaptiveTerminalChromeEnabled = true
        defer { Preferences.shared.adaptiveTerminalChromeEnabled = enabled }
        let probe = try probe()
        defer { probe.close() }
        let sampled = NSColor(srgbRed: 0.1, green: 0.6, blue: 0.2, alpha: 1)
        probe.view.sampledDominantBackgroundColor = sampled

        // The same numbers as a set are a report: the path reaches the view.
        probe.report(numbers, reset: false)
        try await probe.wait { probe.view.reportedBackgroundColor != nil }
        try #require(probe.view.reportedBackgroundColor != nil)

        probe.report(numbers, reset: true)
        try await probe.wait { probe.view.reportedBackgroundColor == nil }
        #expect(probe.view.reportedBackgroundColor == nil)
        let shown = try #require(AdaptiveTerminalChrome.shared.programBackground(of: probe.view)?.usingColorSpace(.sRGB))
        #expect(abs(shown.redComponent - 0.1) < 0.001)
        #expect(abs(shown.greenComponent - 0.6) < 0.001)
    }

    /// Turns adaptive background on for `body`, and gives each probe the
    /// callbacks of a pane.
    private func withAdaptiveBackground(_ probes: [Probe], _ body: () async throws -> Void) async throws {
        let enabled = Preferences.shared.adaptiveTerminalChromeEnabled
        Preferences.shared.adaptiveTerminalChromeEnabled = true
        defer { Preferences.shared.adaptiveTerminalChromeEnabled = enabled }
        for probe in probes {
            let view = probe.view
            view.onBackgroundColorChange = { [weak view] color in
                guard let view else { return }
                AdaptiveTerminalChrome.shared.terminalBackgroundDidChange(color, in: view)
            }
        }
        try await body()
    }

    /// The windows of the probes are not on the screen, as a covered or a
    /// minimized window. Each one shows the color of its own program, and the
    /// theme after the reset (issue 1514).
    @Test
    func a_report_and_its_reset_show_in_a_window_that_no_one_sees() async throws {
        let probes = try [probe(), probe()]
        defer { probes.forEach { $0.close() } }
        var shown: [Int: NSColor] = [:]
        for (index, probe) in probes.enumerated() {
            probe.view.onProgramBackgroundChange = { shown[index] = $0 }
        }
        try await withAdaptiveBackground(probes) {
            probes[0].feed("\u{1B}]11;rgb:20/a0/40\u{1B}\\")
            probes[1].feed("\u{1B}]11;rgb:a0/20/40\u{1B}\\")
            for (index, probe) in probes.enumerated() {
                try await probe.waitForChrome { shown[index] != nil }
                let color = try #require(probe.view.reportedBackgroundColor)
                #expect(shown[index]?.isVisuallyEqual(to: color) == true)
                #expect(GhosttyApp.shared.effectiveBackgroundColor(for: probe.window).isVisuallyEqual(to: color))
            }

            // The first program also painted its cells with the color. The second
            // one painted another color before, and wrote since.
            probes[0].view.sampledDominantBackgroundColor = probes[0].view.reportedBackgroundColor
            probes[1].view.sampledDominantBackgroundColor = NSColor(srgbRed: 0.1, green: 0.2, blue: 0.7, alpha: 1)
            AdaptiveTerminalChrome.shared.terminalDidOutput(probes[1].view)
            probes[0].feed("\u{1B}]111\u{1B}\\")
            try await probes[0].waitForChrome { shown[0] == nil }
            #expect(shown[0] == nil)
            try await probes[1].waitForChrome { shown[1] != nil }
            #expect(shown[1] != nil)
            let theme = GhosttyApp.shared.backgroundColor
            #expect(GhosttyApp.shared.effectiveBackgroundColor(for: probes[0].window).isVisuallyEqual(to: theme))

            probes[1].feed("\u{1B}]111\u{1B}\\")
            try await probes[1].waitForChrome { shown[1] == nil }
            #expect(shown[1] == nil)
        }
    }

    /// The window whose last terminal left has the theme in its tint again.
    @Test
    func the_tint_of_a_window_goes_with_its_last_terminal() async throws {
        let probe = try probe()
        defer { probe.close() }
        try await withAdaptiveBackground([probe]) {
            let theme = GhosttyApp.shared.backgroundColor
            @MainActor
            func tint() -> NSColor {
                GhosttyApp.shared.effectiveBackgroundColor(for: probe.window)
            }
            probe.feed("\u{1B}]11;rgb:20/a0/40\u{1B}\\")
            try await probe.waitForChrome { !tint().isVisuallyEqual(to: theme) }
            #expect(!tint().isVisuallyEqual(to: theme))

            probe.window.contentView = NSView()
            AdaptiveTerminalChrome.shared.paneDidLeave(probe.window)
            try await probe.waitForChrome { tint().isVisuallyEqual(to: theme) }
            #expect(tint().isVisuallyEqual(to: theme))
        }
    }

    /// A removed widget frees its panel with the terminal still in it, so the
    /// pane leaves a window that is in its `dealloc`. A weak reference to the
    /// window made then ends the process (UI review 1528).
    @Test
    func a_window_can_go_with_its_terminal_in_it() async throws {
        let probe = try probe()
        defer { probe.close() }
        try await withAdaptiveBackground([probe]) {
            weak var freed: NSWindow?
            autoreleasepool {
                let window = NSWindow(
                    contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 200),
                    styleMask: .borderless, backing: .buffered, defer: false
                )
                window.isReleasedWhenClosed = false
                window.contentView = SurfaceScrollView(surfaceView: probe.view)
                freed = window
                window.close()
            }
            // A timer or a block of AppKit can hold the window for a short time.
            try await probe.wait { freed == nil }
            #expect(freed == nil)
            #expect(probe.view.window == nil)
        }
    }

    /// A pane keeps its sampled color while no one sees it. After output there,
    /// the next frames give its color, also long after the output.
    @Test
    func a_paint_that_no_one_saw_takes_the_place_of_the_sampled_color() async throws {
        let probe = try probe()
        defer { probe.close() }
        try await withAdaptiveBackground([probe]) {
            let old = NSColor(srgbRed: 0.1, green: 0.2, blue: 0.7, alpha: 1)
            @MainActor
            func seed() {
                probe.view.sampledDominantBackgroundColor = old
                AdaptiveTerminalChrome.shared.terminalDidOutput(probe.view)
            }
            seed()
            probe.feed("\u{1B}[48;2;160;32;64m\u{1B}[2J")
            try await Task.sleep(for: .seconds(AdaptiveTerminalInferenceGate.outputRecencyWindow + 0.1))

            try await probe.waitForChrome {
                // Another test turned the setting off, which clears the color.
                if probe.view.sampledDominantBackgroundColor == nil { seed() }
                AdaptiveTerminalChrome.shared.previewWillCapture(probe.view)
                return probe.view.sampledDominantBackgroundColor.map { $0.redComponent > 0.4 } == true
            }
            let color = try #require(probe.view.sampledDominantBackgroundColor?.usingColorSpace(.sRGB))
            #expect(color.redComponent > color.blueComponent + 0.2)
        }
    }

    /// The hole in the tint is the paint of the frame that shows, and nothing
    /// else: with rows of color on 50% or 90% of the pane, the other rows keep
    /// a layer of color (issue 1549), and when a program ends, its first frame
    /// without paint closes the hole (issue 1523). No sample runs, because the
    /// window is not on the screen.
    @Test(arguments: [1, 2])
    func the_hole_in_the_tint_is_the_paint_of_each_frame(scale: CGFloat) async throws {
        let probe = try probe(width: 600, height: 600, scale: scale)
        defer { probe.close() }
        let backdrop = try Self.backdrop(under: probe)
        let size = ghostty_surface_size(probe.surface)
        let (columns, count) = (Int(size.columns), Int(size.rows))
        try #require(count >= 20 && columns >= 32)
        let clear = "\u{1B}[0m\u{1B}[2J\u{1B}[H"
        let full = "\u{1B}[48;2;32;96;64m\u{1B}[2J"
        /// Each row has paint, but for each `gap`th one, which is empty or has
        /// only text.
        func rows(gap: Int) -> (text: String, share: Double) {
            let text = (1 ... count).reduce(clear) {
                $0 + "\u{1B}[\($1)H" +
                    (!$1.isMultiple(of: gap) ? "\u{1B}[48;2;32;96;64m\u{1B}[K\u{1B}[0m" : $1
                        .isMultiple(of: 2 * gap) ? "+++ HMWB#@ ---" : "")
            }
            return (text, Double(count - count / gap) / Double(count))
        }
        let most = rows(gap: 10)
        let half = rows(gap: 2)
        // The paint of the same rows ends at 70% of the width.
        let end = columns * 7 / 10
        let part = (1 ... count).reduce(most.text) { $0 + "\u{1B}[\($1);\(end)H\u{1B}[K" }
        // 133 characters of the diff have a background: the green that `hole`
        // knows, for each of its colors.
        let greens = [1, 2, 4].map { "\u{1B}]4;\($0);rgb:20/60/40\u{1B}\\" }.joined()
        let diff = clear + greens + Self.gitDiff.replacingOccurrences(of: "\n", with: "\r\n")
        let steps: [(text: String, share: Double)] = [
            (full, 1), most, half, (part, most.share * Double(end - 1) / Double(columns)), (diff, 133 / Double(columns * count)),
            (clear, 0), (full, 1),
        ]
        try await withAdaptiveBackground([probe]) {
            for (text, expected) in steps {
                probe.feed(text)
                try await Self.waitForHole(of: backdrop, in: probe, share: expected)
                let frame = try #require(probe.view.layer?.contents as? IOSurface)
                #expect(frame.width == Int(probe.view.bounds.width * scale))
                let hole = try #require(try Self.hole(of: backdrop, in: probe))
                #expect(abs(hole.share - expected) < 0.01, "the hole is \(hole.share) of the cells, not \(expected)")
                #expect(hole.bare == 0, "\(hole.bare) points show the desktop")
                #expect(hole.double == 0, "\(hole.double) points have two layers")
            }
        }
    }

    /// A pinch moves the picture on the layer before libghostty draws again, and
    /// the hole goes with it in the same turn.
    @Test
    func the_hole_goes_with_a_pinch() async throws {
        let probe = try probe(width: 600, height: 600)
        defer { probe.close() }
        let backdrop = try Self.backdrop(under: probe)
        let rows = Int(ghostty_surface_size(probe.surface).rows)
        try await withAdaptiveBackground([probe]) {
            probe.feed("\u{1B}[2J" + (1 ... rows / 2).map { "\u{1B}[\($0 * 2)H\u{1B}[48;2;32;96;64m\u{1B}[K\u{1B}[0m" }.joined())
            try await Self.waitForHole(of: backdrop, in: probe, share: Double(rows / 2) / Double(rows))
            let before = try #require(backdrop.cutout.regions.first)
            try #require(before.painted.count == rows / 2)
            probe.view.pictureZoom.pinch(by: 1, at: CGPoint(x: 300, y: 300))
            let map = probe.view.pictureZoom.layerMap
            #expect(map.scaleX == 2 && map.scaleY == 2)
            let after = try #require(backdrop.cutout.regions.first)
            let frame = before.frame
            let expected = before.painted.map { rect in
                CGRect(
                    x: frame.minX + (rect.minX - frame.minX) * map.scaleX + map.offsetX,
                    y: frame.maxY - (frame.maxY - rect.maxY) * map.scaleY - map.offsetY - rect.height * map.scaleY,
                    width: rect.width * map.scaleX, height: rect.height * map.scaleY
                ).intersection(frame)
            }.filter { !$0.isEmpty }
            let shown = after.painted.map { $0.intersection(frame) }.filter { !$0.isEmpty }
            #expect(shown.count == expected.count)
            for (shown, expected) in zip(shown, expected) {
                #expect(abs(shown.minX - expected.minX) < 0.01 && abs(shown.maxX - expected.maxX) < 0.01)
                #expect(abs(shown.minY - expected.minY) < 0.01 && abs(shown.maxY - expected.maxY) < 0.01)
            }
            probe.view.pictureZoom.reset()
        }
    }

    /// The tint of a window frame under the view of `probe`.
    private static func backdrop(under probe: Probe) throws -> MactermTintBackdropView {
        let backdrop = MactermTintBackdropView(topOffset: 0)
        try #require(probe.view.superview).addSubview(backdrop, positioned: .below, relativeTo: probe.view)
        backdrop.frame = probe.view.frame
        return backdrop
    }

    /// Waits until the hole is `share` of the cells. No sample runs, so this
    /// also gives the view the color of its program.
    private static func waitForHole(of backdrop: MactermTintBackdropView, in probe: Probe, share: Double) async throws {
        try await probe.waitForChrome {
            // Another test turned the setting off, which clears the color.
            if probe.view.sampledDominantBackgroundColor == nil {
                probe.view.sampledDominantBackgroundColor = NSColor(srgbRed: 0.125, green: 0.375, blue: 0.25, alpha: 0.8)
                AdaptiveTerminalChrome.shared.refreshPresentation(for: [probe.view])
            }
            return (try? hole(of: backdrop, in: probe)).flatMap(\.self).map { abs($0.share - share) < 0.01 } == true
        }
    }

    /// The output of `git diff --color=always` (git 2) with a background for
    /// `color.diff.new`, `old` and `context`. git paints the characters of a
    /// line and not the rest of its row, so an added empty line has paint on
    /// one cell.
    private static let gitDiff = """
    \u{1B}[1mdiff --git a/f.swift b/f.swift\u{1B}[m
    \u{1B}[1mindex 242dfc9..23fea02 100644\u{1B}[m
    \u{1B}[1m--- a/f.swift\u{1B}[m
    \u{1B}[1m+++ b/f.swift\u{1B}[m
    \u{1B}[36m@@ -1,8 +1,10 @@\u{1B}[m
    \u{1B}[37;44m let a = 1\u{1B}[m
    \u{1B}[30;41m-let b = 2\u{1B}[m
    \u{1B}[30;42m+\u{1B}[m\u{1B}[30;42mlet b = 3\u{1B}[m
    \u{1B}[30;42m+\u{1B}[m\u{1B}[30;42mlet c = 4\u{1B}[m
    \u{1B}[37;44m func run() {\u{1B}[m
    \u{1B}[30;41m-    print(a)\u{1B}[m
    \u{1B}[30;42m+\u{1B}[m\u{1B}[30;42m    print(a + c)\u{1B}[m
    \u{1B}[30;42m+\u{1B}[m
    \u{1B}[37;44m     print(b)\u{1B}[m
    \u{1B}[37;44m }\u{1B}[m
    \u{1B}[37;44m \u{1B}[m
    \u{1B}[30;41m-let last = true\u{1B}[m
    \u{1B}[30;42m+\u{1B}[m\u{1B}[30;42mlet last = false\u{1B}[m
    """

    /// Compares the hole in the tint with the pixels of the frame that shows.
    /// `share` is the hole as a part of the cells, without the padding.
    /// `bare` counts the points in the hole that the frame does not paint, and
    /// `double` those outside it that have the color of a cell background.
    private static func hole(
        of backdrop: MactermTintBackdropView, in probe: Probe
    ) throws -> (share: Double, bare: Int, double: Int)? {
        guard let region = backdrop.cutout.regions.first, let frame = probe.view.layer?.contents as? IOSurface else { return nil }
        let scale = try #require(probe.view.layer?.contentsScale)
        frame.lock(options: .readOnly, seed: nil)
        defer { frame.unlock(options: .readOnly, seed: nil) }
        var (points, inHole, bare, double) = (0, 0, 0, 0)
        for y in stride(from: 1, to: frame.height, by: 3) {
            for x in stride(from: 1, to: frame.width, by: 3) {
                let pixel = frame.baseAddress.assumingMemoryBound(to: UInt8.self) + y * frame.bytesPerRow + x * 4
                let point = CGPoint(
                    x: region.frame.minX + (CGFloat(x) + 0.5) / scale, y: region.frame.maxY - (CGFloat(y) + 0.5) / scale
                )
                let isHole = region.painted.contains { $0.contains(point) }
                points += 1
                if isHole { inHole += 1 }
                if isHole, pixel[3] == 0 { bare += 1 }
                // The background of the rows is green. The text is gray or
                // cyan.
                if !isHole, pixel[3] > 0, Int(pixel[1]) > Int(pixel[2]) + 20, Int(pixel[1]) > Int(pixel[0]) + 20 { double += 1 }
            }
        }
        // Each pixel at the edges of the hole, which the points above can miss.
        for rect in region.painted {
            let left = Int(((rect.minX - region.frame.minX) * scale).rounded()),
                right = Int(((rect.maxX - region.frame.minX) * scale).rounded())
            let top = Int(((region.frame.maxY - rect.maxY) * scale).rounded()),
                bottom = Int(((region.frame.maxY - rect.minY) * scale).rounded())
            let alpha = { (x: Int, y: Int) in
                frame.baseAddress.assumingMemoryBound(to: UInt8.self)[y * frame.bytesPerRow + x * 4 + 3]
            }
            for x in left ..< right {
                bare += (alpha(x, top) == 0 ? 1 : 0) + (alpha(x, bottom - 1) == 0 ? 1 : 0)
            }
            for y in top ..< bottom {
                bare += (alpha(left, y) == 0 ? 1 : 0) + (alpha(right - 1, y) == 0 ? 1 : 0)
            }
        }
        let size = ghostty_surface_size(probe.surface)
        let cells = Int(size.columns) * Int(size.cell_width_px) * Int(size.rows) * Int(size.cell_height_px)
        return (Double(inHole) / Double(points) * Double(frame.width * frame.height) / Double(cells), bare, double)
    }

    /// The tint of a widget is its margin and its round corners, so it takes
    /// the color of its program (issue 1522). No other window takes it.
    @Test
    func a_widget_takes_the_color_of_its_program() async throws {
        let probe = try probe()
        defer { probe.close() }
        let panel = DesktopWidgetPanel(
            widget: DesktopWidget(span: .initial, topLeft: CGPoint(x: -10000, y: -10000)), appState: TestModel.appState()
        )
        defer {
            panel.contentView = nil
            panel.close()
            GhosttyApp.shared.forgetAdaptiveBackgroundColor(for: panel)
        }
        panel.contentView = probe.view
        try await withAdaptiveBackground([probe]) {
            let theme = GhosttyApp.shared.backgroundColor
            @MainActor
            func tint() -> NSColor {
                GhosttyApp.shared.effectiveBackgroundColor(for: panel)
            }
            probe.feed("\u{1B}]11;rgb:c0/30/a0\u{1B}\\")
            try await probe.waitForChrome { !tint().isVisuallyEqual(to: theme) }
            let color = tint()
            #expect(!color.isVisuallyEqual(to: theme))
            #expect(GhosttyApp.shared.adaptiveBackgroundColor.map { !$0.isVisuallyEqual(to: color) } ?? true)
            WindowAppearance.syncDesktopWidget(panel)
            let backdrop = try #require(
                probe.view.superview?.subviews.compactMap { $0 as? MactermTintBackdropView }.first
            )
            let drawn = try #require(backdrop.subviews.first?.layer?.backgroundColor.flatMap(NSColor.init(cgColor:)))
            #expect(drawn.withAlphaComponent(1).isVisuallyEqual(to: color))

            probe.feed("\u{1B}]111\u{1B}\\")
            try await probe.waitForChrome { tint().isVisuallyEqual(to: theme) }
            #expect(tint().isVisuallyEqual(to: theme))
        }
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

    /// A program resets the foreground (OSC 110) or a palette color (OSC
    /// 104) and prints nothing after it. A pane can replay such output after
    /// a reconnect (issue 1524). The rows on the screen get no new output,
    /// but they draw in their first color again. The palette case passed
    /// before patch 0040 too. It stays as a guard.
    @Test(arguments: [
        (set: "\u{1B}]10;rgb:20/40/e0\u{1B}\\", reset: "\u{1B}]110\u{1B}\\", prefix: ""),
        (set: "\u{1B}]4;1;rgb:20/40/e0\u{1B}\\", reset: "\u{1B}]104;1\u{1B}\\", prefix: "\u{1B}[31m"),
    ])
    func a_color_reset_with_no_output_redraws_the_rows(set: String, reset: String, prefix: String) async throws {
        let probe = try probe()
        defer { probe.close() }
        func isSet(_ pixel: Pixel?) -> Bool {
            pixel.map { $0.b > $0.r + 60 && $0.b > $0.g + 60 } == true
        }
        try await probe.wait { probe.pixel() != nil }
        let background = probe.pixel()
        probe.feed(Self.blocks(prefix))
        try await probe.wait {
            probe.pixel().map { !isSet($0) && !Self.near($0, background) } == true
        }
        let before = try #require(probe.pixel())
        probe.feed(set + Self.blocks(prefix))
        try await probe.wait { isSet(probe.pixel()) }
        #expect(isSet(probe.pixel()))

        probe.feed(reset)
        try await probe.wait { Self.near(probe.pixel(), before) }
        #expect(Self.near(probe.pixel(), before))
    }
}
#endif
