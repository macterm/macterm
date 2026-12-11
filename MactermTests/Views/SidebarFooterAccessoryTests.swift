import AppKit
import Foundation
@testable import Macterm
import Testing

/// In the window's sidebar, the accessory is hard while rows are under the
/// footer and soft while none are (ui-review 0809). This is the test of
/// "rows under the footer".
@MainActor
struct SidebarFooterAccessoryTests {
    /// The rows are 500 pt high and the footer's inset is 72 pt.
    @available(macOS 26.0, *)
    private func under(_ visibleBottom: CGFloat) -> Bool {
        SidebarFooterAccessory.hasRowsUnder(documentHeight: 500, visibleBottom: visibleBottom, bottomInset: 72)
    }

    @Test
    @available(macOS 26.0, *)
    func rows_that_go_on_under_the_footer_are_under_it() {
        #expect(under(400))
        #expect(under(571))
    }

    @Test
    @available(macOS 26.0, *)
    func rows_scrolled_to_the_end_are_not_under_the_footer() {
        #expect(!under(572))
        // A fractional scroll position at the end.
        #expect(!under(571.6))
    }

    @Test
    @available(macOS 26.0, *)
    func rows_that_fit_above_the_footer_are_not_under_it() {
        #expect(!under(900))
    }

    /// In the window's sidebar item the style follows the rows. In the
    /// overlay sidebar's plain item it is always soft, so the rows blur
    /// under the footer as in the `List`: the hard style fills the footer
    /// and hides them (ui-review 0869).
    @Test
    @available(macOS 26.1, *)
    func the_overlay_footer_is_always_soft_and_the_sidebar_footer_follows_the_rows() {
        #expect(SidebarFooterAccessory.edgeStyle(hasRowsUnder: true, inSidebarItem: true) == .hard)
        #expect(SidebarFooterAccessory.edgeStyle(hasRowsUnder: false, inSidebarItem: true) == .soft)
        #expect(SidebarFooterAccessory.edgeStyle(hasRowsUnder: true, inSidebarItem: false) == .soft)
        #expect(SidebarFooterAccessory.edgeStyle(hasRowsUnder: false, inSidebarItem: false) == .soft)
    }

    /// The probe finds the item of the nearest split view controller that
    /// holds it: the overlay sidebar's own item (`SidebarPeekSplit`), as
    /// the window's sidebar item (design 016 §9).
    @Test
    @available(macOS 26.0, *)
    func the_probe_finds_the_item_of_the_split_view_that_holds_it() {
        let rows = NSViewController()
        rows.view = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 400))
        let probe = NSView(frame: .zero)
        rows.view.addSubview(probe)
        let split = NSSplitViewController()
        let item = NSSplitViewItem(viewController: rows)
        split.addSplitViewItem(item)
        #expect(SidebarFooterAccessory.Coordinator.item(holding: probe) == nil, "a view in no window")

        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 200, height: 400),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = split
        #expect(SidebarFooterAccessory.Coordinator.item(holding: probe) === item)

        let loose = NSView(frame: .zero)
        window.contentView?.superview?.addSubview(loose)
        #expect(SidebarFooterAccessory.Coordinator.item(holding: loose) == nil, "a view in no split view")
    }
}
