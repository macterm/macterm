import AppKit
import Foundation
@testable import Macterm
import Testing

/// The sidebar preview's rules (issue 0972): it shows only while the setting
/// is on, each hover wakes the renderers of its tab's panes once and parks
/// them once, and one card follows the pointer from row to row (UI review
/// 0978).
@MainActor
struct SidebarTabPreviewTests {
    /// Each call of the renderer seam, by pane.
    private final class Renders {
        var woken: [UUID: Int] = [:]
        var parked: [UUID: Int] = [:]
    }

    private func tab() -> TerminalTab {
        let tree = build(H(pane("a"), V(pane("b"), pane("c")))).tree
        return TerminalTab(id: UUID(), splitRoot: tree, focusedPaneID: tree.allPanes().first?.id)
    }

    /// Each call of the popover seams.
    private final class Card {
        var opened: [UUID] = []
        var moved: [UUID] = []
        var closes = 0
    }

    /// A preview with no delay and no grace, and seams that count.
    private func fixture(enabled: Bool) -> (SidebarTabPreview, TabCycler, Renders, NSView, NSWindow, () -> [UUID]) {
        let (preview, cycler, renders, anchor, window, _) = cardFixture(enabled: enabled)
        var shown: [UUID] = []
        preview.present = { tab, _ in shown.append(tab.id) }
        preview.move = { tab, _ in shown.append(tab.id) }
        return (preview, cycler, renders, anchor, window, { shown })
    }

    private func cardFixture(enabled: Bool) -> (SidebarTabPreview, TabCycler, Renders, NSView, NSWindow, Card) {
        let cycler = TabCycler()
        let renders = Renders()
        cycler.setRendersForPreview = { pane, on in
            if on { renders.woken[pane.id, default: 0] += 1 } else { renders.parked[pane.id, default: 0] += 1 }
        }
        let preview = SidebarTabPreview(tabCycler: cycler) { nil }
        preview.delay = 0
        preview.closeGrace = 0
        preview.isEnabled = { enabled }
        preview.isReady = { _ in true }
        let card = Card()
        preview.present = { tab, _ in card.opened.append(tab.id) }
        preview.move = { tab, _ in card.moved.append(tab.id) }
        preview.close = { card.closes += 1 }
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 200, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(anchor)
        return (preview, cycler, renders, anchor, window, card)
    }

    @Test
    func with_the_setting_off_a_hover_shows_nothing_and_wakes_nothing() {
        let (preview, cycler, renders, anchor, window, shown) = fixture(enabled: false)
        defer { window.close() }
        let tab = tab()
        preview.pointerEntered(tab, anchor: anchor, aspect: nil)
        #expect(shown().isEmpty)
        #expect(preview.shownTabID == nil)
        #expect(cycler.previewedTabID == nil)
        #expect(renders.woken.isEmpty)
    }

    @Test
    func a_hover_wakes_each_pane_once_and_its_exit_parks_each_once() {
        let (preview, cycler, renders, anchor, window, shown) = fixture(enabled: true)
        defer { window.close() }
        let tab = tab()
        let ids = tab.splitRoot.allPanes().map(\.id)

        preview.pointerEntered(tab, anchor: anchor, aspect: 1.5)
        #expect(shown() == [tab.id])
        #expect(cycler.previewedTabID == tab.id)
        #expect(cycler.isLivePreviewing)
        #expect(ids.allSatisfy { renders.woken[$0] == 1 })
        #expect(renders.parked.isEmpty)

        preview.pointerExited(tab.id)
        #expect(preview.shownTabID == nil)
        #expect(cycler.previewedTabID == nil)
        #expect(!cycler.isLivePreviewing)
        #expect(ids.allSatisfy { renders.woken[$0] == 1 && renders.parked[$0] == 1 })

        // A second exit and a dismiss park nothing more.
        preview.pointerExited(tab.id)
        preview.dismiss()
        #expect(ids.allSatisfy { renders.parked[$0] == 1 })
    }

    @Test
    func a_hover_on_another_row_parks_the_first_tab_and_wakes_the_second() {
        let (preview, _, renders, anchor, window, shown) = fixture(enabled: true)
        defer { window.close() }
        let first = tab()
        let second = tab()
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.pointerEntered(second, anchor: anchor, aspect: nil)
        // The exit of the first row comes after the entry of the second.
        preview.pointerExited(first.id)
        #expect(shown() == [first.id, second.id])
        #expect(preview.shownTabID == second.id)
        #expect(first.splitRoot.allPanes().allSatisfy { renders.woken[$0.id] == 1 && renders.parked[$0.id] == 1 })
        #expect(second.splitRoot.allPanes().allSatisfy { renders.woken[$0.id] == 1 && renders.parked[$0.id] == nil })

        preview.dismiss()
        #expect(second.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })
    }

    @Test
    func an_exit_before_the_delay_shows_nothing_and_wakes_nothing() {
        let (preview, cycler, renders, anchor, window, shown) = fixture(enabled: true)
        defer { window.close() }
        preview.delay = 60
        let tab = tab()
        preview.pointerEntered(tab, anchor: anchor, aspect: nil)
        preview.pointerExited(tab.id)
        #expect(shown().isEmpty)
        #expect(cycler.previewedTabID == nil)
        #expect(renders.woken.isEmpty)
        preview.dismiss()
    }

    @Test
    func a_closed_pane_of_the_previewed_tab_asks_to_end_the_preview() {
        let (preview, cycler, _, anchor, window, _) = fixture(enabled: true)
        defer { window.close() }
        let tab = tab()
        let other = self.tab()
        preview.pointerEntered(tab, anchor: anchor, aspect: nil)
        #expect(!cycler.forgetPreviews(of: other.splitRoot.allPanes()))
        #expect(cycler.forgetPreviews(of: [tab.splitRoot.allPanes()[1]]))
        preview.dismiss()
        #expect(!cycler.forgetPreviews(of: tab.splitRoot.allPanes()))
    }

