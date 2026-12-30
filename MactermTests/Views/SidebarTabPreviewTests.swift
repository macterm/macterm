import AppKit
import Foundation
@testable import Macterm
import SwiftUI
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

    /// A row of its own in `window`.
    private func row(in window: NSWindow) -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(view)
        return view
    }

    private func tab() -> TerminalTab {
        let tree = build(H(pane("a"), V(pane("b"), pane("c")))).tree
        return TerminalTab(id: UUID(), splitRoot: tree, focusedPaneID: tree.allPanes().first?.id)
    }

    /// Each call of the popover seams.
    private final class Card {
        var opened: [UUID] = []
        var moved: [UUID] = []
        /// The row of each move, in order with `moved`.
        var movedTo: [NSView] = []
        var closes = 0
    }

    /// A preview with no delay and no grace, a pointer that is on each row
    /// that reports it, and seams that count.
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
        preview.liveDelay = 0
        preview.isUnderPointer = { _ in true }
        preview.hasPictures = { _ in true }
        let card = Card()
        preview.present = { tab, _ in card.opened.append(tab.id) }
        preview.move = { tab, anchor in
            card.moved.append(tab.id)
            card.movedTo.append(anchor)
        }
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

        preview.pointerExited(anchor)
        #expect(preview.shownTabID == nil)
        #expect(cycler.previewedTabID == nil)
        #expect(!cycler.isLivePreviewing)
        #expect(ids.allSatisfy { renders.woken[$0] == 1 && renders.parked[$0] == 1 })

        // A second exit and a dismiss park nothing more.
        preview.pointerExited(anchor)
        preview.dismiss()
        #expect(ids.allSatisfy { renders.parked[$0] == 1 })
    }

    @Test
    func a_hover_on_another_row_parks_the_first_tab_and_wakes_the_second() {
        let (preview, _, renders, _, window, shown) = fixture(enabled: true)
        defer { window.close() }
        let first = tab()
        let firstRow = row(in: window)
        let second = tab()
        let secondRow = row(in: window)
        preview.pointerEntered(first, anchor: firstRow, aspect: nil)
        preview.pointerEntered(second, anchor: secondRow, aspect: nil)
        // The exit of the first row comes after the entry of the second.
        preview.pointerExited(firstRow)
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
        preview.pointerExited(anchor)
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
        cycler.startIfNeeded(recency: [UUID(), UUID()], tabs: [], aspect: nil) { [] }
        #expect(cycler.previewedTabID == nil)
        #expect(tab.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })
        _ = cycler.finish()
        preview.dismiss()
        #expect(tab.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })
    }

    @Test
    func one_card_follows_the_pointer_across_rows_and_closes_after_the_last_exit() {
        let (preview, _, _, _, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 60
        let first = tab()
        let firstRow = row(in: window)
        let second = tab()
        let secondRow = row(in: window)
        let third = tab()
        let thirdRow = row(in: window)
        preview.pointerEntered(first, anchor: firstRow, aspect: nil)
        preview.pointerExited(firstRow)
        preview.pointerEntered(second, anchor: secondRow, aspect: nil)
        preview.pointerExited(secondRow)
        preview.pointerEntered(third, anchor: thirdRow, aspect: nil)
        #expect(card.opened == [first.id])
        #expect(card.moved == [second.id, third.id])
        #expect(card.closes == 0)

        preview.closeGrace = 0
        preview.pointerExited(thirdRow)
        #expect(card.closes == 1)
        #expect(preview.shownTabID == nil)
    }

    /// Issue 1103: the card goes to the row at once, with the pictures of
    /// its last tab, and shows the new tab when its pictures come.
    @Test
    func the_card_moves_at_once_and_keeps_its_tab_until_the_next_tab_has_pictures() {
        let (preview, cycler, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 60
        let first = tab()
        let second = tab()
        let secondRow = row(in: window)
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.hasPictures = { _ in false }
        preview.pointerEntered(second, anchor: secondRow, aspect: nil)
        #expect(preview.shownTabID == first.id)
        #expect(card.moved == [first.id])
        #expect(card.movedTo == [secondRow])
        #expect(card.closes == 0)

        preview.hasPictures = { _ in true }
        cycler.onLiveSample?()
        #expect(card.moved == [first.id, second.id])
        #expect(card.movedTo == [secondRow, secondRow])
        preview.dismiss()
        #expect(card.closes == 1)
    }

    @Test
    func a_hover_soon_after_an_exit_closed_the_card_shows_with_no_delay() {
        let (preview, _, _, _, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        var clock = Date(timeIntervalSince1970: 0)
        preview.now = { clock }
        let first = tab()
        let firstRow = row(in: window)
        preview.pointerEntered(first, anchor: firstRow, aspect: nil)
        preview.pointerExited(firstRow)
        #expect(card.closes == 1)

        preview.delay = 60
        clock += 0.5
        let second = tab()
        let secondRow = row(in: window)
        preview.pointerEntered(second, anchor: secondRow, aspect: nil)
        #expect(card.opened == [first.id, second.id])
        preview.pointerExited(secondRow)

        clock += 5
        let third = tab()
        let thirdRow = row(in: window)
        preview.pointerEntered(third, anchor: thirdRow, aspect: nil)
        #expect(card.opened == [first.id, second.id])
        preview.dismiss()
    }

    @Test
    func the_card_has_the_pane_area_of_the_hovered_window_from_its_first_frame() {
        let (preview, cycler, _, anchor, window, _) = cardFixture(enabled: true)
        defer { window.close() }
        preview.liveDelay = 60
        var aspectAtPresent: CGFloat?
        preview.present = { _, _ in aspectAtPresent = cycler.paneContainerAspect }
        preview.pointerEntered(tab(), anchor: anchor, aspect: 2)
        #expect(aspectAtPresent == 2)
        preview.dismiss()
    }

    @Test
    func every_card_has_the_size_of_the_window_pane_area() {
        // A wide pane area: the width limit decides.
        #expect(SidebarTabPreview.mosaicSize(paneAspect: 2) == CGSize(width: 400, height: 200))
        // A tall pane area: the height limit decides.
        #expect(SidebarTabPreview.mosaicSize(paneAspect: 1) == CGSize(width: 300, height: 300))
        // No pane area measured yet: the fallback aspect.
        let fallback = SidebarTabPreview.mosaicSize(paneAspect: nil)
        #expect(fallback.width == 400)
        #expect(abs(fallback.height - 400 / PaneMosaic.fallbackAspect) < 0.001)
        // A size of zero never gets through.
        #expect(SidebarTabPreview.mosaicSize(paneAspect: 0).height > 0)
    }

    private func waitUntil(_ isDone: () -> Bool) async throws {
        for _ in 0 ..< 250 where !isDone() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Let the timers of a preview with a `closeGrace` of 0.05 s fire.
    private func waitForGrace() async throws {
        try await Task.sleep(for: .milliseconds(300))
    }

    @Test
    func the_card_crosses_a_row_with_no_preview_and_closes_when_the_pointer_rests_there() async throws {
        let (preview, cycler, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 60
        let first = tab()
        let second = tab()
        let secondRow = row(in: window)
        let projectRow = row(in: window)
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.pointerExited(anchor)
        preview.pointerEnteredRowWithoutPreview(projectRow)
        preview.pointerExited(projectRow)
        preview.pointerEntered(second, anchor: secondRow, aspect: nil)
        #expect(card.moved == [second.id])
        #expect(card.closes == 0)

        preview.closeGrace = 0.05
        preview.pointerExited(secondRow)
        preview.pointerEnteredRowWithoutPreview(projectRow)
        try await waitForGrace()
        #expect(card.closes == 1)
        #expect(preview.shownTabID == nil)
        #expect(cycler.previewedTabID == nil)
        #expect(second.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })

        // The pointer is still on the rows: the next tab row needs no delay,
        // and a key can still end that.
        #expect(preview.watchesInput)
        preview.delay = 60
        preview.pointerExited(projectRow)
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        #expect(card.opened == [first.id, first.id])
        preview.pointerExited(anchor)
        try await waitForGrace()
        #expect(!preview.watchesInput)
    }

    /// UI review 1015: a roam at 0.3 s a row woke the renderers of each tab
    /// that it crossed.
    @Test
    func a_roam_moves_the_card_at_once_and_wakes_only_the_tab_where_the_pointer_rests() async throws {
        let (preview, cycler, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 60
        let first = tab()
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        #expect(first.splitRoot.allPanes().allSatisfy { renders.woken[$0.id] == 1 })
        preview.liveDelay = 0.2
        var crossed: [TerminalTab] = []
        var last = anchor
        for _ in 0 ..< 4 {
            let next = tab()
            let nextRow = row(in: window)
            preview.pointerExited(last)
            preview.pointerEntered(next, anchor: nextRow, aspect: nil)
            #expect(preview.shownTabID == next.id)
            #expect(cycler.previewedTabID == nil)
            crossed.append(next)
            last = nextRow
        }
        #expect(card.moved == crossed.map(\.id))
        #expect(renders.woken.count == first.splitRoot.allPanes().count)

        try await waitUntil { cycler.previewedTabID != nil }
        #expect(cycler.previewedTabID == crossed[3].id)
        #expect(crossed[3].splitRoot.allPanes().allSatisfy { renders.woken[$0.id] == 1 })
        #expect(renders.woken.count == 2 * first.splitRoot.allPanes().count)
        preview.dismiss()
        #expect(renders.parked == renders.woken)
    }

    /// UI review 1004: the card stayed at its last row for seconds while the
    /// pointer was on tabs that no window had opened.
    @Test
    func the_card_closes_when_the_pointer_rests_on_a_tab_with_no_picture() async throws {
        let (preview, cycler, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 0.05
        let first = tab()
        let blank = tab()
        let blankRow = row(in: window)
        preview.hasPictures = { $0.id != blank.id }
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.pointerEntered(blank, anchor: blankRow, aspect: nil)
        preview.pointerExited(anchor)
        #expect(card.closes == 0)
        try await waitForGrace()
        #expect(card.closes == 1)
        // The card went to the row with its own pictures (issue 1103).
        #expect(card.moved == [first.id])
        #expect(card.movedTo == [blankRow])
        #expect(preview.shownTabID == nil)

        // The tab still waits, and its first picture opens the card.
        #expect(cycler.previewedTabID == blank.id)
        preview.hasPictures = { _ in true }
        cycler.onLiveSample?()
        #expect(card.opened == [first.id, blank.id])
        preview.dismiss()
        #expect(blank.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })
    }

    @Test
    func a_roam_over_tabs_with_no_picture_does_not_hold_the_card() async throws {
        let (preview, _, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 0.5
        let first = tab()
        preview.hasPictures = { $0.id == first.id }
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        var last = anchor
        // Each row gets less than the grace; all of them get more.
        for _ in 0 ..< 10 where card.closes == 0 {
            let next = row(in: window)
            preview.pointerExited(last)
            preview.pointerEntered(tab(), anchor: next, aspect: nil)
            last = next
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(card.closes == 1)
        preview.dismiss()
    }

    /// UI review 1004: after a roam over tabs with no picture, no card came
    /// back at the rows that had one before.
    @Test
    func the_card_comes_back_at_once_after_a_roam_over_tabs_with_no_picture() {
        let (preview, cycler, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        var clock = Date(timeIntervalSince1970: 0)
        preview.now = { clock }
        let first = tab()
        let blanks = [tab(), tab(), tab()]
        let blankIDs = Set(blanks.map(\.id))
        preview.hasPictures = { !blankIDs.contains($0.id) }
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.delay = 60
        preview.pointerExited(anchor)
        for blank in blanks {
            let blankRow = row(in: window)
            preview.pointerEntered(blank, anchor: blankRow, aspect: nil)
            clock += 3
            preview.pointerExited(blankRow)
        }
        #expect(card.closes == 1)
        #expect(cycler.previewedTabID == nil)
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        #expect(card.opened == [first.id, first.id])

        // A key ends the roam: the next row waits the delay again.
        preview.dismiss()
        preview.pointerEntered(tab(), anchor: row(in: window), aspect: nil)
        #expect(card.opened.count == 2)
        preview.dismiss()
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

    @Test
    func a_tab_with_no_picture_never_gets_the_card() {
        let (preview, cycler, _, _, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        let blank = tab()
        let blankRow = row(in: window)
        preview.hasPictures = { $0.id != blank.id }

        // With no card, none opens.
        preview.pointerEntered(blank, anchor: blankRow, aspect: nil)
        cycler.onLiveSample?()
        #expect(card.opened.isEmpty)
        preview.pointerExited(blankRow)
        #expect(cycler.previewedTabID == nil)

        // With a card, the card goes there with its own tab, and the first
        // picture shows the new tab.
        preview.closeGrace = 60
        let first = tab()
        preview.pointerEntered(first, anchor: row(in: window), aspect: nil)
        preview.pointerEntered(blank, anchor: blankRow, aspect: nil)
        cycler.onLiveSample?()
        #expect(preview.shownTabID == first.id)
        #expect(card.moved == [first.id])
        #expect(card.movedTo == [blankRow])
        preview.hasPictures = { _ in true }
        cycler.onLiveSample?()
        #expect(card.moved == [first.id, blank.id])
        #expect(card.closes == 0)
        preview.dismiss()
    }

    @Test
    func the_card_does_not_move_to_a_row_that_the_pointer_left() {
        let (preview, cycler, renders, _, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 60
        let first = tab()
        let second = tab()
        let secondRow = row(in: window)
        preview.pointerEntered(first, anchor: row(in: window), aspect: nil)
        preview.hasPictures = { _ in false }
        preview.pointerEntered(second, anchor: secondRow, aspect: nil)
        preview.pointerExited(secondRow)
        #expect(second.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })

        // The pictures come while the card waits to close.
        preview.hasPictures = { _ in true }
        cycler.onLiveSample?()
        #expect(card.moved == [first.id])
        #expect(preview.shownTabID == first.id)
        preview.dismiss()
    }

    /// UI review 1015: a busy app gets the hover events of the rows late. The
    /// row is off screen, so the real pointer is not on it.
    @Test
    func a_late_hover_event_of_a_row_that_the_pointer_left_opens_no_card() {
        let (preview, cycler, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.isUnderPointer = { $0.containsPointer }
        preview.pointerEntered(tab(), anchor: anchor, aspect: nil)
        cycler.onLiveSample?()
        #expect(card.opened.isEmpty)
        #expect(renders.woken.isEmpty)
        preview.dismiss()
    }

    /// UI review 1015: the card walked over the rows behind the pointer. The
    /// events of three rows come after the pointer is on the last one.
    @Test
    func late_events_move_the_card_only_to_the_row_under_the_pointer() {
        let (preview, _, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 60
        let first = tab()
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        let tabs = [tab(), tab(), tab()]
        let rows = tabs.map { _ in row(in: window) }
        preview.isUnderPointer = { $0 === rows[2] }
        preview.pointerExited(anchor)
        for (tab, tabRow) in zip(tabs, rows) {
            preview.pointerEntered(tab, anchor: tabRow, aspect: nil)
            if tabRow !== rows[2] { preview.pointerExited(tabRow) }
        }
        #expect(card.moved == [tabs[2].id])
        #expect(card.closes == 0)
        #expect(tabs[0].splitRoot.allPanes().allSatisfy { renders.woken[$0.id] == nil })
        #expect(tabs[1].splitRoot.allPanes().allSatisfy { renders.woken[$0.id] == nil })
        preview.dismiss()
    }

    /// UI review 1015: the picture of a tab is ready after the pointer left
    /// its row, and the exit did not come yet.
    @Test
    func a_picture_that_is_ready_late_shows_only_while_the_pointer_is_on_its_row() {
        let (preview, cycler, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        let slow = tab()
        preview.hasPictures = { _ in false }
        preview.pointerEntered(slow, anchor: anchor, aspect: nil)
        #expect(cycler.previewedTabID == slow.id)

        preview.isUnderPointer = { _ in false }
        preview.hasPictures = { _ in true }
        cycler.onLiveSample?()
        #expect(card.opened.isEmpty)
        #expect(cycler.previewedTabID == nil)
        #expect(slow.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })
        // The late exit changes nothing.
        preview.pointerExited(anchor)
        #expect(card.opened.isEmpty)

        // The pointer comes back, and the picture shows.
        preview.isUnderPointer = { _ in true }
        preview.pointerEntered(slow, anchor: anchor, aspect: nil)
        #expect(card.opened == [slow.id])
        preview.dismiss()
    }

    /// AppKit lost the exit of each row, and no other row reports an entry.
    @Test
    func a_lost_exit_ends_the_hover_on_a_tab_row_and_on_a_project_row() async throws {
        let (preview, cycler, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        let first = tab()
        // The card is not live yet, so no sample can find the pointer gone.
        preview.delay = 0.02
        preview.liveDelay = 60
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        try await waitUntil { preview.shownTabID != nil }
        preview.pointerEntered(tab(), anchor: row(in: window), aspect: nil)
        #expect(cycler.previewedTabID == nil)
        preview.isUnderPointer = { _ in false }
        try await waitUntil { card.closes == 1 }
        #expect(card.closes == 1)
        #expect(!preview.watchesInput)
        #expect(renders.parked == renders.woken)

        // A project row, within the time with no delay.
        preview.isUnderPointer = { _ in true }
        preview.pointerEnteredRowWithoutPreview(row(in: window))
        #expect(preview.watchesInput)
        preview.isUnderPointer = { _ in false }
        try await waitUntil { !preview.watchesInput }
        #expect(!preview.watchesInput)
    }

    @Test
    func a_pointer_that_left_before_the_delay_ended_opens_no_card() async throws {
        let (preview, _, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.delay = 0.05
        preview.watchInterval = 60
        preview.pointerEntered(tab(), anchor: anchor, aspect: nil)
        preview.isUnderPointer = { _ in false }
        try await waitUntil { !preview.watchesInput }
        #expect(card.opened.isEmpty)
        #expect(renders.woken.isEmpty)
        #expect(!preview.watchesInput)
    }

    @Test
    func a_late_event_does_not_end_the_hover_of_the_row_under_the_pointer() {
        let (preview, cycler, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        let first = tab()
        preview.isUnderPointer = { $0 === anchor }
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        let lateRow = row(in: window)
        preview.pointerEntered(tab(), anchor: lateRow, aspect: nil)
        preview.pointerExited(lateRow)
        preview.pointerEnteredRowWithoutPreview(row(in: window))
        #expect(preview.shownTabID == first.id)
        #expect(cycler.previewedTabID == first.id)
        #expect(card.closes == 0)
        preview.dismiss()
    }

    /// The router consumes a keybind, and the preview must see it first.
    @Test
    func a_key_that_a_responder_consumes_ends_the_preview() throws {
        final class Consumer: KeyResponder {
            func handle(_: NSEvent) -> KeyDisposition {
                .handled
            }
        }
        let (preview, _, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        let router = KeyRouter()
        let consumer = Consumer()
        router.register(consumer)
        router.registerKeyObserver { preview.inputBegan() }
        router.install()
        defer { router.uninstall() }
        preview.pointerEntered(tab(), anchor: anchor, aspect: nil)
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "x", charactersIgnoringModifiers: "x", isARepeat: false, keyCode: 7
        ))
        NSApp.sendEvent(key)
        #expect(card.closes == 1)
    }

    @Test
    func a_picture_on_an_old_background_does_not_count() {
        let cycler = TabCycler()
        let tab = tab()
        let image = NSImage(size: NSSize(width: 4, height: 4))
        func store(_ background: NSColor) {
            for pane in tab.splitRoot.allPanes() {
                cycler.store(PanePreview(image: image, background: background, aspectRatio: 1), for: pane.id)
            }
        }
        #expect(!cycler.hasPictures(of: tab))
        store(MactermTheme.nsConfiguredBg)
        #expect(cycler.hasPictures(of: tab))
        store(.systemPink)
        #expect(!cycler.hasPictures(of: tab))
        for pane in tab.splitRoot.allPanes() {
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }
    }

    @Test
    func a_card_whose_row_lost_its_exit_closes_at_the_next_sample() {
        let (preview, cycler, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.pointerEntered(tab(), anchor: anchor, aspect: nil)
        cycler.onLiveSample?()
        #expect(card.closes == 0)
        preview.isUnderPointer = { _ in false }
        cycler.onLiveSample?()
        #expect(card.closes == 1)
        #expect(cycler.previewedTabID == nil)
    }

    @Test
    func after_a_key_the_same_hover_opens_no_card_until_the_pointer_leaves_the_row() {
        let (preview, cycler, _, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        var pointer = NSPoint(x: 10, y: 10)
        preview.pointerLocation = { pointer }
        let first = tab()
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.inputBegan()
        #expect(card.closes == 1)
        #expect(cycler.previewedTabID == nil)

        // The rows change under the pointer: the same view reports the hover
        // again, then a new view of the row.
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.pointerExited(anchor)
        let newRow = row(in: window)
        preview.pointerEntered(first, anchor: newRow, aspect: nil)
        pointer.x += 5
        preview.pointerEntered(first, anchor: newRow, aspect: nil)
        #expect(card.opened == [first.id])

        // The pointer leaves the row and comes back.
        preview.pointerExited(newRow)
        preview.pointerEntered(first, anchor: newRow, aspect: nil)
        #expect(card.opened == [first.id, first.id])
        preview.dismiss()
    }

    @Test
    func a_report_of_the_same_hover_does_not_start_it_again() {
        let (preview, _, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        let first = tab()
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        #expect(card.opened == [first.id])
        #expect(card.moved.isEmpty)
        #expect(first.splitRoot.allPanes().allSatisfy { renders.woken[$0.id] == 1 })
        preview.dismiss()
    }

    @Test
    func a_late_exit_of_the_previous_row_does_not_close_the_card() {
        let (preview, cycler, _, _, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        preview.closeGrace = 60
        let first = tab()
        let firstRow = row(in: window)
        let second = tab()
        preview.pointerEntered(first, anchor: firstRow, aspect: nil)
        // The card still shows the first tab when its row reports the exit.
        preview.hasPictures = { _ in false }
        preview.pointerEntered(second, anchor: row(in: window), aspect: nil)
        preview.pointerExited(firstRow)
        #expect(card.closes == 0)

        preview.hasPictures = { _ in true }
        cycler.onLiveSample?()
        #expect(card.moved == [first.id, second.id])
        #expect(card.closes == 0)
        preview.dismiss()
    }

    @Test
    func a_late_exit_does_not_open_the_card_at_the_previous_row() {
        let (preview, cycler, renders, _, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        let first = tab()
        let firstRow = row(in: window)
        preview.hasPictures = { _ in false }
        preview.closeGrace = 60
        preview.pointerEntered(first, anchor: firstRow, aspect: nil)
        preview.delay = 60
        preview.pointerEntered(tab(), anchor: row(in: window), aspect: nil)
        preview.pointerExited(firstRow)
        #expect(first.splitRoot.allPanes().allSatisfy { renders.parked[$0.id] == 1 })

        preview.hasPictures = { _ in true }
        cycler.onLiveSample?()
        #expect(card.opened.isEmpty)
        preview.dismiss()
    }

    /// No card opens while the palette shows in the row's window (issue
    /// 1377), and a hover then ends a card that shows.
    @Test
    func no_card_opens_while_the_palette_shows() {
        let (preview, cycler, renders, anchor, window, card) = cardFixture(enabled: true)
        defer { window.close() }
        var paletteShows = true
        preview.paletteShows = { _ in paletteShows }
        let first = tab()
        preview.pointerEntered(first, anchor: anchor, aspect: nil)
        #expect(card.opened.isEmpty)
        #expect(preview.shownTabID == nil)
        #expect(cycler.previewedTabID == nil)
        #expect(renders.woken.isEmpty)

        paletteShows = false
        let other = row(in: window)
        preview.pointerEntered(first, anchor: other, aspect: nil)
        #expect(preview.shownTabID == first.id)

        paletteShows = true
        preview.pointerEntered(tab(), anchor: anchor, aspect: nil)
        #expect(preview.shownTabID == nil)
        #expect(card.closes == 1)
    }

    /// The palette closes a card that shows when it opens (issue 1377).
    @Test
    func opening_the_palette_closes_the_card() {
        let state = TestModel.appState()
        let window = WindowState()
        state.registerWindow(window)
        state.noteKeyWindow(window)
        let preview = state.sidebarTabPreview
        var closes = 0
        preview.close = { closes += 1 }
        preview.present = { _, _ in }
        preview.delay = 0
        preview.liveDelay = 0
        preview.isEnabled = { true }
        preview.isUnderPointer = { _ in true }
        preview.hasPictures = { _ in true }
        let host = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 200, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        host.isReleasedWhenClosed = false
        defer { host.close() }
        _ = state.windowRegistry.adopt(window, for: host)
        let anchor = row(in: host)
        let shown = tab()
        preview.pointerEntered(shown, anchor: anchor, aspect: nil)
        #expect(preview.shownTabID == shown.id)

        state.isCommandPaletteVisible = true
        #expect(preview.shownTabID == nil)
        #expect(closes == 1)

        // The real check of the palette: the row's window shows it, so a
        // hover opens no card.
        preview.pointerEntered(tab(), anchor: row(in: host), aspect: nil)
        #expect(preview.shownTabID == nil)
    }
}
