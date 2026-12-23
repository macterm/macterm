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

    /// A window with a sidebar column at SwiftUI's own bounds.
    private func sidebarWindow() -> (NSWindow, NSSplitView, NSSplitViewItem) {
        let controller = NSSplitViewController()
        let sidebar = NSSplitViewItem(sidebarWithViewController: NSViewController())
        sidebar.viewController.view = NSView()
        sidebar.minimumThickness = 140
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
        controller.view.layoutSubtreeIfNeeded()
        return (window, controller.splitView, sidebar)
    }

    /// The column takes the bounds of `Preferences.sidebarWidthRange`, so a
    /// drag stops at the minimum, where the toolbar's bubble fits (UI review
    /// 1166: SwiftUI left the minimum at 140 pt).
    @Test
    func theSidebarStopsAtItsMinimum() {
        let (window, split, sidebar) = sidebarWindow()
        defer { window.close() }
        let range = Preferences.sidebarWidthRange

        WindowAppearance.clampSidebarWidth(split: split)
        split.setPosition(140, ofDividerAt: 0)
        split.layoutSubtreeIfNeeded()

        #expect(sidebar.minimumThickness == CGFloat(range.lowerBound))
        #expect(sidebar.maximumThickness == CGFloat(range.upperBound))
        #expect(abs((WindowAppearance.sidebarWidth(window: window) ?? 0) - CGFloat(range.lowerBound)) < 0.5)
    }
}
