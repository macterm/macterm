import AppKit
@testable import Macterm
import Testing

@MainActor
struct WindowAppearanceTests {
    private let dark = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    private let light = NSColor(srgbRed: 0.98, green: 0.98, blue: 0.97, alpha: 1)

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

    /// The saved width lands also when the column still animates open, where
    /// one move of the divider does nothing (UI review 1147).
    @Test
    func theSidebarWidthLandsWhileTheColumnOpens() async {
        let controller = NSSplitViewController()
        let sidebar = NSSplitViewItem(sidebarWithViewController: NSViewController())
        sidebar.viewController.view = NSView()
        sidebar.minimumThickness = CGFloat(Preferences.sidebarWidthRange.lowerBound)
        sidebar.maximumThickness = CGFloat(Preferences.sidebarWidthRange.upperBound)
        let content = NSSplitViewItem(viewController: NSViewController())
        content.viewController.view = NSView()
        controller.addSplitViewItem(sidebar)
        controller.addSplitViewItem(content)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setFrame(NSRect(x: 0, y: 0, width: 900, height: 500), display: false)
        sidebar.isCollapsed = true
        controller.view.layoutSubtreeIfNeeded()

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            sidebar.animator().isCollapsed = false
        }
        let applied = await WindowAppearance.applySidebarWidth(260, window: window)

        #expect(applied)
        #expect(abs((WindowAppearance.sidebarWidth(window: window) ?? 0) - 260) < 0.5)
        window.close()
    }

    /// A collapsed column takes no width.
    @Test
    func aCollapsedSidebarTakesNoWidth() async {
        let controller = NSSplitViewController()
        let sidebar = NSSplitViewItem(sidebarWithViewController: NSViewController())
        sidebar.viewController.view = NSView()
        let content = NSSplitViewItem(viewController: NSViewController())
        content.viewController.view = NSView()
        controller.addSplitViewItem(sidebar)
        controller.addSplitViewItem(content)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        sidebar.isCollapsed = true

        #expect(await WindowAppearance.applySidebarWidth(260, window: window) == false)
        window.close()
    }
}
