import AppKit
import Foundation
@testable import Macterm
import Testing

@MainActor
struct TabCyclerTests {
    @Test
    func a_cycle_walks_its_order_and_finishes_on_the_pick() {
        let cycler = TabCycler()
        let ids = [UUID(), UUID(), UUID()]
        cycler.startIfNeeded(recency: ids, tabs: [], aspect: nil) { [] }
        #expect(cycler.isCycling)
        #expect(cycler.selectedTabID == ids[0])
        #expect(cycler.advance())
        #expect(cycler.selectedTabID == ids[1])
        // A second start while one is in flight keeps the cycle.
        cycler.startIfNeeded(recency: [UUID()], tabs: [], aspect: nil) { [] }
        #expect(cycler.order == ids)
        cycler.focus(at: 2)
        cycler.focus(at: 7)
        #expect(cycler.finish() == ids[2])
        #expect(!cycler.isCycling)
        #expect(cycler.finish() == nil)
    }

    @Test
    func a_cycle_of_one_tab_does_not_advance() {
        let cycler = TabCycler()
        cycler.startIfNeeded(recency: [UUID()], tabs: [], aspect: nil) { [] }
        #expect(!cycler.advance())
        _ = cycler.finish()
    }

    /// The card of a zoomed tab draws the zoomed pane alone, so it waits for
    /// that picture only (issue 1337). It wakes every pane, because the zoom
    /// can end while the card shows.
    @Test
    func a_zoomed_tab_needs_only_the_picture_of_its_zoomed_pane() throws {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        let tab = try #require(state.model.activeTab(of: project.id))
        let source = try #require(tab.focusedPaneID)
        _ = try #require(state.splitPane(source, direction: .vertical, projectID: project.id, projectDirectory: "/tmp"))
        let zoomed = try #require(tab.focusedPaneID)
        state.toggleZoom(projectID: project.id)
        #expect(tab.zoomedPaneID == zoomed)

        let cycler = TabCycler()
        var woken: [UUID] = []
        cycler.setRendersForPreview = { pane, on in if on { woken.append(pane.id) } }
        cycler.beginTabPreview(tab, aspect: nil)
        #expect(Set(woken) == Set(tab.splitRoot.allPanes().map(\.id)))

        let picture = try PanePreview(
            image: NSImage(size: NSSize(width: 4, height: 4)),
            background: PanePreviewCapture
                .background(of: SurfaceRegistry.shared.preferredSurface(of: #require(tab.splitRoot.findPane(id: zoomed)))),
            aspectRatio: 1
        )
        cycler.store(picture, for: zoomed)
        #expect(cycler.hasPictures(of: tab))
        state.toggleZoom(projectID: project.id)
        #expect(!cycler.hasPictures(of: tab), "the hidden pane has no picture")
        cycler.endTabPreview()
    }
}
