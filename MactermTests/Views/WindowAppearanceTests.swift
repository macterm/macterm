import AppKit
@testable import Macterm
import Testing

@MainActor
struct WindowAppearanceTests {
    private let dark = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    private let light = NSColor(srgbRed: 0.98, green: 0.98, blue: 0.97, alpha: 1)

    /// A window that waits for its sidebar stays hidden for
    /// `sidebarHoldLimit` at most, and then shows with the alpha that it
    /// had (issue 1325). Its plan never comes here, as a server that does
    /// not answer.
    @Test
    func a_window_held_for_its_sidebar_shows_at_the_limit() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 200, height: 200),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.5
        defer {
            WindowAppearance.forgetSidebarWidthRestore(for: window)
            window.close()
        }
        WindowAppearance.holdUntilSidebarRestored(window)
        WindowAppearance.armSidebarWidthRestore(for: window) { nil }
        #expect(window.alphaValue == 0)
        try await Task.sleep(for: .seconds(WindowAppearance.sidebarHoldLimit / 2))
        #expect(window.alphaValue == 0)
        let deadline = Date().addingTimeInterval(WindowAppearance.sidebarHoldLimit + 2)
        while window.alphaValue == 0, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(window.alphaValue == 0.5)
    }

    /// Where the titlebar shows the terminal, the title takes the scheme of
    /// the terminal background, as Ghostty.app's transparent titlebar does.
    @Test
    func theTitleFollowsTheTerminalBackground() {
        #expect(WindowAppearance.titleAppearanceName(background: dark, titlebarBackgroundShown: false) == .darkAqua)
        #expect(WindowAppearance.titleAppearanceName(background: light, titlebarBackgroundShown: false) == .aqua)
    }

    /// Where AppKit paints its own titlebar background, the title is on
    /// chrome and keeps the window's appearance.
    @Test
    func theTitleOnAppKitsTitlebarKeepsTheWindowAppearance() {
        #expect(WindowAppearance.titleAppearanceName(background: dark, titlebarBackgroundShown: true) == nil)
        #expect(WindowAppearance.titleAppearanceName(background: light, titlebarBackgroundShown: true) == nil)
    }

    /// The quick terminal's panel has the look of the main windows, not of
    /// macOS (UI review 1254). With another look, the text colors of a
    /// Markdown pane do not go with the theme, and the pane fills itself white.
    @Test(arguments: [WindowTheme.Override.light, .dark])
    func theQuickTerminalPanelHasTheLookOfTheWindows(_ look: WindowTheme.Override) {
        let app = GhosttyApp.shared
        let saved = app.windowThemeOverride
        let colors = app.resolvedColors
        app.setWindowThemeOverride(look)
        defer {
            app.setWindowThemeOverride(saved)
            app.resolvedColors = colors
        }
        let panel = QuickTerminalPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
        )
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        WindowAppearance.syncPanel(panel)
        #expect(panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (look == .dark ? .darkAqua : .aqua))
    }

    /// A window whose sidebar waits for its saved width lays out
    /// (`PaneAreas.isLayingOut`, issue 1219), and stops when the restore is
    /// forgotten. A window that never armed a restore does not.
    @Test
    func aWindowLaysOutWhileItsSidebarWaitsForItsWidth() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [], backing: .buffered, defer: true)
        defer { WindowAppearance.forgetSidebarWidthRestore(for: window) }
        #expect(!WindowAppearance.isRestoringSidebarWidth(for: window))
        WindowAppearance.armSidebarWidthRestore(for: window) { .init(width: 240, visible: true) }
        // The window has no split view, so the restore cannot land.
        #expect(WindowAppearance.isRestoringSidebarWidth(for: window))
        WindowAppearance.forgetSidebarWidthRestore(for: window)
        #expect(!WindowAppearance.isRestoringSidebarWidth(for: window))
    }
}
