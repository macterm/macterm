import AppKit
import Foundation
@testable import Macterm
import Testing

/// The sidebar preview's rules (issue 0972): it shows only while the setting
/// is on, and each hover wakes the renderers of its tab's panes once and
/// parks them once.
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

    /// A preview with no delay and no grace, and seams that count.
    private func fixture(enabled: Bool) -> (SidebarTabPreview, TabCycler, Renders, NSView, NSWindow, () -> [UUID]) {
        let cycler = TabCycler()
        let renders = Renders()
        cycler.setRendersForPreview = { pane, on in
            if on { renders.woken[pane.id, default: 0] += 1 } else { renders.parked[pane.id, default: 0] += 1 }
        }
        let preview = SidebarTabPreview(tabCycler: cycler) { nil }
        preview.delay = 0
        preview.closeGrace = 0
        preview.isEnabled = { enabled }
        var shown: [UUID] = []
        preview.present = { tab, _ in shown.append(tab.id) }
        preview.close = {}
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 200, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        let anchor = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(anchor)
        return (preview, cycler, renders, anchor, window, { shown })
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
}
