import AppKit
@testable import Macterm
import Testing

/// The two entry points differ in what a missing window MEANS, and the
/// difference is the whole bug behind #377.
@MainActor
struct FocusRestorationTests {
    private func makePane() -> Pane {
        Pane(projectPath: TestRunFolder.path, projectID: UUID())
    }

    /// An offscreen window that can take first responder. Released by the test
    /// (`isReleasedWhenClosed` off, so ARC owns it).
    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }

    /// The sidebar's rows, as a view that takes the keys.
    private final class SidebarStandIn: NSView {
        override var acceptsFirstResponder: Bool { true }
    }

    private func settle(_ isDone: () -> Bool) async {
        for _ in 0 ..< 100 where !isDone() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The regression: `makeNSView` asks for focus a run-loop tick after
    /// building the view, and SwiftUI has often not added the host to the
    /// window by then. Resolving the window lazily is what lets the restore
    /// wait for it — the pane is focused the moment its view lands, with no
    /// click.
    @Test
    func restoring_when_attached_waits_for_the_view_to_reach_a_window() async {
        let pane = makePane()
        let view = SurfaceRegistry.shared.ensureView(of: pane)
        let window = makeWindow()

        // Asked for while the view is in no window at all, exactly as the
        // representable asks for it.
        #expect(view.window == nil)
        FocusRestoration.restoreFocusWhenAttached(SurfaceRegistry.shared.surfaces(of: pane)[0])

        window.contentView?.addSubview(view)
        await settle { window.firstResponder === view }
        #expect(window.firstResponder === view)
    }

    /// The counterpart contract: a caller that names the window itself means
    /// "no target" by nil, and must not be handed whatever window turns up
    /// later.
    @Test
    func restoring_into_a_named_window_does_not_retry_when_there_is_none() async {
        let pane = makePane()
        let view = SurfaceRegistry.shared.ensureView(of: pane)
        let window = makeWindow()

        FocusRestoration.restoreFocus(to: pane.id, finder: { pane }, in: nil)

        window.contentView?.addSubview(view)
        await settle { window.firstResponder === view }
        #expect(window.firstResponder !== view)
    }

    /// A tab that the user selects in the sidebar shows its pane, and the
    /// render of the pane does not take the keys from the sidebar (Ethan in
    /// issue 0820).
    @Test
    func the_render_of_a_pane_that_the_sidebar_selected_leaves_the_keys_in_the_sidebar() async {
        let pane = makePane()
        let view = SurfaceRegistry.shared.ensureView(of: pane)
        let window = makeWindow()
        let sidebar = SidebarStandIn(frame: NSRect(x: 0, y: 0, width: 100, height: 300))
        window.contentView?.addSubview(sidebar)
        #expect(window.makeFirstResponder(sidebar))

        FocusRestoration.keepSidebarKeys(over: pane.id, in: window)
        window.contentView?.addSubview(view)
        FocusRestoration.restoreFocusWhenAttached(SurfaceRegistry.shared.surfaces(of: pane)[0])
        try? await Task.sleep(for: .milliseconds(200))
        #expect(window.firstResponder === sidebar)
    }

    /// The hold is for that pane only: a new pane (a new tab, a split)
    /// takes the keys, and the hold ends when a terminal has them.
    @Test
    func a_pane_that_the_sidebar_did_not_select_takes_the_keys_and_ends_the_hold() async {
        let held = makePane()
        let other = makePane()
        let view = SurfaceRegistry.shared.ensureView(of: other)
        let window = makeWindow()
        let sidebar = SidebarStandIn(frame: NSRect(x: 0, y: 0, width: 100, height: 300))
        window.contentView?.addSubview(sidebar)
        window.makeFirstResponder(sidebar)

        FocusRestoration.keepSidebarKeys(over: held.id, in: window)
        window.contentView?.addSubview(view)
        FocusRestoration.restoreFocusWhenAttached(SurfaceRegistry.shared.surfaces(of: other)[0])
        await settle { window.firstResponder === view }
        #expect(window.firstResponder === view)
        #expect(!FocusRestoration.sidebarKeepsKeys(over: held.id, in: window))
    }

    /// A new split's view can reach the window after the focus went back to
    /// another pane (`pane focus` right after `pane split`, issue 1570).
    @Test
    func a_late_restore_of_a_pane_that_lost_the_focus_takes_no_keys() async {
        let pane = makePane()
        let view = SurfaceRegistry.shared.ensureView(of: pane)
        let window = makeWindow()
        var wanted = true
        FocusRestoration.restoreFocusWhenAttached(SurfaceRegistry.shared.surfaces(of: pane)[0]) { wanted }

        wanted = false
        window.contentView?.addSubview(view)
        try? await Task.sleep(for: .milliseconds(200))
        #expect(window.firstResponder !== view)
    }

    /// A new split can come into the window after the user opened the palette
    /// on it. Its render must not take the keys from the palette's field
    /// (issue 1541).
    @Test
    func the_render_of_a_pane_leaves_the_keys_with_an_open_palette() async {
        let pane = makePane()
        let view = SurfaceRegistry.shared.ensureView(of: pane)
        let window = makeWindow()
        let field = SidebarStandIn(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        let state = WindowState()
        state.isCommandPaletteVisible = true
        FocusRestoration.keepKeysForPalette(of: state, in: window)

        window.contentView?.addSubview(view)
        FocusRestoration.restoreFocusWhenAttached(SurfaceRegistry.shared.surfaces(of: pane)[0])
        try? await Task.sleep(for: .milliseconds(200))
        #expect(window.firstResponder === field)

        state.isCommandPaletteVisible = false
        FocusRestoration.restoreFocus(to: pane.id, finder: { pane }, in: window)
        await settle { window.firstResponder === view }
        #expect(window.firstResponder === view)
    }

    /// A restore that code asks for by name (the palette closes, a rename
    /// ends) gives the held pane the keys.
    @Test
    func an_explicit_restore_gives_the_held_pane_the_keys() async {
        let pane = makePane()
        let view = SurfaceRegistry.shared.ensureView(of: pane)
        let window = makeWindow()
        let sidebar = SidebarStandIn(frame: NSRect(x: 0, y: 0, width: 100, height: 300))
        window.contentView?.addSubview(sidebar)
        window.contentView?.addSubview(view)
        window.makeFirstResponder(sidebar)

        FocusRestoration.keepSidebarKeys(over: pane.id, in: window)
        FocusRestoration.restoreFocus(to: pane.id, finder: { pane }, in: window)
        await settle { window.firstResponder === view }
        #expect(window.firstResponder === view)
    }
}