    @Test
    func a_cycle_of_recent_tab_ends_the_preview() {
        let (preview, cycler, renders, anchor, window, _) = fixture(enabled: true)
        defer { window.close() }
        let tab = tab()
        preview.pointerEntered(tab, anchor: anchor, aspect: nil)
        cycler.startIfNeeded(recency: [UUID(), UUID()], tabs: []) { [] }
        #expect(cycler.previewedTabID == nil)
        #expect(tab.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })
        _ = cycler.finish()
        preview.dismiss()
        #expect(tab.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })
    }

    @Test
    func one_card_follows_the_pointer_across_rows_and_closes_after_the_last_exit() {
        let (preview, _, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 60
        let first = tab()
        let second = tab()
        let third = tab()
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.pointerExited(first.id)
        preview.pointerEntered(second, anchor: anchor, aspect: nil)
        preview.pointerExited(second.id)
        preview.pointerEntered(third, anchor: anchor, aspect: nil)
        #expect(card.opened == [first.id])
        #expect(card.moved == [second.id, third.id])
        #expect(card.closes == 0)

        preview.closeGrace = 0
        preview.pointerExited(third.id)
        #expect(card.closes == 1)
        #expect(preview.shownTabID == nil)
    }

    @Test
    func the_card_keeps_its_tab_until_the_next_tab_has_pictures() {
        let (preview, _, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.readyTimeout = 60
        let first = tab()
        let second = tab()
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.isReady = { _ in false }
        preview.pointerEntered(second, anchor: anchor, aspect: nil)
        #expect(preview.shownTabID == first.id)
        #expect(card.moved.isEmpty)
        #expect(card.closes == 0)

        // At the timeout, the card shows the tab with what it has.
        preview.readyTimeout = 0
        let third = tab()
        preview.pointerEntered(third, anchor: anchor, aspect: nil)
        #expect(card.moved == [third.id])
        preview.dismiss()
        #expect(card.closes == 1)
    }

    @Test
    func a_hover_soon_after_an_exit_closed_the_card_shows_with_no_delay() {
        let (preview, _, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        var clock = Date(timeIntervalSince1970: 0)
        preview.now = { clock }
        let first = tab()
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.pointerExited(first.id)
        #expect(card.closes == 1)

        preview.delay = 60
        clock += 0.5
        let second = tab()
        preview.pointerEntered(second, anchor: anchor, aspect: nil)
        #expect(card.opened == [first.id, second.id])
        preview.pointerExited(second.id)

        clock += 5
        let third = tab()
        preview.pointerEntered(third, anchor: anchor, aspect: nil)
        #expect(card.opened == [first.id, second.id])
        preview.dismiss()
    }

    @Test
    func the_card_takes_the_aspect_of_the_tab_from_its_pictures() {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        func preview(_ aspect: CGFloat) -> PanePreview {
            PanePreview(image: image, background: .black, aspectRatio: aspect)
        }
        let one = build(pane("a")).tree
        let a = one.allPanes()[0]
        #expect(PaneMosaic.aspect(of: one, previews: [:]) == nil)
        #expect(PaneMosaic.aspect(of: one, previews: [a.id: preview(2)]) == 2)

        // Side by side at half: the region is twice as wide as the left pane.
        let split = build(H(pane("l"), pane("r"))).tree
        let left = split.allPanes()[0]
        let right = split.allPanes()[1]
        #expect(PaneMosaic.aspect(of: split, previews: [left.id: preview(0.8), right.id: preview(0.8)]) == 1.6)
        // A pane with no picture gives no aspect: no guess for half a split.
        #expect(PaneMosaic.aspect(of: split, previews: [left.id: preview(0.8)]) == nil)
        #expect(PaneMosaic.aspect(of: split, previews: [
            left.id: PanePreview(image: nil, background: .black, aspectRatio: 0.8), right.id: preview(0.8),
        ]) == nil)

        // One over the other, the top at a quarter: the region is a quarter
        // as wide, in proportion, as the top pane.
        let stack = build(V(pane("t"), pane("b"), ratio: 0.25)).tree
        let top = stack.allPanes()[0]
        let bottom = stack.allPanes()[1]
        #expect(PaneMosaic.aspect(of: stack, previews: [top.id: preview(8), bottom.id: preview(8.0 / 3)]) == 2)
    }

    @Test
    func the_card_stays_while_the_pointer_is_on_a_row_with_no_preview() {
        let (preview, _, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 0.05
        let tab = tab()
        preview.pointerEntered(tab, anchor: anchor, aspect: nil)
        preview.pointerExited(tab.id)
        preview.pointerOnRowWithoutPreview(true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        #expect(card.closes == 0)
        #expect(preview.shownTabID == tab.id)

        preview.pointerOnRowWithoutPreview(false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        #expect(card.closes == 1)
        #expect(preview.shownTabID == nil)
    }

    @Test
    func a_closed_pane_of_the_shown_tab_is_one_that_the_card_involves() {
        let (preview, _, _, anchor, window, _) = cardFixture(enabled: true)
        defer { window.close() }
        let tab = tab()
        let other = self.tab()
        preview.pointerEntered(tab, anchor: anchor, aspect: nil)
        #expect(preview.involves([tab.splitRoot.allPanes()[2]]))
        #expect(!preview.involves(other.splitRoot.allPanes()))
        preview.dismiss()
        #expect(!preview.involves(tab.splitRoot.allPanes()))
    }
}
