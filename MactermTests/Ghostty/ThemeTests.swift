import AppKit
@testable import Macterm
import Observation
import SwiftUI
import Testing

@MainActor
private final class ObservationFlag {
    var wasInvalidated = false
}

@MainActor
struct ThemeTests {
    /// A window to hang the adaptive tint on: it is per-window now (#345), and
    /// the window-agnostic `MactermTheme.nsBg` mirrors the most recently
    /// sampled one, which is what these assertions read.
    private let tintWindow = NSWindow()

    /// Regression: the adaptive tint feeding `.preferredColorScheme` made the
    /// app-wide scheme flap whenever a full-screen TUI's background was
    /// adopted or cleared, which destabilized SwiftUI window management (the
    /// closed Settings window reopened on every app activation, and hotkeys
    /// broke because the WindowGroup window lost its cached identity).
    @Test
    func colorSchemeIgnoresTheTransientAdaptiveTint() {
        let configScheme = MactermTheme.colorScheme
        let opposite: NSColor = configScheme == .dark ? .white : .black

        let previous = GhosttyApp.shared.adaptiveBackgroundColor
        GhosttyApp.shared.adoptAdaptiveBackgroundColor(opposite, for: tintWindow)
        defer { GhosttyApp.shared.adoptAdaptiveBackgroundColor(previous, for: tintWindow) }

        // The in-window chrome color follows the tint…
        #expect(MactermTheme.nsBg.isVisuallyEqual(to: opposite))
        // …but the scene-level scheme must not.
        #expect(MactermTheme.colorScheme == configScheme)
    }

    /// Regression: the quick terminal panel is a separate window whose panes
    /// carry their own adaptive fills, but it was painted with the MAIN
    /// window's tint on the frame it was ordered front — a flash of the
    /// focused tab's TUI background that the next sample took away again.
    /// Window chrome that does not own the tint reads the configured
    /// background instead.
    @Test
    func configuredBackgroundIgnoresTheAdaptiveTint() {
        let configured = MactermTheme.nsConfiguredBg
        let tint: NSColor = configured.isVisuallyEqual(to: .black) ? .white : .black

        let previous = GhosttyApp.shared.adaptiveBackgroundColor
        GhosttyApp.shared.adoptAdaptiveBackgroundColor(tint, for: tintWindow)
        defer { GhosttyApp.shared.adoptAdaptiveBackgroundColor(previous, for: tintWindow) }

        #expect(MactermTheme.nsBg.isVisuallyEqual(to: tint))
        #expect(MactermTheme.nsConfiguredBg.isVisuallyEqual(to: configured))
    }

    /// Regression: SwiftUI reaches the observable adaptive tint through the
    /// static `MactermTheme.nsBg` accessor. Keep that dependency intact so a
    /// tint change invalidates in-window chrome without pretending the user's
    /// persisted Ghostty configuration changed.
    @Test
    func adaptiveTintInvalidatesThemeBackgroundObservation() {
        let previous = GhosttyApp.shared.adaptiveBackgroundColor
        let replacement = previous?.isVisuallyEqual(to: .black) == true ? NSColor.white : .black
        defer { GhosttyApp.shared.adoptAdaptiveBackgroundColor(previous, for: tintWindow) }

        let flag = ObservationFlag()
        withObservationTracking {
            _ = MactermTheme.nsBg
        } onChange: {
            MainActor.assumeIsolated {
                flag.wasInvalidated = true
            }
        }

        GhosttyApp.shared.adoptAdaptiveBackgroundColor(replacement, for: tintWindow)

        #expect(flag.wasInvalidated)
    }

    /// The dim of an unfocused split follows the side of a theme pair at each
    /// change, both ways, also after a surface reported its colors. SwiftUI
    /// draws it again only if the read of the color is observed.
    @Test
    func theSplitDimFollowsEachChangeOfTheThemeSide() throws {
        let app = GhosttyApp.shared
        let preferences = Preferences.shared
        let saved = (preferences.terminalLightTheme, preferences.terminalDarkTheme, app.resolvedColors)
        defer {
            app.setWindowThemeOverride(nil)
            preferences.terminalLightTheme = saved.0
            preferences.terminalDarkTheme = saved.1
            app.reloadConfig()
            app.resolvedColors = saved.2
        }
        preferences.terminalLightTheme = "Builtin Tango Light"
        preferences.terminalDarkTheme = "Builtin Tango Dark"
        app.setWindowThemeOverride(.light)
        app.reloadConfig()
        var shown = try #require(app.splitThemeColors(.light))
        app.adoptResolvedColors(shown)

        for (override, side) in [(WindowTheme.Override.dark, ThemeResolver.Scheme.dark), (.light, .light), (.dark, .dark)] {
            let flag = ObservationFlag()
            withObservationTracking {
                _ = MactermTheme.dimOverlay()
            } onChange: {
                MainActor.assumeIsolated { flag.wasInvalidated = true }
            }

            app.setWindowThemeOverride(override)
            // The report of a surface on the new side.
            let next = try #require(app.splitThemeColors(side))
            #expect(next != shown)
            app.adoptResolvedColors(next)
            shown = next

            #expect(flag.wasInvalidated)
            #expect(try app.unfocusedSplitFill.isVisuallyEqual(to: BundledTheme.rgb(#require(next.background))))
        }
    }

    /// Each side of a theme pair dims with the `unfocused-split-fill` of its
    /// own file, or with its own background when the file does not set one,
    /// before and after a surface reports its colors.
    @Test(arguments: [("#112233", "#445566"), (nil, "#445566"), ("#112233", nil)] as [(String?, String?)])
    func theSplitDimUsesTheFillOfTheSideInUse(light: String?, dark: String?) throws {
        let app = GhosttyApp.shared
        let preferences = Preferences.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macterm-split-fill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let saved = (preferences.terminalLightTheme, preferences.terminalDarkTheme, app.resolvedColors)
        defer {
            app.setWindowThemeOverride(nil)
            preferences.terminalLightTheme = saved.0
            preferences.terminalDarkTheme = saved.1
            app.reloadConfig()
            app.resolvedColors = saved.2
            try? FileManager.default.removeItem(at: folder)
        }
        func theme(_ name: String, background: String, fill: String?) throws -> String {
            let file = folder.appendingPathComponent(name)
            let lines = ["background = \(background)"] + (fill.map { ["unfocused-split-fill = \($0)"] } ?? [])
            try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
            return file.path
        }
        preferences.terminalLightTheme = try theme("light", background: "#fafafa", fill: light)
        preferences.terminalDarkTheme = try theme("dark", background: "#0a0a0a", fill: dark)

        for (override, side, expected) in [
            (WindowTheme.Override.light, ThemeResolver.Scheme.light, light ?? "#fafafa"),
            (.dark, .dark, dark ?? "#0a0a0a"),
        ] {
            let color = try BundledTheme.rgb(#require(BundledTheme.hex(expected)))
            app.setWindowThemeOverride(override)
            app.reloadConfig()
            app.resolvedColors = nil
            #expect(app.unfocusedSplitFill.isVisuallyEqual(to: color))
            try app.adoptResolvedColors(#require(app.splitThemeColors(side)))
            #expect(app.unfocusedSplitFill.isVisuallyEqual(to: color))
            // The fill of the theme comes before a program's own background.
            let set = side == .light ? light : dark
            #expect(app.unfocusedSplitFill(over: .magenta).isVisuallyEqual(to: set == nil ? .magenta : color))
        }
    }
}
