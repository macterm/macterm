import AppKit
import Foundation
import GhosttyKit
@testable import Macterm
import os
import Testing

/// `GhosttyApp.readThemeSideColors` reads one side of a `light:X,dark:Y`
/// theme from a real, finalized libghostty config, the way
/// `GhosttyApp.splitThemeColors` builds it: the user's config, then
/// `ThemeResolver.sideLayer` last, against the same config with no side
/// layer.
@MainActor
struct GhosttyAppTests {
    private let directory = TestRunFolder.url
        .appendingPathComponent("macterm-theme-side-\(UUID().uuidString)", isDirectory: true)

    /// Writes `text` to `name` in the test's directory and gives its path.
    private func write(_ name: String, _ text: String) throws -> String {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    /// A finalized config from `files`, loaded in order, then their
    /// `config-file` includes, then `last`, as `GhosttyApp.buildConfig` loads.
    private func makeConfig(_ files: [String], last: String? = nil) throws -> ghostty_config_t {
        let config = try #require(ghostty_config_new())
        for file in files {
            ghostty_config_load_file(config, file)
        }
        ghostty_config_load_recursive_files(config)
        if let last { ghostty_config_load_file(config, last) }
        ghostty_config_finalize(config)
        return config
    }

    /// The colors of the side layer over `user`, nil when the read refuses.
    private func readSide(_ side: String, over user: String) throws -> GhosttyApp.ResolvedColors? {
        let layer = try write("layer", ThemeResolver.sideLayer(side))
        let baseline = try makeConfig([user])
        defer { ghostty_config_free(baseline) }
        let config = try makeConfig([user], last: layer)
        defer { ghostty_config_free(config) }
        return GhosttyApp.readThemeSideColors(from: config, baseline: baseline)
    }

    private func rgb(_ hex: UInt32) -> GhosttyApp.ResolvedColors.RGB {
        .init(r: UInt8((hex >> 16) & 0xFF), g: UInt8((hex >> 8) & 0xFF), b: UInt8(hex & 0xFF))
    }

    /// Two theme files and a user config that names them as a pair and sets
    /// one palette entry of its own.
    private func makeSplit(paletteOverride: String = "palette = 1=#abcdef") throws -> (light: String, dark: String, user: String) {
        let light = try write("Light Side", "background = #f0f0f0\npalette = 0=#101010\npalette = 1=#111111\n")
        let dark = try write("Dark Side", "background = #202020\npalette = 0=#303030\npalette = 1=#313131\n")
        let user = try write("config", "theme = light:\(light),dark:\(dark)\n\(paletteOverride)\n")
        return (light, dark, user)
    }

    @Test
    func theSideLayerReadsTheDarkSideWithTheUsersColorKeysOverIt() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let split = try makeSplit()
        let colors = try #require(try readSide(split.dark, over: split.user))
        #expect(colors.background == rgb(0x202020))
        #expect(colors.palette[0] == rgb(0x303030))
        // A color key of the user's config wins over the theme, as libghostty
        // merges it for the side in use.
        #expect(colors.palette[1] == rgb(0xABCDEF))
    }

