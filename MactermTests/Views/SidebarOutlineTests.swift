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
        var scrolls: [SidebarItem] = []
        var renames: [SidebarItem] = []
    }

    private let a = UUID(), b = UUID(), c = UUID()
    private let t1 = UUID(), t2 = UUID(), t3 = UUID()

    private func config(
        _ roots: [SidebarOutlineNode],
        selection: Set<SidebarItem> = [],
        expanded: Set<UUID>,
        scrollPosition: SidebarItem? = nil,
        topInset: CGFloat = 0,
        log: Log
    ) -> SidebarOutline {
        SidebarOutline(
            roots: roots,
            selection: selection,
            expanded: expanded,
            insets: EdgeInsets(top: topInset, leading: 0, bottom: 0, trailing: 0),
            row: { AnyView(Text(String(describing: $0))) },
            passesMouse: { _, _, _ in false },
            onSelect: { log.selections.append($0) },
            onExpand: { log.expansions.append(($0, $1)) },
            title: { Self.title($0) },
            menu: { _ in [] },
            onRename: { log.renames.append($0) },
            scrollPosition: scrollPosition,
            onScroll: { log.scrolls.append($0) }
        )
    }

    private func makeOutline(scroller: NSScroller.Style = .overlay) -> (SidebarOutline.Coordinator, NSWindow) {
        let coordinator = SidebarOutline.Coordinator()
        let scroll = coordinator.makeScrollView()
        scroll.scrollerStyle = scroller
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

    private static func title(_ item: SidebarItem) -> String {
        switch item {
        case let .project(id): "project \(id.uuidString.prefix(4))"
        case let .tab(_, id): "tab \(id.uuidString.prefix(4))"
        }
    }

    /// Thirty projects with no tabs: more rows than the window shows.
    private let many = (0 ..< 30).map { _ in UUID() }

    private var manyRoots: [SidebarOutlineNode] {
        many.map { SidebarOutlineNode(item: .project($0)) }
    }

    /// The row at the top of the visible rows.
    private func topRow(_ coordinator: SidebarOutline.Coordinator) -> SidebarItem? {
        let outline = coordinator.outline
        let top = outline.enclosingScrollView?.contentView.bounds.minY ?? 0
        let row = outline.row(at: NSPoint(x: 0, y: top + 1))
        return (outline.item(atRow: row) as? SidebarOutline.Entry)?.item
    }

    @Test
    func a_scroll_position_from_the_model_puts_its_row_at_the_top() {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(manyRoots, expanded: [], log: log))
        coordinator.update(config(manyRoots, expanded: [], scrollPosition: .project(many[10]), log: log))
        #expect(topRow(coordinator) == .project(many[10]))
        // The scroll of the model does not come back as a scroll of the user.
        #expect(log.scrolls.isEmpty)
    }

    /// The first row goes to the start of the rows, with the outline
    /// view's space above it. Under the top inset, it was higher than the
    /// first row of the `List` (ui-review 0869).
    @Test
    func a_scroll_position_of_the_first_row_shows_the_rows_from_their_start() throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(manyRoots, expanded: [], topInset: 20, log: log))
        let clip = try #require(coordinator.outline.enclosingScrollView?.contentView)
        let start = clip.bounds.minY
        #expect(start == -20)
        #expect(coordinator.outline.rect(ofRow: 0).minY > 0, "the outline view has space above its first row")
        coordinator.update(config(manyRoots, expanded: [], scrollPosition: .project(many[10]), topInset: 20, log: log))
        #expect(clip.bounds.minY > start)
        coordinator.update(config(manyRoots, expanded: [], scrollPosition: .project(many[0]), topInset: 20, log: log))
        #expect(clip.bounds.minY == start)
        #expect(log.scrolls.isEmpty)
    }

    /// The title bar of a full screen comes down over the rows and goes back
    /// (issue 1498). The rows keep their place under the inset, also when the
    /// top row is part of the way under it, and at the start of the rows.
    @Test(arguments: [0, 7, 205] as [CGFloat])
    func a_change_of_the_top_inset_moves_the_rows_by_the_same_distance(scrolled: CGFloat) throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        let manyRoots = (0 ..< 60).map { _ in SidebarOutlineNode(item: .project(UUID())) }
        coordinator.update(config(manyRoots, expanded: [], topInset: 60, log: log))
        coordinator.outline.layoutSubtreeIfNeeded()
        let clip = try #require(coordinator.outline.enclosingScrollView).contentView
        clip.scroll(to: NSPoint(x: 0, y: scrolled - 60))
        let top = log.scrolls.last
        #expect(clip.bounds.minY == scrolled - 60)

        for inset in [70, 90, 75, 60] as [CGFloat] {
            coordinator.update(config(manyRoots, expanded: [], scrollPosition: top, topInset: inset, log: log))
            #expect(clip.bounds.minY == scrolled - inset, "inset \(inset)")
        }
    }

    /// A scroll of the user back to the start reports the first row, so a
    /// later restore does not bring back the row of the last scroll.
    @Test
    func a_scroll_back_to_the_start_reports_the_first_row() throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(manyRoots, expanded: [], topInset: 20, log: log))
        let outline = coordinator.outline
        let clip = try #require(outline.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: outline.rect(ofRow: 5).minY - 20))
        clip.scroll(to: NSPoint(x: 0, y: -20))
        #expect(log.scrolls == [.project(many[5]), .project(many[0])])
    }

    /// The column fills the rows at each width, also after it lost width.
    /// AppKit's autoresizing adds only the change of the width, so a
    /// column that lost width kept the loss. With a legacy scroller, the
    /// titles ended early (ui-review 0869). A test cannot set the system's
    /// scroller setting, so it takes the width from the column.
    @Test
    func the_column_fills_the_rows_after_it_lost_width() throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(manyRoots, expanded: [], log: log))
        let outline = coordinator.outline
        let column = try #require(outline.tableColumns.first)
        let margin = outline.bounds.width - column.width
        column.width -= 23
        outline.setFrameSize(NSSize(width: outline.frame.width - 40, height: outline.frame.height))
        #expect(column.width == outline.bounds.width - margin)
    }

    /// A double-click on a row starts the rename of that row, in the row's
    /// own field (`onRename`). A press of AppKit cannot be sent to a window
    /// that is not shown, so the test checks the double action and the row
    /// that it renames.
    @Test
    func a_double_click_on_a_row_starts_its_rename() {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(tree([t1]), expanded: [a], log: log))
        let outline = coordinator.outline
        #expect(outline.target === coordinator)
        #expect(outline.doubleAction == #selector(SidebarOutline.Coordinator.doubleClicked(_:)))
        coordinator.rename(row: 1)
        coordinator.rename(row: -1)
        #expect(log.renames == [.tab(projectID: a, tabID: t1)])
    }

    @Test
    func a_scroll_of_the_user_reports_the_top_row() throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(manyRoots, expanded: [], log: log))
        let outline = coordinator.outline
        let clip = try #require(outline.enclosingScrollView?.contentView)
        clip.scroll(to: NSPoint(x: 0, y: outline.rect(ofRow: 5).minY))
        #expect(log.scrolls == [.project(many[5])])
        // A scroll inside the same top row reports nothing new.
        clip.scroll(to: NSPoint(x: 0, y: outline.rect(ofRow: 5).minY + 4))
        #expect(log.scrolls == [.project(many[5])])
    }

    @Test
    func a_reload_keeps_the_top_row() {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        let top = SidebarItem.project(many[12])
        coordinator.update(config(manyRoots, expanded: [], scrollPosition: top, log: log))
        // A row that is in the tree two times: the diff does not take it,
        // and the outline view reloads.
        let twice = manyRoots + [SidebarOutlineNode(item: .project(many[0]))]
        coordinator.update(config(twice, expanded: [], scrollPosition: top, log: log))
        #expect(topRow(coordinator) == top)
    }

    @Test
    func a_diff_above_the_top_row_keeps_the_top_row() {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        let top = SidebarItem.project(many[12])
        coordinator.update(config(Array(manyRoots.dropFirst()), expanded: [], scrollPosition: top, log: log))
        coordinator.update(config(manyRoots, expanded: [], scrollPosition: top, log: log))
        #expect(topRow(coordinator) == top)
        #expect(log.scrolls.isEmpty)
    }

    @Test
    func a_window_with_no_height_restores_the_top_row_when_it_has_one() throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        let scroll = try #require(coordinator.outline.enclosingScrollView)
        let frame = scroll.frame
        scroll.frame.size.height = 0
        let top = SidebarItem.project(many[12])
        coordinator.update(config(manyRoots, expanded: [], scrollPosition: top, log: log))
        scroll.frame = frame
        #expect(topRow(coordinator) == top)
        #expect(log.scrolls.isEmpty)
    }

    @Test
    func type_select_and_voiceover_read_the_row_title() throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(tree([t1]), expanded: [a], log: log))
        let outline = coordinator.outline
        let tabEntry = try #require(outline.item(atRow: 1))
        #expect(coordinator.outlineView(outline, typeSelectStringFor: nil, item: tabEntry) == Self.title(.tab(projectID: a, tabID: t1)))
        outline.layoutSubtreeIfNeeded()
        let cell = try #require(outline.rowView(atRow: 0, makeIfNecessary: true)?.view(atColumn: 0) as? SidebarHostingCell)
        #expect(cell.accessibilityLabel() == Self.title(.project(a)))
    }

    /// A selection of the user gives the outline view the keys of its
    /// window, so that the arrows, Return and Cmd-Delete act on the rows
    /// (Ethan in UI review 0822). A change from the model does not.
    @Test
    func a_selection_of_the_user_gives_the_outline_view_the_keys() {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        let outline = coordinator.outline
        coordinator.update(config(tree([t1]), expanded: [a], log: log))
        // The rows take the keys only in a window that shows (issue 1536).
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        window.makeFirstResponder(nil)

        coordinator.update(config(tree([t1]), selection: [.project(a)], expanded: [a], log: log))
        #expect(window.firstResponder !== outline)

        outline.selectRowIndexes([1], byExtendingSelection: false)
        #expect(log.selections.last == [.tab(projectID: a, tabID: t1)])
        #expect(window.firstResponder === outline)
    }

    /// The hover of a row covers its chevron, which AppKit draws outside the
    /// cell, so a project row shows its new-tab action there too (issue
    /// 1377). The cell learns the hover of the whole row.
    @Test
    func the_hover_of_a_row_covers_its_chevron_and_reaches_its_cell() throws {
        let log = Log()
        let (coordinator, window) = makeOutline()
        defer { window.close() }
        coordinator.update(config(tree([t1]), expanded: [a], log: log))
        let outline = coordinator.outline
        outline.layoutSubtreeIfNeeded()
        let rowView = try #require(outline.rowView(atRow: 0, makeIfNecessary: true) as? SidebarOutlineRowView)
        rowView.layoutSubtreeIfNeeded()
        let cell = try #require(rowView.view(atColumn: 0) as? SidebarHostingCell)
        // The chevron is left of the cell, in the row.
        let chevron = outline.frameOfOutlineCell(atRow: 0)
        let chevronInRow = rowView.convert(chevron, from: outline)
        #expect(chevron.width > 0)
        #expect(chevronInRow.maxX <= cell.frame.minX + 0.5)
        #expect(rowView.hoverTracker.frame.contains(chevronInRow))
        #expect(rowView.hoverTracker.frame.contains(cell.frame))
        // The tracker takes no click.
        #expect(rowView.hoverTracker.hitTest(NSPoint(x: chevronInRow.midX, y: chevronInRow.midY)) == nil)

        rowView.hoverTracker.onHoverChanged?(true)
        #expect(cell.state.isHovered)
        rowView.hoverTracker.onHoverChanged?(false)
        #expect(!cell.state.isHovered)
    }
}
