import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct WindowAppearanceTests {
    private let dark = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    private let light = NSColor(srgbRed: 0.98, green: 0.98, blue: 0.97, alpha: 1)

    /// A restored window has its saved frame before it shows, and SwiftUI's
    /// cascade does not move it from there (issue 1428). AppKit puts the
    /// window back at the frame of its first show when a window goes to full
    /// screen. The window is never ordered front.
    @Test
    func the_first_frame_stays_through_the_cascade() async throws {
        let (window, saved) = try unshownWindow()
        defer { window.close() }
        WindowAppearance.setFirstFrame(saved.descriptor, window: window)
        #expect(window.frame == saved.frame)
        window.cascadeTopLeft(from: NSPoint(x: saved.frame.minX + 90, y: saved.frame.maxY + 40))
        #expect(window.frame == saved.frame)

        // After this turn, a move is one of the user or of the app.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let moved = saved.frame.offsetBy(dx: 25, dy: 15)
        window.setFrame(moved, display: false)
        #expect(window.frame == moved)
    }

    /// AppKit moves a window that reaches under the Dock up when it shows for
    /// the first time. The end of the hold puts it back at its saved frame.
    @Test
    func the_end_of_the_hold_sets_the_first_frame_again() throws {
        let (window, saved) = try unshownWindow()
        defer { window.close() }
        WindowAppearance.holdUntilRestored(window)
        WindowAppearance.setFirstFrame(saved.descriptor, window: window)
        window.setFrame(saved.frame.offsetBy(dx: 0, dy: 40), display: false)
        // The cascade guard still acts in this turn, so change the size too.
        window.setContentSize(NSSize(width: 500, height: 300))
        #expect(window.frame != saved.frame)
        WindowAppearance.forgetSidebarWidthRestore(for: window)
        #expect(window.frame == saved.frame)
        #expect(window.alphaValue == 1)
    }

    /// SwiftUI gives a window that opens a smallest size that is too wide for
    /// a moment, and makes the window that wide. The layout after the restore
    /// of the sidebar takes that limit away. The end of the hold can come
    /// before that layout, and the window then stayed wider (issue 1427).
    @Test
    func the_first_frame_is_not_held_wider_by_a_limit_that_the_next_layout_removes() async throws {
        let (window, saved) = try unshownWindow()
        defer { window.close() }
        WindowAppearance.holdUntilRestored(window)
        WindowAppearance.setFirstFrame(saved.descriptor, window: window)
        // The cascade guard acts in this turn only.
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        let content = LimitRemovingView()
        window.contentView = content
        window.contentMinSize = NSSize(width: saved.frame.width + 74, height: 100)
        window.setContentSize(NSSize(width: saved.frame.width + 74, height: 300))
        window.layoutIfNeeded()
        #expect(window.frame.width == saved.frame.width + 74)
        content.removesLimit = true
        content.needsLayout = true
        WindowAppearance.forgetSidebarWidthRestore(for: window)
        #expect(window.frame == saved.frame)
    }

    /// Takes the smallest size of its window away in its next layout.
    private final class LimitRemovingView: NSView {
        var removesLimit = false

        override func layout() {
            super.layout()
            if removesLimit { window?.contentMinSize = .zero }
        }
    }

    /// With a transparent title bar, AppKit does not record where the user
    /// moves the window (issue 1428). So the bar is not transparent while
    /// AppKit handles a press in it, and it is again after that.
    @Test
    func the_title_bar_is_not_transparent_during_a_press_only() async {
        guard #available(macOS 26.0, *) else { return }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.titlebarAppearsTransparent = true

        let bar = window.contentLayoutRect.maxY
        WindowAppearance.suspendTitleBarTransparency(in: window, forPressAt: NSPoint(x: 200, y: bar - 1))
        #expect(window.titlebarAppearsTransparent)
        WindowAppearance.suspendTitleBarTransparency(in: window, forPressAt: NSPoint(x: 200, y: bar + 5))
        #expect(!window.titlebarAppearsTransparent)
        await withCheckedContinuation { done in RunLoop.main.perform(inModes: [.default]) { done.resume() } }
        #expect(window.titlebarAppearsTransparent)
    }

    /// A window made off the screen, and a frame for it on the screen.
    private func unshownWindow() throws -> (NSWindow, saved: (frame: NSRect, descriptor: String)) {
        let visible = try #require(NSScreen.main).visibleFrame
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.keepOffTiling()
        window.setFrame(NSRect(x: visible.minX + 40, y: visible.minY + 30, width: 640, height: 420), display: false)
        let saved = (window.frame, window.frameDescriptor)
        window.setFrame(NSRect(x: visible.minX, y: visible.minY, width: 900, height: 500), display: false)
        return (window, saved)
    }

    /// The scene makes a window at the frame that `restoreFrame` then gives
    /// it, also when a window manager parked the window or its display is
    /// gone. If the two differ, AppKit records the wrong one (issue 1428).
    @Test
    func the_scene_and_the_restore_agree_on_the_frame() throws {
        let (window, saved) = try unshownWindow()
        defer { window.close() }
        let screen = try #require(NSScreen.main).frame
        let tail = "\(Int(screen.minX)) \(Int(screen.minY)) \(Int(screen.width)) \(Int(screen.height)) "
        let parked = "\(Int(screen.maxX) - 1) \(Int(screen.minY) - 419) 640 420 \(tail)"
        for descriptor in [saved.descriptor, parked, "5000 100 640 420 4000 0 1920 1080 "] {
            WindowAppearance.restoreFrame(descriptor, window: window)
            #expect(WindowAppearance.restoredFrame(of: descriptor) == window.frame, "\(descriptor)")
        }
        #expect(WindowAppearance.restoredFrame(of: "") == nil)
    }

    /// A window saved on a wider display is not wider than the displays that
    /// are there now.
    @Test
    func a_frame_from_a_wider_display_gets_the_width_of_the_displays() throws {
        let displays = NSScreen.screens.map(\.visibleFrame).reduce(CGRect.null) { $0.union($1) }
        let width = Int(displays.width) + 900
        let descriptor = "\(Int(displays.minX)) \(Int(displays.minY)) \(width) 420 0 0 \(width) 1300 "
        let frame = try #require(WindowAppearance.restoredFrame(of: descriptor))
        #expect(frame.minX == displays.minX)
        #expect(frame.width == displays.width)
    }

    /// A window that waits for its sidebar stays hidden for
    /// `restoreHoldLimit` at most, and then shows with the alpha that it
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
        WindowAppearance.holdUntilRestored(window)
        WindowAppearance.armSidebarWidthRestore(for: window) { nil }
        #expect(window.alphaValue == 0)
        let deadline = Date().addingTimeInterval(WindowAppearance.restoreHoldLimit + 2)
        while window.alphaValue == 0, Date() < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(window.alphaValue == 0.5)
    }

    /// A restored window that is not behind the user's window yet stays
    /// hidden after the limit too (issue 1493).
    @Test
    func a_window_that_opens_behind_stays_hidden_after_the_limit() async throws {
        final class Place { var opensBehind = true }
        let place = Place()
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer {
            WindowAppearance.forgetSidebarWidthRestore(for: window)
            window.close()
        }
        WindowAppearance.holdUntilRestored(window, limit: 0.05) { _ in place.opensBehind }
        try await Task.sleep(for: .milliseconds(200))
        #expect(window.alphaValue == 0)
        #expect(window.ignoresMouseEvents)
        place.opensBehind = false
        let start = Date()
        while window.alphaValue == 0, Date().timeIntervalSince(start) < 10 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(window.alphaValue == 1)
        #expect(!window.ignoresMouseEvents)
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
        WindowAppearance.holdUntilRestored(window)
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
