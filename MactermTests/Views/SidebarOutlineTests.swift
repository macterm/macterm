import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The outline view of the sidebar with its real data source, in a window
/// that the test does not show. The rows are plain text: the test checks
/// the rows, the selection and the expansion, not the look.
@MainActor
struct SidebarOutlineTests {
    private final class Log {
        var selections: [Set<SidebarItem>] = []
        var expansions: [(UUID, Bool)] = []
    }

    private let a = UUID(), b = UUID(), c = UUID()
    private let t1 = UUID(), t2 = UUID(), t3 = UUID()

    private func config(
        _ roots: [SidebarOutlineNode],
        selection: Set<SidebarItem> = [],
        expanded: Set<UUID>,
        log: Log
    ) -> SidebarOutline {
        SidebarOutline(
            roots: roots,
            selection: selection,
            expanded: expanded,
            insets: EdgeInsets(),
            row: { AnyView(Text(String(describing: $0))) },
            passesMouse: { _, _, _ in false },
            onSelect: { log.selections.append($0) },
            onExpand: { log.expansions.append(($0, $1)) }
        )
    }

    private func makeOutline() -> (SidebarOutline.Coordinator, NSWindow) {
        let coordinator = SidebarOutline.Coordinator()
        let scroll = coordinator.makeScrollView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentView!.bounds
        window.contentView!.addSubview(scroll)
        return (coordinator, window)
    }

    /// The visible rows, top to bottom.
    private func rows(_ outline: NSOutlineView) -> [SidebarItem] {
        (0 ..< outline.numberOfRows).compactMap { (outline.item(atRow: $0) as? SidebarOutline.Entry)?.item }
    }

    private func tree(_ tabsOfA: [UUID], bInA: Bool = false) -> [SidebarOutlineNode] {
        let bNode = SidebarOutlineNode(item: .project(b), children: [SidebarOutlineNode(item: .tab(projectID: b, tabID: t3))])
        return [
            SidebarOutlineNode(
                item: .project(a),
                children: tabsOfA.map { SidebarOutlineNode(item: .tab(projectID: a, tabID: $0)) } + (bInA ? [bNode] : [])
            ),
        ] + (bInA ? [] : [bNode]) + [SidebarOutlineNode(item: .project(c))]
    }