    @Test
    func theSideLayerReadsTheLightSide() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let split = try makeSplit(paletteOverride: "")
        let colors = try #require(try readSide(split.light, over: split.user))
        #expect(colors.background == rgb(0xF0F0F0))
        #expect(colors.palette[0] == rgb(0x101010))
        #expect(colors.palette[1] == rgb(0x111111))
    }

    /// libghostty keeps its default colors when it cannot load a theme. They
    /// are not the side's colors, so the read gives nothing.
    @Test
    func aSideThatDoesNotLoadReadsNothing() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let split = try makeSplit()
        let missing = directory.appendingPathComponent("No Such Theme").path
        #expect(try readSide(missing, over: split.user) == nil)
    }

    /// A bad line in the side's theme file leaves a default color in place.
    @Test
    func aBadLineInTheSideReadsNothing() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let split = try makeSplit()
        let broken = try write("Broken Dark", "background = #202020\npalette = 4=zzz\n")
        #expect(try readSide(broken, over: split.user) == nil)
    }

    /// A diagnostic of the user's own config is in both configs, so it does
    /// not stop the read.
    @Test
    func aDiagnosticOfTheUsersConfigDoesNotStopTheRead() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let split = try makeSplit(paletteOverride: "window-theme = bogus\nno-such-key = 1")
        let colors = try #require(try readSide(split.dark, over: split.user))
        #expect(colors.background == rgb(0x202020))
    }

    /// The theme sides that libghostty merged from the files of `files`.
    private func themeSides(_ files: [String]) throws -> ThemeResolver.Sides? {
        let config = try makeConfig(files)
        defer { ghostty_config_free(config) }
        return GhosttyConfigKey.theme("theme").read(from: config)
    }

    /// A pair set in an included file: libghostty loads the include after
    /// the root file, so the include's pair wins over the root's later line,
    /// and the dark side has the user's color key over it.
    @Test
    func aPairInAnIncludeReadsBothSides() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let split = try makeSplit()
        _ = try write("included.conf", "theme = light:\(split.light),dark:\(split.dark)\n")
        let user = try write("root", "config-file = included.conf\ntheme = Root Theme\npalette = 1=#abcdef\n")
        let sides = try #require(try themeSides([user]))
        #expect(sides == ThemeResolver.Sides(light: split.light, dark: split.dark))
        let colors = try #require(try readSide(sides.dark, over: user))
        #expect(colors.background == rgb(0x202020))
        #expect(colors.palette[1] == rgb(0xABCDEF))
    }

    @Test
    func aPlainThemeHasTheSameNameOnBothSides() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let user = try write("config", "theme = Builtin Tango Dark\n")
        #expect(try themeSides([user]) == ThemeResolver.Sides(light: "Builtin Tango Dark", dark: "Builtin Tango Dark"))
    }

    /// libghostty refuses a pair with one side, so it gives no sides.
    @Test
    func aPairWithOneSideReadsNoSides() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let user = try write("config", "theme = dark:Builtin Tango Dark\n")
        #expect(try themeSides([user]) == nil)
    }

    /// Macterm's settings are the overrides, which load after the user's
    /// files and their includes: a `theme` or a `font-size` line of the
    /// user's config does nothing. libghostty has no getter for the font
    /// lists, so for them the test checks only that the lines load.
    @Test
    func theSettingsWinOverTheUsersFilesAndIncludes() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let split = try makeSplit()
        _ = try write("included.conf", "theme = \(split.light)\nfont-size = 30\nfont-family = Monaco\n")
        let user = try write(
            "root",
            "config-file = included.conf\ntheme = \(split.dark)\nfont-size = 20\nfont-family = Menlo\nfont-family-bold = Courier New\n"
        )
        let settings = TerminalSettings(
            lightTheme: split.light,
            darkTheme: split.dark,
            fontFamily: "PT Mono",
            fontSize: 11,
            paddingX: 1,
            paddingY: 2
        )
        let overrides = try write(
            "overrides",
            MactermConfig.overridesBody(windowOpacity: 1, shimDirectory: "/x", terminal: settings)
        )
        let config = try makeConfig([user], last: overrides)
        defer { ghostty_config_free(config) }
        #expect(GhosttyConfigKey.theme("theme").read(from: config) == ThemeResolver.Sides(light: split.light, dark: split.dark))
        // `font-size` is an f32 in libghostty.
        var fontSize: Float = 0
        #expect(ghostty_config_get(config, &fontSize, "font-size", UInt("font-size".utf8.count)))
        #expect(fontSize == 11)
        #expect(ghostty_config_diagnostics_count(config) == 0)
    }

    /// libghostty reads a plain value with a colon as a pair and refuses it.
    /// The settings always write a pair, so a bundled name with a colon
    /// loads, as one theme on both sides and as one side.
    @Test
    func aThemeNameWithAColonLoads() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = "Paper Crane: Midnight Ink"
        for settings in [
            TerminalSettings(lightTheme: name, darkTheme: name, fontFamily: "", fontSize: 16, paddingX: 12, paddingY: 12),
            TerminalSettings(lightTheme: name, darkTheme: "eyesclosed", fontFamily: "", fontSize: 16, paddingX: 12, paddingY: 12),
        ] {
            let overrides = try write(
                "overrides",
                MactermConfig.overridesBody(windowOpacity: 1, shimDirectory: "/x", terminal: settings)
            )
            let config = try makeConfig([overrides])
            defer { ghostty_config_free(config) }
            #expect(ghostty_config_diagnostics_count(config) == 0)
            #expect(GhosttyConfigKey.theme("theme").read(from: config)
                == ThemeResolver.Sides(light: settings.lightTheme, dark: settings.darkTheme))
        }
    }

    /// The user's color keys still apply over the theme of the settings.
    @Test
    func theUsersColorKeysApplyOverTheThemeOfTheSettings() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let split = try makeSplit()
        let user = try write("root", "theme = \(split.light)\npalette = 1=#abcdef\n")
        let settings = TerminalSettings(
            lightTheme: split.dark,
            darkTheme: split.dark,
            fontFamily: "",
            fontSize: 16,
            paddingX: 12,
            paddingY: 12
        )
        let overrides = try write(
            "overrides",
            MactermConfig.overridesBody(windowOpacity: 1, shimDirectory: "/x", terminal: settings)
        )
        let config = try makeConfig([user], last: overrides)
        defer { ghostty_config_free(config) }
        let colors = GhosttyApp.readColors(from: config)
        #expect(colors.background == rgb(0x202020))
        #expect(colors.palette[0] == rgb(0x303030))
        #expect(colors.palette[1] == rgb(0xABCDEF))
    }

    /// A preview of a theme lives in memory: it writes no file and no
    /// preference, and its end gives the app and each surface the app's
    /// config again.
    @Test
    func aThemePreviewGoesBackToTheConfigOfTheApp() throws {
        let app = GhosttyApp.shared
        let original = try #require(app.config)
        let overrides = MactermConfig.shared.overridesURL
        let before = try String(contentsOf: overrides, encoding: .utf8)
        let light = Preferences.shared.terminalLightTheme
        let (view, window) = try makeLiveView()
        defer {
            view.destroySurface()
            window.close()
        }

        app.previewTheme("Builtin Tango Light")
        #expect(app.isPreviewingTheme)
        let preview = try #require(app.config(disabledCursor: false))
        #expect(preview != original)
        #expect(try String(contentsOf: overrides, encoding: .utf8) == before)
        #expect(Preferences.shared.terminalLightTheme == light)

        app.previewTheme(nil)
        #expect(!app.isPreviewingTheme)
        #expect(app.config == original)
        #expect(app.config(disabledCursor: false) == original)
    }

    /// A reload gives every surface the new config, so it ends a preview.
    @Test
    func aReloadEndsAThemePreview() throws {
        let app = GhosttyApp.shared
        app.previewTheme("Paper Crane: Midnight Ink")
        #expect(app.isPreviewingTheme)
        app.reloadConfig()
        #expect(!app.isPreviewingTheme)
        let config = try #require(app.config)
        #expect(app.config(disabledCursor: false) == config)
    }

    /// The look of the window follows the background of the theme in use, for
    /// each pair of macOS look and theme look. The surfaces keep the scheme
    /// of macOS, so they show the side that the user chose for it.
    @Test
    func theWindowFollowsTheBackgroundOfTheSideInUse() throws {
        let light = "Builtin Tango Light"
        // The name has a colon, so it loads only in a pair.
        let dark = "Paper Crane: Midnight Ink"
        try withThemes(light: light, dark: dark) { app in
            #expect(app.windowScheme(forSystem: .light) == .light)
            #expect(app.windowScheme(forSystem: .dark) == .dark)
        }
        try withThemes(light: dark, dark: light) { app in
            #expect(app.windowScheme(forSystem: .light) == .dark)
            #expect(app.windowScheme(forSystem: .dark) == .light)
            #expect(app.terminalScheme(forSystem: .light) == .light)
            #expect(app.terminalScheme(forSystem: .dark) == .dark)
            // The session override wins over the background.
            app.setWindowThemeOverride(.system)
            defer { app.setWindowThemeOverride(nil) }
            #expect(app.windowScheme(forSystem: .light) == .light)
            #expect(app.windowScheme(forSystem: .dark) == .dark)
        }
        for (theme, look) in [(light, ThemeResolver.Scheme.light), (dark, .dark)] {
            try withThemes(light: theme, dark: theme) { app in
                #expect(app.windowScheme(forSystem: .light) == look)
                #expect(app.windowScheme(forSystem: .dark) == look)
            }
        }
    }

    /// The side layer keeps the `window-theme` that the user wrote, which
    /// libghostty turns from `auto` into `system` for a split.
    @Test(arguments: [("", "auto"), ("window-theme = system", "system"), ("window-theme = dark", "dark")])
    func theSideLayerKeepsTheWindowThemeOfTheUser(line: String, expected: String) throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let split = try makeSplit(paletteOverride: line)
        let layer = try write("layer", ThemeResolver.sideLayer(split.light))
        let config = try makeConfig([split.user], last: layer)
        defer { ghostty_config_free(config) }
        #expect(WindowTheme.key.read(from: config) == expected)
        let merged = try makeConfig([split.user])
        defer { ghostty_config_free(merged) }
        #expect(WindowTheme.key.read(from: merged) == (expected == "auto" ? "system" : expected))
    }

    /// Runs `body` with the app's config on two themes of the settings.
    private func withThemes(light: String, dark: String, _ body: (GhosttyApp) throws -> Void) throws {
        let app = GhosttyApp.shared
        let preferences = Preferences.shared
        let saved = (preferences.terminalLightTheme, preferences.terminalDarkTheme)
        func set(_ light: String, _ dark: String) {
            preferences.terminalLightTheme = light
            preferences.terminalDarkTheme = dark
            app.reloadConfig()
        }
        defer { set(saved.0, saved.1) }
        set(light, dark)
        try body(app)
    }

    /// A new surface starts with the scheme of the terminal, so it asks for no
    /// soft reload. A change of the scheme gives each surface one reload of
    /// its own.
    @Test
    func aNewSurfaceOnDarkAsksForNoReload() throws {
        let app = GhosttyApp.shared
        app.setWindowThemeOverride(.light)
        defer { app.setWindowThemeOverride(nil) }
        // The addresses of surfaces that are gone can come again.
        let start = GhosttyCallbacks.softReloadsForTesting.withLock(\.count)
        func reloads(of view: GhosttyTerminalNSView) -> Int {
            let address = UInt(bitPattern: view.surface)
            return GhosttyCallbacks.softReloadsForTesting.withLock { $0.dropFirst(start).count { $0 == address } }
        }
        let (first, firstWindow) = try makeLiveView()
        defer {
            first.destroySurface()
            firstWindow.close()
        }
        first.syncColorScheme()
        #expect(reloads(of: first) == 0)

        app.setWindowThemeOverride(.dark)
        #expect(reloads(of: first) == 1)
        let (second, secondWindow) = try makeLiveView()
        defer {
            second.destroySurface()
            secondWindow.close()
        }
        second.syncColorScheme()
        #expect(reloads(of: second) == 0)

        app.setWindowThemeOverride(.light)
        #expect(reloads(of: first) == 2)
        #expect(reloads(of: second) == 1)
    }

    /// A surface made in the same turn as a change of the scheme keeps its
    /// options. libghostty builds the config of a surface again, with no
    /// options, when the app has a new scheme and a config of the old one.
    @Test
    func aSurfaceMadeAtAChangeOfTheSchemeKeepsItsStartCommand() async throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        view.wantsLayer = true
        var surface: ghostty_surface_t?
        Self.written.withLock { $0 = "" }
        try withThemes(light: "Builtin Tango Light", dark: "Paper Crane: Midnight Ink") { app in
            app.setWindowThemeOverride(.light)
            defer { app.setWindowThemeOverride(nil) }
            app.setWindowThemeOverride(.dark)
            let core = try #require(app.app)
            var config = ghostty_surface_config_new()
            config.platform_tag = GHOSTTY_PLATFORM_MACOS
            config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(view).toOpaque()))
            config.scale_factor = 1
            config.initial_width_px = 600
            config.initial_height_px = 400
            PreviewSurfaceView.enableManualIO(&config)
            config.manual_write = { _, bytes, count in
                let text = String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
                GhosttyAppTests.written.withLock { $0 += text }
            }
            surface = "start-command\n".withCString { input in
                config.initial_input = input
                return ghostty_surface_new(core, &config)
            }
        }
        let made = try #require(surface)
        defer { ghostty_surface_free(made) }
        for _ in 0 ..< 200 where !Self.written.withLock({ $0.contains("start-command") }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(Self.written.withLock { $0.contains("start-command") })
    }

    /// What the surface of a test wrote to its session.
    nonisolated private static let written = OSAllocatedUnfairLock(initialState: "")

    /// A view with a manual surface, in a window that is never on screen.
    private func makeLiveView() throws -> (GhosttyTerminalNSView, NSWindow) {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "preview-test")
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.holdSurfaceCreation()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        try #require(view.makeManualSurfaceForTesting())
        return (view, window)
    }

    @Test
    func noThemeLineReadsNoSides() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let user = try write("config", "font-size = 14\n")
        #expect(try themeSides([user]) == nil)
    }
}
