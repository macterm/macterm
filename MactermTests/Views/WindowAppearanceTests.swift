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
        let deadline = Date().addingTimeInterval(WindowAppearance.sidebarHoldLimit + 2)
        while window.alphaValue == 0, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(window.alphaValue == 0.5)
    }

    enum KeyHolder: CaseIterable {
        case terminal
        case document
        case field
        case other
    }

    /// The release of a held window keeps the keys in a pane of each kind and
    /// in a text field, and takes them from any other view: the view that
    /// AppKit chose at the order-front (UI reviews 1376 and 1399). The text
    /// view of a document is also an `NSText`, so only the terminal needs the
    /// pane check.
    @Test(arguments: KeyHolder.allCases)
    func the_release_keeps_the_keys_only_in_a_pane_or_a_field(_ holder: KeyHolder) throws {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 200),
            styleMask: [.titled], backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        let registry = SurfaceRegistry.shared
        var pane: Pane?
        defer {
            WindowAppearance.forgetSidebarWidthRestore(for: window)
            if let pane { registry.destroySurfaces(of: pane) }
            window.close()
        }
        let content = try #require(window.contentView)
        WindowAppearance.holdUntilSidebarRestored(window)
        switch holder {
        case .terminal: pane = Pane(projectPath: "/tmp", projectID: UUID())
        case .document: pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: "/tmp/README.md")
        case .field,
             .other: break
        }
        let view: NSView = if let pane {
            try #require(registry.surface(for: pane, in: .incubator).content.ensureView())
        } else if holder == .field {
            NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        } else {
            KeyTakingView(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
        }
        view.frame = content.bounds
        content.addSubview(view)
        #expect(window.makeFirstResponder(Self.keyView(in: view)))
        let before = window.firstResponder
        #expect(before is NSView, "the view took no keys")
        WindowAppearance.forgetSidebarWidthRestore(for: window)
        if holder == .other {
            #expect(window.firstResponder === window)
        } else {
            #expect(window.firstResponder === before, "the keys moved to \(String(describing: window.firstResponder))")
        }
    }

    /// The first view in `view` that takes the keys, `view` included.
    private static func keyView(in view: NSView) -> NSView? {
        if view.acceptsFirstResponder { return view }
        return view.subviews.lazy.compactMap { keyView(in: $0) }.first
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

    /// The sweep removes the keys that SwiftUI's names with an address left,
    /// and the sidebar keys of the builds that named the split view. It keeps
    /// every other key.
    @Test(arguments: [
        ("NSSplitView Subview Frames MactermMainSidebar", true),
        ("NSSplitView Subview Frames MactermMainSidebar.2", true),
        ("NSSplitView Subview Frames Foo<(unknown context at $104a1b2c3)>, SidebarNavigationSplitView", true),
        ("NSWindow Frame Foo<(unknown context at $104a1b2c3)>-1-AppWindow-1", true),
        ("NSSplitView Subview Frames com_apple_SwiftUI_Settings_window, SidebarNavigationSplitView", false),
        ("NSWindow Frame com_apple_SwiftUI_Settings_window", false),
        ("NSSplitView Subview Frames MactermMainSidebarOther", false),
        ("macterm.sidebar.width", false),
    ])
    func the_sweep_removes_only_the_stale_autosave_keys(key: String, isStale: Bool) {
        #expect(WindowAppearance.isStaleAutosaveKey(key) == isStale)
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

/// A view that takes the keys, as a button does with keyboard navigation on.
private final class KeyTakingView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