    @Test
    func the_rows_follow_the_model_through_each_change() {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        let open: Set<UUID> = [a, b]
        coordinator.update(config(tree([t1, t2]), expanded: open, log: log))
        #expect(rows(coordinator.outline) == [
            .project(a), .tab(projectID: a, tabID: t1), .tab(projectID: a, tabID: t2),
            .project(b), .tab(projectID: b, tabID: t3), .project(c),
        ])
        // A tab closes, the tabs swap, and b moves into a.
        coordinator.update(config(tree([t2]), expanded: open, log: log))
        coordinator.update(config(tree([t2, t1]), expanded: open, log: log))
        coordinator.update(config(tree([t2, t1], bInA: true), expanded: open, log: log))
        #expect(rows(coordinator.outline) == [
            .project(a), .tab(projectID: a, tabID: t2), .tab(projectID: a, tabID: t1),
            .project(b), .tab(projectID: b, tabID: t3), .project(c),
        ])
        #expect(coordinator.outline.level(forRow: 3) == 1)
        // The changes of the model never come back as changes of the user.
        #expect(log.selections.isEmpty)
        #expect(log.expansions.isEmpty)
    }

    @Test
    func the_expansion_follows_the_model_and_the_user() {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(tree([t1]), expanded: [b], log: log))
        #expect(rows(coordinator.outline) == [.project(a), .project(b), .tab(projectID: b, tabID: t3), .project(c)])
        #expect(log.expansions.isEmpty)
        // The user opens a: the window's state learns it.
        let entryA = coordinator.outline.item(atRow: 0)
        coordinator.outline.expandItem(entryA)
        #expect(log.expansions.count == 1)
        #expect(log.expansions.first?.0 == a)
        #expect(log.expansions.first?.1 == true)
    }

    @Test
    func the_selection_follows_the_model_and_the_user() {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        let tab1: SidebarItem = .tab(projectID: a, tabID: t1)
        coordinator.update(config(tree([t1, t2]), selection: [tab1], expanded: [a, b], log: log))
        #expect(coordinator.outline.selectedRowIndexes == [1])
        #expect(log.selections.isEmpty)

        // The user clicks the project row b.
        coordinator.outline.selectRowIndexes([3], byExtendingSelection: false)
        #expect(log.selections.last == [.project(b)])

        // The model moves the selection to t2: no report back.
        let count = log.selections.count
        coordinator.update(config(tree([t1, t2]), selection: [.tab(projectID: a, tabID: t2)], expanded: [a, b], log: log))
        #expect(coordinator.outline.selectedRowIndexes == [2])
        #expect(log.selections.count == count)
    }

    /// A selected row under a project that the user closes stays in the
    /// selection. The next click replaces the whole selection.
    @Test
    func a_hidden_selected_row_stays_selected_until_a_click() async throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        let tab3: SidebarItem = .tab(projectID: b, tabID: t3)
        coordinator.update(config(tree([t1]), selection: [tab3], expanded: [a, b], log: log))
        // Rows: a, t1, b, t3, c.
        coordinator.outline.collapseItem(coordinator.outline.item(atRow: 2))
        #expect(log.selections.allSatisfy { $0 == [tab3] })
        coordinator.update(config(tree([t1]), selection: [tab3], expanded: [a], log: log))
        // The close ends on the next turn of the run loop; the click is later.
        try await Task.sleep(for: .milliseconds(50))
        // Rows: a, t1, b, c. The user clicks c.
        coordinator.outline.selectRowIndexes([3], byExtendingSelection: false)
        #expect(log.selections.last == [.project(c)])
    }

    /// Many changes in one update of the real outline view: a removed
    /// project with its rows, a new project with rows, a move of a project
    /// into another, and a reorder.
    @Test
    func many_changes_in_one_update_match_the_model() {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        let d = UUID(), t4 = UUID()
        func node(_ item: SidebarItem, _ children: [SidebarOutlineNode] = []) -> SidebarOutlineNode {
            SidebarOutlineNode(item: item, children: children)
        }
        let old = [
            node(.project(a), [node(.tab(projectID: a, tabID: t1)), node(.tab(projectID: a, tabID: t2))]),
            node(.project(b), [node(.tab(projectID: b, tabID: t3))]),
            node(.project(c)),
        ]
        let new = [
            node(.project(c), [node(.project(a), [node(.tab(projectID: a, tabID: t2)), node(.tab(projectID: a, tabID: t1))])]),
            node(.project(d), [node(.tab(projectID: d, tabID: t4))]),
        ]
        coordinator.update(config(old, expanded: [a, b, c, d], log: log))
        coordinator.update(config(new, expanded: [a, b, c, d], log: log))
        #expect(rows(coordinator.outline) == [
            .project(c), .project(a), .tab(projectID: a, tabID: t2), .tab(projectID: a, tabID: t1),
            .project(d), .tab(projectID: d, tabID: t4),
        ])
        #expect(log.selections.isEmpty)
    }

    @Test
    func a_selected_row_tells_its_cell() throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(tree([t1]), selection: [.tab(projectID: a, tabID: t1)], expanded: [a], log: log))
        coordinator.outline.layoutSubtreeIfNeeded()
        let selected = try #require(coordinator.outline.rowView(atRow: 1, makeIfNecessary: true))
        let cell = try #require(selected.view(atColumn: 0) as? SidebarHostingCell)
        #expect(cell.state.isSelected)
        let other = try #require(coordinator.outline.rowView(atRow: 0, makeIfNecessary: true)?.view(atColumn: 0) as? SidebarHostingCell)
        #expect(!other.state.isSelected)
    }
}
