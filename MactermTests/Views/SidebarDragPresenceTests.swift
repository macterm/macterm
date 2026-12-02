import AppKit
import Foundation
@testable import Macterm
import Testing
import UniformTypeIdentifiers

@MainActor
struct SidebarDragPresenceTests {
    @Test
    func a_drag_that_moves_from_the_rows_to_a_header_keeps_the_band_open() async {
        let presence = SidebarDragPresence()
        presence.set(.rows, holds: true, canPin: true, rows: Self.rows)
        #expect(presence.isPinDragActive)
        // One drag update: the rows let go, then a header takes the drag.
        presence.set(.rows, holds: false, canPin: true, rows: Self.rows)
        presence.set(.header(UUID()), holds: true, canPin: true, rows: Self.rows)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(presence.isPinDragActive)
    }

    @Test
    func the_band_closes_after_the_last_view_lets_go() async {
        let presence = SidebarDragPresence()
        let header = UUID()
        presence.set(.header(header), holds: true, canPin: true, rows: Self.rows)
        presence.set(.strip, holds: true, canPin: true, rows: Self.rows)
        presence.set(.header(header), holds: false, canPin: true, rows: Self.rows)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(presence.isPinDragActive)
        presence.set(.strip, holds: false, canPin: true, rows: Self.rows)
        #expect(await poll { presence.isPinDragActive ? nil : true } == true)
    }

    @Test
    func a_view_that_never_held_the_drag_changes_nothing() async {
        let presence = SidebarDragPresence()
        presence.set(.rows, holds: false, canPin: true, rows: Self.rows)
        #expect(!presence.isPinDragActive)
        presence.set(.strip, holds: true, canPin: true, rows: Self.rows)
        presence.set(.rows, holds: false, canPin: true, rows: Self.rows)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(presence.isPinDragActive)
    }

    @Test
    func a_drop_clears_every_holder_at_once() async {
        let presence = SidebarDragPresence()
        presence.set(.header(UUID()), holds: true, canPin: true, rows: Self.rows)
        presence.set(.rows, holds: true, canPin: true, rows: Self.rows)
        presence.reset()
        #expect(!presence.isPinDragActive)
        // The header never let go, but it does not keep the next drag open.
        presence.set(.strip, holds: true, canPin: true, rows: Self.rows)
        presence.set(.strip, holds: false, canPin: true, rows: Self.rows)
        #expect(await poll { presence.isPinDragActive ? nil : true } == true)
    }

    @Test
    func the_band_shows_during_a_drag_only_when_no_tab_is_pinned() {
        typealias Zone = PinTabDropZone
        #expect(Zone.isBandVisible(showsBand: true, isDragOnSidebar: true, isTargeted: false))
        #expect(Zone.isBandVisible(showsBand: true, isDragOnSidebar: false, isTargeted: true))
        #expect(!Zone.isBandVisible(showsBand: true, isDragOnSidebar: false, isTargeted: false))
        #expect(!Zone.isBandVisible(showsBand: false, isDragOnSidebar: true, isTargeted: true))
    }

    @Test
    func only_a_tab_or_a_pane_can_pin() throws {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }

        pasteboard.clearContents()
        try pasteboard.setData(
            JSONEncoder().encode(MovableTab(tabID: UUID(), sourceProjectID: UUID())),
            forType: NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
        )
        #expect(SidebarDragPresence.isPinnable(pasteboard))

        pasteboard.clearContents()
        pasteboard.setData(MovablePane.payload(for: UUID()), forType: .mactermPaneID)
        #expect(SidebarDragPresence.isPinnable(pasteboard))

        pasteboard.clearContents()
        try pasteboard.setData(
            JSONEncoder().encode(MovableProject(projectID: UUID())),
            forType: NSPasteboard.PasteboardType(UTType.mactermProject.identifier)
        )
        #expect(!SidebarDragPresence.isPinnable(pasteboard))

        pasteboard.clearContents()
        pasteboard.setString("/tmp", forType: .string)
        #expect(!SidebarDragPresence.isPinnable(pasteboard))
    }

    /// The first view that holds a drag takes the rows. The List draws them
    /// until the drag ends, also when the model changes and when the drag
    /// goes to another view (issue 0728).
    @Test
    func the_rows_stay_held_from_the_first_holder_to_the_end_of_the_drag() async {
        let presence = SidebarDragPresence()
        #expect(presence.heldRows == nil)
        let first = UUID()
        presence.set(.rows, holds: true, canPin: false) { Self.rows(project: first) }
        #expect(presence.heldRows?.tabs.keys.first == first)
        // The model changes, and the drag goes onto a header.
        presence.set(.rows, holds: false, canPin: false) { Self.rows(project: UUID()) }
        presence.set(.header(UUID()), holds: true, canPin: false) { Self.rows(project: UUID()) }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(presence.heldRows?.tabs.keys.first == first)
        // A project drag cannot pin: the band stays closed.
        #expect(!presence.isPinDragActive)
        // The drop ends the drag: the List draws the model again.
        presence.reset()
        #expect(presence.heldRows == nil)
        // The next drag takes the rows of that time.
        let next = UUID()
        presence.set(.strip, holds: true, canPin: true) { Self.rows(project: next) }
        #expect(presence.heldRows?.tabs.keys.first == next)
    }

    @Test
    func a_drag_that_leaves_the_sidebar_lets_the_rows_go() async {
        let presence = SidebarDragPresence()
        presence.set(.rows, holds: true, canPin: true) { Self.rows(project: UUID()) }
        presence.set(.rows, holds: false, canPin: true) { Self.rows(project: UUID()) }
        // Not at once: the drag can go to another view of the sidebar.
        #expect(presence.heldRows != nil)
        #expect(await poll { presence.heldRows == nil ? true : nil } == true)
        #expect(!presence.isPinDragActive)
    }

    private static func rows() -> SidebarRows {
        rows(project: UUID())
    }

    private static func rows(project: UUID) -> SidebarRows {
        SidebarRows(pinned: [], nodes: [], tabs: [project: []], bottom: nil)
    }

    /// Polls until `read` gives a value, sleeping between tries, for up to
    /// two seconds.
    private func poll<Value>(_ read: () -> Value?) async -> Value? {
        for _ in 0 ..< 100 {
            if let value = read() { return value }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }
}
