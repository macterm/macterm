import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct SidebarProjectActionTests {
    /// The new-tab action of a header shows only on a live row with the
    /// pointer on the row.
    @Test
    func the_new_tab_action_shows_only_under_the_pointer() {
        #expect(SidebarProjectAction.isRevealed(isInteractive: true, isHovered: true))
        #expect(!SidebarProjectAction.isRevealed(isInteractive: true, isHovered: false))
        #expect(!SidebarProjectAction.isRevealed(isInteractive: false, isHovered: true))
    }

    /// The two toggles that hid the buttons are gone (Ethan, issue 1361).
    /// A user who turned them off has a stored `false`, which hides nothing:
    /// the plus button is at the foot of the sidebar, and the trailing end
    /// of a project row takes the press for its New Tab button. The window
    /// here has no split view, so the footer is the SwiftUI bar, never
    /// `SidebarFooterAccessory`.
    @Test(arguments: [false, true])
    func a_stored_false_of_the_old_toggles_hides_no_button(isOverlay: Bool) async throws {
        let keys = ["macterm.sidebar.showNewProjectButton", "macterm.sidebar.showProjectNewTabButton"]
        for key in keys {
            Preferences.defaults.set(false, forKey: key)
        }
        defer { for key in keys {
            Preferences.defaults.removeObject(forKey: key)
        } }

        let state = TestModel.appState()
        let store = TestModel.projectStore(state)
        _ = try #require(store.create(name: "admin", path: "/tmp"))
        let windowState = WindowState()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(
            rootView: SidebarContent(presentation: windowState.sidebar, isInteractive: true, isOverlay: isOverlay)
                .environment(state)
                .environment(windowState)
                .environment(store)
        )
        window.alphaValue = 0
        window.orderFrontRegardless()

        // The button comes a turn after the window, when the accessory
        // answers (`SidebarFooterAccessory`). The bar that it comes in makes
        // the rows' views again, so the rows are read after it.
        for _ in 0 ..< 100 where Self.views(SidebarAddButton.PressButton.self, in: window.contentView).isEmpty {
            try? await Task.sleep(for: .milliseconds(20))
        }

        func projectCell() -> SidebarHostingCell? {
            window.contentView?.layoutSubtreeIfNeeded()
            return Self.views(SidebarHostingCell.self, in: window.contentView).first {
                if case .project = $0.item { $0.bounds.width > 0 } else { false }
            }
        }
        for _ in 0 ..< 100 where projectCell() == nil {
            try? await Task.sleep(for: .milliseconds(20))
        }

        let plus = try #require(Self.views(SidebarAddButton.PressButton.self, in: window.contentView).first)
        #expect(plus.bounds.width > 0 && !plus.isHiddenOrHasHiddenAncestor)

        let cell = try #require(projectCell(), "the sidebar has the row of the project")
        func hit(x: CGFloat) -> NSView? {
            cell.hitTest(cell.convert(NSPoint(x: x, y: cell.bounds.midY), to: cell.superview))
        }
        #expect(hit(x: cell.bounds.maxX - SidebarProjectAction.trailingZone / 2) != nil)
        #expect(hit(x: cell.bounds.midX) == nil, "the rest of the row passes the press to the outline view")
    }

    private static func views<V: NSView>(_ type: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }
}
