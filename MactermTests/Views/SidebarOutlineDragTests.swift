import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// Drags on the sidebar's outline view with AppKit's own validation and
/// drop: a fake drag at each pointer position goes through the outline
/// view's `draggingUpdated` and `performDragOperation`. The tree: a pinned
/// row P0, then Outer (O0, Inner (I0, Deep (D0, D1))), Next (N0), and a
/// scratch row X0.
@MainActor
struct SidebarOutlineDragTests {
    private final class Log {
        var drops: [(SidebarDropItem, SidebarDropLanding)] = []
        /// True: the model refuses the drop.
        var refuses = false
    }

    let pinned = UUID(), scratch = UUID()
    let outer = UUID(), inner = UUID(), deep = UUID(), next = UUID()
    let p0 = UUID(), o0 = UUID(), i0 = UUID(), d0 = UUID(), d1 = UUID(), n0 = UUID(), x0 = UUID()

    private func tab(_ project: UUID, _ id: UUID) -> SidebarOutlineNode {
        SidebarOutlineNode(item: .tab(projectID: project, tabID: id))
    }

    private func roots(extraTabInOuter: UUID? = nil) -> [SidebarOutlineNode] {
        let deepNode = SidebarOutlineNode(item: .project(deep), children: [tab(deep, d0), tab(deep, d1)])
        let innerNode = SidebarOutlineNode(item: .project(inner), children: [tab(inner, i0), deepNode])
        let outerTabs = [tab(outer, o0)] + (extraTabInOuter.map { [tab(outer, $0)] } ?? [])
        return [
            tab(pinned, p0),
            SidebarOutlineNode(item: .project(outer), children: outerTabs + [innerNode]),
            SidebarOutlineNode(item: .project(next), children: [tab(next, n0)]),
            tab(scratch, x0),
        ]
    }

    private func config(_ roots: [SidebarOutlineNode], log: Log, topInset: CGFloat = 0) -> SidebarOutline {
        SidebarOutline(
            roots: roots,
            selection: [],
            expanded: [outer, inner, deep, next],
            insets: EdgeInsets(top: topInset, leading: 0, bottom: 0, trailing: 0),
            row: { AnyView(Text(String(describing: $0))) },
            passesMouse: { _, _, _ in false },
            onSelect: { _ in },
            onExpand: { _, _ in },
            title: { _ in "" },
            menu: { _ in [] },
            onRename: { _ in },
            scrollPosition: nil,
            onScroll: { _ in },
            drag: SidebarOutlineDrag(
                pinnedProject: pinned,
                canSeparate: { _ in true },
                perform: { item, landing in
                    log.drops.append((item, landing))
                    return !log.refuses
                }
            )
        )
    }

    private func makeOutline(log: Log, topInset: CGFloat = 0) -> (SidebarOutline.Coordinator, NSWindow) {
        let coordinator = SidebarOutline.Coordinator()
        let scroll = coordinator.makeScrollView()
        let window = DragTestWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        scroll.frame = window.contentView!.bounds
        window.contentView!.addSubview(scroll)
        window.scroll = scroll
        coordinator.update(config(roots(), log: log, topInset: topInset))
        window.layoutIfNeeded()
        return (coordinator, window)
    }

    private func pasteboard(with item: NSPasteboardItem) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        return pasteboard
    }

    private func panePasteboard() -> NSPasteboard {
        let item = NSPasteboardItem()
        item.setData(MovablePane.payload(for: UUID()), forType: .mactermPaneID)
        return pasteboard(with: item)
    }

    private func location(_ outline: NSOutlineView, row: Int, fraction: CGFloat, x: CGFloat) -> NSPoint {
        let rect = outline.rect(ofRow: row)
        return outline.convert(NSPoint(x: x, y: rect.minY + rect.height * fraction), to: nil)
    }

    /// Every pointer position, for each kind of drag: a validation that
    /// gives an operation shows a line or a pill, and the drop lands at the
    /// place that it showed, in the project of its pill. A validation with
    /// no operation shows nothing. This is the table of 0730 (the far left
    /// at 2, 10 and 20 pt, the edges of the rows), on our outline view.
    @Test
    func the_line_the_pill_and_the_landing_agree_at_every_pointer_position() {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        #expect(outline.numberOfRows == 11)
        let drags: [(String, () -> NSPasteboard)] = [
            ("tab N0", { pasteboard(with: SidebarOutlineDrag.writer(for: .tab(projectID: next, tabID: n0))!) }),
            ("tab D1", { pasteboard(with: SidebarOutlineDrag.writer(for: .tab(projectID: deep, tabID: d1))!) }),
            ("pinned P0", { pasteboard(with: SidebarOutlineDrag.writer(for: .tab(projectID: pinned, tabID: p0))!) }),
            ("project Next", { pasteboard(with: SidebarOutlineDrag.writer(for: .project(next))!) }),
            ("project Deep", { pasteboard(with: SidebarOutlineDrag.writer(for: .project(deep))!) }),
            ("pane", panePasteboard),
        ]
        var failures: [String] = []
        var landed = 0
        for (name, makePasteboard) in drags {
            for row in 0 ..< outline.numberOfRows {
                for fraction: CGFloat in [0.03, 0.2, 0.5, 0.8, 0.97] {
                    for x: CGFloat in [2, 10, 20, 41, 53, 130, 250] {
                        let pasteboard = makePasteboard()
                        defer { pasteboard.releaseGlobally() }
                        let drag = FakeDrag(
                            location: location(outline, row: row, fraction: fraction, x: x),
                            pasteboard: pasteboard,
                            window: window
                        )
                        let place = "\(name) row \(row) at \(fraction), x \(Int(x))"
                        _ = outline.draggingEntered(drag)
                        let operation = outline.draggingUpdated(drag)
                        let shown = coordinator.shownDrop
                        let pill = coordinator.pillProject
                        guard !operation.isEmpty else {
                            if shown != nil || pill != nil { failures.append("\(place): no operation, but a drop is shown") }
                            outline.draggingExited(drag)
                            continue
                        }
                        guard let shown else {
                            failures.append("\(place): an operation with no drop")
                            outline.draggingExited(drag)
                            continue
                        }
                        if pill != shown.pill { failures.append("\(place): pill \(String(describing: pill)), drop \(shown)") }
                        // The pill is on the row of its project.
                        if let pill {
                            let pillRow = (0 ..< outline.numberOfRows).first {
                                (outline.item(atRow: $0) as? SidebarOutline.Entry)?.item == .project(pill)
                            } ?? -1
                            let view = pillRow >= 0 ? outline.rowView(atRow: pillRow, makeIfNecessary: false) : nil
                            let hasPill = (view as? SidebarOutlineRowView)?.isDropPill == true || view?.isTargetForDropOperation == true
                            if !hasPill { failures.append("\(place): no pill on the project row") }
                        }
                        let count = log.drops.count
                        guard outline.prepareForDragOperation(drag), outline.performDragOperation(drag) else {
                            failures.append("\(place): an operation, but the drop failed")
                            outline.concludeDragOperation(drag)
                            continue
                        }
                        outline.concludeDragOperation(drag)
                        if log.drops.count != count + 1 || log.drops.last?.1 != shown.landing {
                            failures.append("\(place): shown \(shown.landing), landed \(String(describing: log.drops.last?.1))")
                        }
                        if coordinator.pillProject != nil { failures.append("\(place): the pill stays after the drop") }
                        if let problem = lineDisagrees(shown, in: roots()) { failures.append("\(place): \(problem)") }
                        landed += 1
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.prefix(20).joined(separator: "\n"))")
        // Most positions take a drop.
        #expect(landed > 600)
    }

    /// Checks the line against the landing with no help of the rule: the row
    /// that AppKit draws the line above is the row that the landing names,
    /// and a drop on a row is a drop into that row's project.
    private func lineDisagrees(_ drop: SidebarDrop, in roots: [SidebarOutlineNode]) -> String? {
        func children(_ item: SidebarItem?) -> [SidebarItem] {
            guard let item else { return roots.map(\.item) }
            func find(_ nodes: [SidebarOutlineNode]) -> [SidebarItem]? {
                for node in nodes {
                    if node.item == item { return node.children.map(\.item) }
                    if let found = find(node.children) { return found }
                }
                return nil
            }
            return find(roots) ?? []
        }
        if drop.index == -1 {
            switch drop.landing {
            case let .tabs(project, nil),
                 let .projects(project?, nil):
                return drop.parent == .project(project) ? nil : "a drop on \(String(describing: drop.parent)) lands in \(project)"
            default:
                return "a drop on a row lands at \(drop.landing)"
            }
        }
        let rows = children(drop.parent)
        let below: SidebarItem? = drop.index < rows.count ? rows[drop.index] : nil
        let above: SidebarItem? = drop.index > 0 ? rows[drop.index - 1] : nil
        switch drop.landing {
        case let .pinned(before):
            guard drop.parent == nil else { return "a pinned landing in a project" }
            if let before { return below == .tab(projectID: pinned, tabID: before) ? nil : "pinned line not above \(before)" }
            guard case .tab(pinned, _)? = above else { return "pinned end not after a pinned row" }
            return nil
        case let .tabs(project, before):
            if let before { return below == .tab(projectID: project, tabID: before) ? nil : "tab line not above \(before)" }
            // The end of the tabs: the row below is not a tab of the list.
            if case let .tab(p, _)? = below, p == project { return "tab end above a tab of \(project)" }
            return drop.parent == .project(project) ? nil : "tab end outside \(project)"
        case let .scratch(before):
            guard drop.parent == nil else { return "a scratch landing in a project" }
            if let before { return below == .tab(projectID: scratch, tabID: before) ? nil : "scratch line not above \(before)" }
            return below == nil ? nil : "scratch end above \(String(describing: below))"
        case let .projects(parent, before):
            guard drop.parent == parent.map({ .project($0) }) else { return "project line in another parent" }
            if let before { return below == .project(before) ? nil : "project line not above \(before)" }
            if case .project? = below { return "project end above a project" }
            return nil
        }
    }

    /// AppKit's gap ignores the pointer's indent (issue 0859). At the lower
    /// edge of D1, the last tab of a nested project, the gap opens before
    /// D1 at every indent. The place after D1 has no pointer position: the
    /// row under D1 is a project row, and it takes the tab into its project,
    /// first.
    @Test
    func the_gap_ignores_the_indent_below_the_last_tab_of_a_nested_project() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        // X0, a scratch tab: no place in the projects is its own.
        let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: scratch, tabID: x0))))
        defer { pasteboard.releaseGlobally() }
        for x: CGFloat in [2, 20, 32, 44, 130] {
            // The lower edge of D1 (row 7).
            let drag = FakeDrag(location: location(outline, row: 7, fraction: 0.97, x: x), pasteboard: pasteboard, window: window)
            _ = outline.draggingEntered(drag)
            #expect(!outline.draggingUpdated(drag).isEmpty)
            #expect(coordinator.shownDrop?.landing == .tabs(project: deep, before: d1))
            outline.draggingExited(drag)
        }
        // The upper half of Next's row, under D1: into Next, first.
        let onNext = FakeDrag(location: location(outline, row: 8, fraction: 0.2, x: 130), pasteboard: pasteboard, window: window)
        _ = outline.draggingEntered(onNext)
        #expect(!outline.draggingUpdated(onNext).isEmpty)
        #expect(coordinator.shownDrop?.landing == .tabs(project: next, before: n0))
        outline.draggingExited(onNext)
    }

    /// Below the rows of the projects by half a row and more, a tab goes to
    /// the scratch rows, and the drag shows the scratch image (issue 0731).
    /// Back above the line, the tab goes to the last project, and the drag
    /// shows its own image again.
    @Test
    func a_tab_in_the_scratch_zone_goes_to_the_scratch_rows_and_shows_it() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: deep, tabID: d0))))
        defer { pasteboard.releaseGlobally() }
        func drag(row: Int, fraction: CGFloat) -> FakeDrag {
            let drag = FakeDrag(location: location(outline, row: row, fraction: fraction, x: 130), pasteboard: pasteboard, window: window)
            drag.item.setDraggingFrame(NSRect(x: 0, y: 0, width: 50, height: 10), contents: NSImage(size: NSSize(width: 50, height: 10)))
            return drag
        }
        // Row 9 is N0, the last row of the projects; row 10 is X0. Both
        // points before the drag: the gap moves the rows under it.
        let zone = drag(row: 10, fraction: 0.8)
        let back = drag(row: 9, fraction: 0.5)
        _ = outline.draggingEntered(zone)
        #expect(!outline.draggingUpdated(zone).isEmpty)
        #expect(coordinator.shownDrop?.landing == .scratch(before: x0))
        #expect(coordinator.shownDrop?.conversion == .scratch)
        // The image has the row and the words under it.
        #expect(zone.item.draggingFrame.height > outline.rowHeight)
        let scratchFrame = zone.item.draggingFrame
        // Over N0, out of the gap: before N0, and the row's own image
        // again, at the same top left corner. In the open gap, AppKit keeps
        // the drop with no validation.
        back.item.setDraggingFrame(scratchFrame, contents: nil)
        #expect(!outline.draggingUpdated(back).isEmpty)
        #expect(coordinator.shownDrop?.landing == .tabs(project: next, before: n0))
        #expect(back.item.draggingFrame.origin == scratchFrame.origin)
        #expect(back.item.draggingFrame.height > 0)
        #expect(back.item.draggingFrame.height < scratchFrame.height)
        #expect(back.item.imageComponents?.isEmpty == false)
        outline.draggingExited(back)
    }

    /// A project dropped in the empty space below the last row goes to the
    /// end of the top level, with the gap there (issue 0979). Below the
    /// rows, AppKit proposes the top level at the child index 0.
    @Test
    func a_project_below_the_last_row_goes_to_the_end_of_the_top_level() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        coordinator.update(config(Array(roots().dropLast()), log: log))
        let outline = coordinator.outline
        let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: .project(deep))))
        defer { pasteboard.releaseGlobally() }
        let last = outline.rect(ofRow: outline.numberOfRows - 1)
        for rows: CGFloat in [0.2, 1, 3] {
            for x: CGFloat in [10, 60, 130] {
                let point = outline.convert(NSPoint(x: x, y: last.maxY + rows * last.height), to: nil)
                let drag = FakeDrag(location: point, pasteboard: pasteboard, window: window)
                _ = outline.draggingEntered(drag)
                _ = outline.draggingUpdated(drag)
                let place = "\(rows) rows below, x \(Int(x))"
                #expect(coordinator.shownDrop?.landing == .projects(parent: nil, before: nil), "\(place)")
                #expect(coordinator.shownDrop?.index == 3, "\(place): the gap after Next")
                let count = log.drops.count
                #expect(outline.prepareForDragOperation(drag) && outline.performDragOperation(drag), "\(place)")
                outline.concludeDragOperation(drag)
                #expect(log.drops.count == count + 1 && log.drops.last?.1 == .projects(parent: nil, before: nil), "\(place)")
            }
        }
    }

    /// With no scratch tabs, the zone is the space below the last row, and
    /// the drop makes the scratch rows.
    @Test
    func with_no_scratch_tabs_the_zone_is_below_the_last_row() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        coordinator.update(config(Array(roots().dropLast()), log: log))
        let outline = coordinator.outline
        #expect(outline.numberOfRows == 10)
        let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: deep, tabID: d0))))
        defer { pasteboard.releaseGlobally() }
        let last = outline.rect(ofRow: 9)
        func landing(below rows: CGFloat) -> SidebarDropLanding? {
            let point = outline.convert(NSPoint(x: 130, y: last.maxY + rows * last.height), to: nil)
            let drag = FakeDrag(location: point, pasteboard: pasteboard, window: window)
            _ = outline.draggingEntered(drag)
            _ = outline.draggingUpdated(drag)
            defer { outline.draggingExited(drag) }
            return coordinator.shownDrop?.landing
        }
        #expect(landing(below: 0.3) == .tabs(project: next, before: nil))
        #expect(landing(below: 0.7) == .scratch(before: nil))
        #expect(landing(below: 3) == .scratch(before: nil))
    }

    /// The scroll view of the outline view: the one drag destination.
    private func scrollView(of coordinator: SidebarOutline.Coordinator) throws -> SidebarOutlineScrollView {
        try #require(coordinator.outline.enclosingScrollView as? SidebarOutlineScrollView)
    }

    private func drag(_ pasteboard: NSPasteboard, at y: CGFloat, in outline: NSOutlineView, window: NSWindow) -> FakeDrag {
        let drag = FakeDrag(location: outline.convert(NSPoint(x: 130, y: y), to: nil), pasteboard: pasteboard, window: window)
        drag.item.setDraggingFrame(NSRect(x: 0, y: 0, width: 50, height: 10), contents: NSImage(size: NSSize(width: 50, height: 10)))
        return drag
    }

    /// AppKit finds the destination from the view under the pointer, up
    /// its superviews: the scroll view, on the strip and on the rows.
    @Test
    func the_scroll_view_is_the_one_destination() throws {
        let (coordinator, window) = makeOutline(log: Log(), topInset: 40)
        defer { window.close() }
        let outline = coordinator.outline
        let scroll = try scrollView(of: coordinator)
        #expect(outline.registeredDraggedTypes.isEmpty)
        #expect(Set(scroll.registeredDraggedTypes) == [.mactermTabRow, .mactermProjectRow, .mactermPaneID])
        for y: CGFloat in [-30, outline.rect(ofRow: 0).minY - 4, outline.rect(ofRow: 5).midY] {
            let point = try #require(window.contentView?.convert(outline.convert(NSPoint(x: 130, y: y), to: nil), from: nil))
            var view: NSView? = window.contentView?.hitTest(point)
            while let current = view, current.registeredDraggedTypes.isEmpty {
                view = current.superview
            }
            #expect(view === scroll)
        }
    }

    /// The pin zone (issue 0732), up to the top of the sidebar: the strip
    /// above the outline view, the outline view's space above its first
    /// row, and the pinned rows. At each place the image shows the pin and
    /// the drop pins the tab: one rule decides both. A drop keeps the image.
    @Test
    func a_tab_above_the_first_project_is_pinned_up_to_the_top() throws {
        #expect(try pinDrop(y: { _ in -30 }) == .pinned(before: p0))
        #expect(try pinDrop(y: { $0.rect(ofRow: 0).minY - 4 }) == .pinned(before: p0))
        // The lower half of P0: AppKit's gap opens before the row under the
        // pointer. The place after the last pinned row has no pointer
        // position, because a project row is under it (issue 0859).
        #expect(try pinDrop(y: { $0.rect(ofRow: 0).minY + 26 }) == .pinned(before: p0))
        // With no pinned tab: the first one, from the strip.
        #expect(try pinDrop(y: { _ in -30 }, roots: Array(roots().dropFirst())) == .pinned(before: nil))
        #expect(try pinDrop(y: { $0.rect(ofRow: 0).minY - 4 }, roots: Array(roots().dropFirst())) == .pinned(before: nil))
    }

    /// The pin image in the light and the dark look: the row and the words
    /// under it, in the same size.
    @Test
    func the_pin_image_is_the_same_in_the_light_and_the_dark_look() throws {
        var heights: [CGFloat] = []
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            _ = try pinDrop(y: { _ in -30 }, appearance: NSAppearance(named: name), pinHeight: { heights.append($0) })
        }
        #expect(heights.count == 2)
        #expect(heights.first == heights.last)
    }

    /// A drag of D0 at `y` in the outline view, through the scroll view.
    /// Returns the landing of the drop, after a check that the image showed
    /// the pin and kept it through the drop.
    private func pinDrop(
        y: (NSOutlineView) -> CGFloat,
        roots custom: [SidebarOutlineNode]? = nil,
        appearance: NSAppearance? = nil,
        pinHeight: (CGFloat) -> Void = { _ in }
    ) throws -> SidebarDropLanding? {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log, topInset: 40)
        defer { window.close() }
        window.appearance = appearance
        if let custom { coordinator.update(config(custom, log: log, topInset: 40)) }
        let outline = coordinator.outline
        let scroll = try scrollView(of: coordinator)
        let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: deep, tabID: d0))))
        defer { pasteboard.releaseGlobally() }
        let drag = drag(pasteboard, at: y(outline), in: outline, window: window)
        _ = scroll.draggingEntered(drag)
        #expect(!scroll.draggingUpdated(drag).isEmpty)
        #expect(coordinator.shownDrop?.conversion == .pinned)
        // The image has the row and the words under it.
        let pinFrame = drag.item.draggingFrame
        #expect(pinFrame.height > outline.rowHeight)
        pinHeight(pinFrame.height)
        #expect(scroll.prepareForDragOperation(drag))
        #expect(scroll.performDragOperation(drag))
        scroll.concludeDragOperation(drag)
        scroll.draggingEnded(drag)
        #expect(drag.item.draggingFrame == pinFrame)
        #expect(log.drops.count == 1)
        return log.drops.first?.1
    }

    /// A pane in the pin zone becomes a pinned tab. Its image stays: a pane
    /// has no row to draw.
    @Test
    func a_pane_in_the_pin_zone_is_pinned() throws {
        for (y, landing) in [(CGFloat(-30), SidebarDropLanding.pinned(before: p0)), (6, .pinned(before: p0))] {
            let log = Log()
            let (coordinator, window) = makeOutline(log: log, topInset: 40)
            defer { window.close() }
            let scroll = try scrollView(of: coordinator)
            let pasteboard = panePasteboard()
            defer { pasteboard.releaseGlobally() }
            let drag = drag(pasteboard, at: y, in: coordinator.outline, window: window)
            _ = scroll.draggingEntered(drag)
            #expect(!scroll.draggingUpdated(drag).isEmpty)
            #expect(drag.item.draggingFrame.height == 10)
            #expect(scroll.performDragOperation(drag))
            #expect(log.drops.first?.1 == landing)
        }
    }

    /// A pinned tab that moves among the pinned rows keeps its own image.
    @Test
    func a_pinned_tab_moves_with_its_own_image() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log, topInset: 40)
        defer { window.close() }
        let p1 = UUID()
        coordinator.update(config([tab(pinned, p1)] + roots(), log: log, topInset: 40))
        let outline = coordinator.outline
        let scroll = try scrollView(of: coordinator)
        let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: pinned, tabID: p0))))
        defer { pasteboard.releaseGlobally() }
        // P0, the second row, over P1, the first row: before P1.
        let drag = drag(pasteboard, at: outline.rect(ofRow: 0).minY + 6, in: outline, window: window)
        _ = scroll.draggingEntered(drag)
        #expect(!scroll.draggingUpdated(drag).isEmpty)
        #expect(coordinator.shownDrop?.landing == .pinned(before: p1))
        #expect(coordinator.shownDrop?.conversion == nil)
        #expect(drag.item.draggingFrame.height == 10)
    }

    /// A drag from the strip to the rows and back is one drag: the rows
    /// keep their hold. When the drag leaves the sidebar, the tab's own
    /// image comes back (ui-review 0858: AppKit kept the pin image).
    @Test
    func the_strip_and_the_rows_are_one_drag_and_the_exit_restores_the_image() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log, topInset: 40)
        defer { window.close() }
        let outline = coordinator.outline
        let scroll = try scrollView(of: coordinator)
        let pasteboard = panePasteboard()
        defer { pasteboard.releaseGlobally() }
        let onStrip = drag(pasteboard, at: -30, in: outline, window: window)
        _ = scroll.draggingEntered(onStrip)
        _ = scroll.draggingUpdated(onStrip)
        #expect(coordinator.shownDrop?.landing == .pinned(before: p0))
        // The model changes; the rows wait, on the rows and back on the strip.
        coordinator.update(config(roots(extraTabInOuter: UUID()), log: log, topInset: 40))
        _ = scroll.draggingUpdated(drag(pasteboard, at: outline.rect(ofRow: 5).midY, in: outline, window: window))
        #expect(outline.numberOfRows == 11)
        _ = scroll.draggingUpdated(onStrip)
        #expect(outline.numberOfRows == 11)
        // Out of the sidebar: the rows come in.
        scroll.draggingExited(onStrip)
        #expect(coordinator.shownDrop == nil)
        #expect(outline.numberOfRows == 12)

        // A tab: the exit gives it its own image back.
        let tabBoard = try self.pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: deep, tabID: d0))))
        defer { tabBoard.releaseGlobally() }
        let tabDrag = drag(tabBoard, at: -30, in: outline, window: window)
        _ = scroll.draggingEntered(tabDrag)
        _ = scroll.draggingUpdated(tabDrag)
        let pinFrame = tabDrag.item.draggingFrame
        #expect(pinFrame.height > outline.rowHeight)
        scroll.draggingExited(tabDrag)
        #expect(tabDrag.item.draggingFrame.height < pinFrame.height)
        #expect(tabDrag.item.draggingFrame.height > 0)
    }

    /// A pinned tab and a scratch tab that a drop takes into a project show
    /// the tab of a project (issue 0933): the counterpart of the pin and
    /// the scratch images. When the same drag goes on to a place where no
    /// drop is, the row's own image comes back.
    @Test
    func a_pinned_or_scratch_tab_into_a_project_shows_the_project_tab_image() throws {
        // The own place: the upper edge of P0, and the lower edge of X0 (the
        // top of X0 is above the scratch zone, at the end of Next).
        for (item, fromPinned, ownRow, ownEdge) in [
            (SidebarItem.tab(projectID: pinned, tabID: p0), true, 0, CGFloat(0.1)),
            (.tab(projectID: scratch, tabID: x0), false, 10, 0.9),
        ] {
            let log = Log()
            let (coordinator, window) = makeOutline(log: log, topInset: 40)
            defer { window.close() }
            let outline = coordinator.outline
            let scroll = try scrollView(of: coordinator)
            let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: item)))
            defer { pasteboard.releaseGlobally() }
            // The own place before the drag. The gap opens before D0 (row
            // 6), so a row after it moves down by one row.
            let ownRect = outline.rect(ofRow: ownRow)
            let ownY = ownRect.minY + ownEdge * ownRect.height + (ownRow > 6 ? outline.rowHeight : 0)
            // Over D0: before D0, in Deep.
            let drag = drag(pasteboard, at: outline.rect(ofRow: 6).midY, in: outline, window: window)
            _ = scroll.draggingEntered(drag)
            let ownImage = drag.item.draggingFrame
            #expect(!scroll.draggingUpdated(drag).isEmpty)
            #expect(coordinator.shownDrop?.landing == .tabs(project: deep, before: d0))
            #expect(coordinator.shownDrop?.conversion == .projectTab(fromPinned: fromPinned))
            let projectImage = drag.item.draggingFrame
            #expect(projectImage.height > outline.rowHeight)
            // The same drag over its own place: no drop, and the row's own
            // image: a new image with no words.
            drag.location = outline.convert(NSPoint(x: 130, y: ownY), to: nil)
            _ = scroll.draggingUpdated(drag)
            #expect(coordinator.shownDrop == nil)
            #expect(drag.item.draggingFrame.height < projectImage.height)
            #expect(drag.item.draggingFrame.height != ownImage.height)
            scroll.draggingExited(drag)
        }
    }

    /// A held drag opens AppKit's gap: the rows after the drop slot move
    /// down by a row. A change of the model in the hold waits, so no row
    /// changes while the gap is open (design 016 §1: AppKit raised, and in
    /// the tests the outline view corrupted memory). The drop lands at the
    /// gap, and the rows that waited come in after it.
    @Test
    func a_held_drag_opens_the_gap_and_the_drop_lands_there() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        #expect(outline.draggingDestinationFeedbackStyle == .gap)
        let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: next, tabID: n0))))
        defer { pasteboard.releaseGlobally() }
        let before = outline.rect(ofRow: 7).minY
        coordinator.dragBegan()
        // Over D0 (row 6): the gap opens before D0, and D1 moves down.
        let drag = FakeDrag(location: location(outline, row: 6, fraction: 0.5, x: 130), pasteboard: pasteboard, window: window)
        _ = outline.draggingEntered(drag)
        #expect(!outline.draggingUpdated(drag).isEmpty)
        #expect(outline.rect(ofRow: 7).minY == before + outline.rowHeight)
        #expect(coordinator.shownDrop?.landing == .tabs(project: deep, before: d0))
        // The model changes in the hold: the rows wait.
        coordinator.update(config(roots(extraTabInOuter: UUID()), log: log))
        #expect(outline.numberOfRows == 11)
        _ = outline.draggingUpdated(drag)
        #expect(outline.prepareForDragOperation(drag))
        #expect(outline.performDragOperation(drag))
        outline.concludeDragOperation(drag)
        #expect(log.drops.count == 1)
        #expect(log.drops.first?.1 == .tabs(project: deep, before: d0))
        coordinator.dragEnded()
        #expect(outline.numberOfRows == 12)
    }

    /// The scratch zone does not move with the gap (issue 0859). One drag
    /// goes down from the top of the last project row to four rows below
    /// the rows, as a real drag does, so the gap stays open between the
    /// steps. The drop goes to the end of the last project, then to the
    /// scratch rows, and does not go back.
    @Test
    func the_scratch_zone_is_steady_under_the_gap() throws {
        for dragged in [SidebarItem.tab(projectID: deep, tabID: d0), .tab(projectID: next, tabID: n0)] {
            let log = Log()
            let (coordinator, window) = makeOutline(log: log)
            defer { window.close() }
            let outline = coordinator.outline
            let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: dragged)))
            defer { pasteboard.releaseGlobally() }
            // Row 8 is Next, row 9 is N0, row 10 is X0. The points come
            // before the drag: the gap moves the rows under it.
            let top = outline.rect(ofRow: 8).minY
            let end = outline.rect(ofRow: 10).maxY + 4 * outline.rowHeight
            let drag = FakeDrag(location: outline.convert(NSPoint(x: 130, y: top), to: nil), pasteboard: pasteboard, window: window)
            drag.item.setDraggingFrame(NSRect(x: 0, y: 0, width: 50, height: 10), contents: NSImage(size: NSSize(width: 50, height: 10)))
            coordinator.dragBegan()
            _ = outline.draggingEntered(drag)
            var inZone = false
            var y = top
            while y < end {
                drag.location = outline.convert(NSPoint(x: 130, y: y), to: nil)
                _ = outline.draggingUpdated(drag)
                let inScratch = if case .scratch? = coordinator.shownDrop?.landing { true } else { false }
                #expect(!(inZone && !inScratch), "\(dragged) y \(y): back out of the zone")
                inZone = inZone || inScratch
                y += 1
            }
            #expect(inZone)
            outline.draggingExited(drag)
            coordinator.dragEnded()
        }
    }

    /// The rows of a drop land at once, after a drag up and after a drag
    /// down (issue 0934), with the model's rows before or after the end of
    /// the drag. A refused drop, and a change with no drop, still slide.
    @Test
    func the_rows_of_a_drop_land_with_no_second_slide() throws {
        let d2 = UUID()
        func rows(_ tabs: [UUID]) -> [SidebarOutlineNode] {
            let deepNode = SidebarOutlineNode(item: .project(deep), children: tabs.map { tab(deep, $0) })
            let innerNode = SidebarOutlineNode(item: .project(inner), children: [tab(inner, i0), deepNode])
            return [
                tab(pinned, p0),
                SidebarOutlineNode(item: .project(outer), children: [tab(outer, o0), innerNode]),
                SidebarOutlineNode(item: .project(next), children: [tab(next, n0)]),
                tab(scratch, x0),
            ]
        }
        /// The rows whose view is not at its row: the rows that slide.
        func sliding(_ outline: NSOutlineView) -> [Int] {
            (0 ..< outline.numberOfRows).filter { row in
                guard let view = outline.rowView(atRow: row, makeIfNecessary: false) else { return false }
                return view.frame.minY != outline.rect(ofRow: row).minY
            }
        }
        // Deep's tabs are rows 6, 7 and 8.
        for (dragged, targetRow, landing, after) in [
            (d2, 6, SidebarDropLanding.tabs(project: deep, before: d0), [d2, d0, d1]),
            (d0, 8, .tabs(project: deep, before: d2), [d1, d0, d2]),
        ] {
            for modelFirst in [true, false] {
                let log = Log()
                let (coordinator, window) = makeOutline(log: log)
                defer { window.close() }
                coordinator.update(config(rows([d0, d1, d2]), log: log))
                let outline = coordinator.outline
                outline.layoutSubtreeIfNeeded()
                let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: deep, tabID: dragged))))
                defer { pasteboard.releaseGlobally() }
                coordinator.dragBegan()
                let drag = FakeDrag(
                    location: location(outline, row: targetRow, fraction: 0.3, x: 130),
                    pasteboard: pasteboard,
                    window: window
                )
                _ = outline.draggingEntered(drag)
                _ = outline.draggingUpdated(drag)
                #expect(coordinator.shownDrop?.landing == landing)
                #expect(outline.prepareForDragOperation(drag))
                #expect(outline.performDragOperation(drag))
                outline.concludeDragOperation(drag)
                if modelFirst { coordinator.update(config(rows(after), log: log)) }
                coordinator.dragEnded()
                if !modelFirst { coordinator.update(config(rows(after), log: log)) }
                #expect(sliding(outline).isEmpty, "\(landing) model first \(modelFirst)")
                // The next change of the model, with no drop, slides.
                coordinator.update(config(rows([d0, d1, d2]), log: log))
                #expect(!sliding(outline).isEmpty)
            }
        }
        // A refused drop: the next change of the rows slides.
        let log = Log()
        log.refuses = true
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        coordinator.update(config(rows([d0, d1, d2]), log: log))
        let outline = coordinator.outline
        outline.layoutSubtreeIfNeeded()
        let pasteboard = try pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: deep, tabID: d2))))
        defer { pasteboard.releaseGlobally() }
        coordinator.dragBegan()
        let drag = FakeDrag(location: location(outline, row: 6, fraction: 0.3, x: 130), pasteboard: pasteboard, window: window)
        _ = outline.draggingEntered(drag)
        _ = outline.draggingUpdated(drag)
        #expect(outline.prepareForDragOperation(drag))
        #expect(!outline.performDragOperation(drag))
        outline.concludeDragOperation(drag)
        coordinator.dragEnded()
        coordinator.update(config(rows([d2, d0, d1]), log: log))
        #expect(!sliding(outline).isEmpty)
    }

    /// The rows of the model wait while a drag is on: the outline view
    /// never changes its rows under a drag. The end of the drag applies them.
    @Test
    func the_rows_wait_for_the_end_of_a_drag() {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        let added = UUID()
        // A drag of a row.
        coordinator.dragBegan()
        coordinator.update(config(roots(extraTabInOuter: added), log: log))
        #expect(outline.numberOfRows == 11)
        coordinator.dragEnded()
        #expect(outline.numberOfRows == 12)
        // A drag from another place over the rows.
        let pasteboard = panePasteboard()
        defer { pasteboard.releaseGlobally() }
        let drag = FakeDrag(location: location(outline, row: 2, fraction: 0.5, x: 130), pasteboard: pasteboard, window: window)
        _ = outline.draggingEntered(drag)
        coordinator.update(config(roots(), log: log))
        #expect(outline.numberOfRows == 12)
        outline.draggingExited(drag)
        #expect(outline.numberOfRows == 11)
    }

    /// The end of a drag, as AppKit sends it after a drop and after Escape:
    /// the destination's `draggingEnded` must not raise (NSOutlineView has
    /// no such method), and the rows of the model that waited come in
    /// (ui-review 0821).
    @Test
    func the_end_of_a_drop_or_a_cancel_applies_the_rows() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        let pasteboard = try self.pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: next, tabID: n0))))
        defer { pasteboard.releaseGlobally() }

        // A drop: the model changes in the drop, SwiftUI updates under the
        // drag, then AppKit ends the drag.
        coordinator.dragBegan()
        let drag = FakeDrag(location: location(outline, row: 2, fraction: 0.5, x: 130), pasteboard: pasteboard, window: window)
        _ = outline.draggingEntered(drag)
        _ = outline.draggingUpdated(drag)
        #expect(outline.prepareForDragOperation(drag))
        #expect(outline.performDragOperation(drag))
        coordinator.update(config(roots(extraTabInOuter: UUID()), log: log))
        #expect(outline.numberOfRows == 11)
        outline.concludeDragOperation(drag)
        outline.draggingEnded(drag)
        coordinator.dragEnded()
        #expect(outline.numberOfRows == 12)

        // Escape: no drop, AppKit sends the exit and the end.
        coordinator.dragBegan()
        let cancel = FakeDrag(location: location(outline, row: 2, fraction: 0.5, x: 130), pasteboard: pasteboard, window: window)
        _ = outline.draggingEntered(cancel)
        _ = outline.draggingUpdated(cancel)
        coordinator.update(config(roots(), log: log))
        outline.draggingExited(cancel)
        outline.draggingEnded(cancel)
        #expect(outline.numberOfRows == 12)
        coordinator.dragEnded()
        #expect(outline.numberOfRows == 11)
        #expect(coordinator.pillProject == nil)
    }

    /// A drag from another place (a pane, a row of another window) ends
    /// with `draggingEnded` only, after a drop that the rows refuse: the
    /// rows that waited come in. The refused drop closes AppKit's gap first,
    /// as every end of a drag on the rows does.
    @Test
    func a_drag_from_another_place_ends_at_dragging_ended() {
        let log = Log()
        log.refuses = true
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        let pasteboard = panePasteboard()
        defer { pasteboard.releaseGlobally() }
        let drag = FakeDrag(location: location(outline, row: 2, fraction: 0.5, x: 130), pasteboard: pasteboard, window: window)
        _ = outline.draggingEntered(drag)
        _ = outline.draggingUpdated(drag)
        coordinator.update(config(roots(extraTabInOuter: UUID()), log: log))
        #expect(outline.numberOfRows == 11)
        #expect(outline.prepareForDragOperation(drag))
        #expect(!outline.performDragOperation(drag))
        #expect(outline.numberOfRows == 11)
        outline.draggingEnded(drag)
        #expect(outline.numberOfRows == 12)
    }

    /// The end of a drag of a row applies the rows also when no exit and no
    /// drop came to the outline view.
    @Test
    func the_end_of_a_row_drag_applies_the_rows_with_no_destination_call() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        let pasteboard = try self.pasteboard(with: #require(SidebarOutlineDrag.writer(for: .tab(projectID: next, tabID: n0))))
        defer { pasteboard.releaseGlobally() }
        coordinator.dragBegan()
        let drag = FakeDrag(location: location(outline, row: 2, fraction: 0.5, x: 130), pasteboard: pasteboard, window: window)
        _ = outline.draggingEntered(drag)
        _ = outline.draggingUpdated(drag)
        coordinator.update(config(roots(extraTabInOuter: UUID()), log: log))
        // The pointer leaves the rows (AppKit's exit closes the gap). The
        // rows still wait for the end of the row's drag.
        outline.draggingExited(drag)
        #expect(outline.numberOfRows == 11)
        coordinator.dragEnded()
        #expect(outline.numberOfRows == 12)
        #expect(coordinator.pillProject == nil)
    }

    /// One state, one look (ui-review 0824): the pill between rows is
    /// AppKit's own drop target state, so it draws the same pixels as a drop
    /// on the row, and a row with no pill draws other pixels.
    @Test
    func the_pill_between_rows_looks_like_a_drop_on_the_row() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        let rowView = try #require(outline.rowView(atRow: 5, makeIfNecessary: true) as? SidebarOutlineRowView)
        func pixels() -> Data? {
            guard let rep = rowView.bitmapImageRepForCachingDisplay(in: rowView.bounds) else { return nil }
            rowView.cacheDisplay(in: rowView.bounds, to: rep)
            return rep.tiffRepresentation
        }
        let plain = try #require(pixels())
        #expect(pixels() == plain)
        rowView.isTargetForDropOperation = true
        let dropOn = try #require(pixels())
        rowView.isTargetForDropOperation = false
        rowView.isDropPill = true
        let pill = try #require(pixels())
        #expect(rowView.isTargetForDropOperation)
        #expect(pill == dropOn)
        #expect(pill != plain)
        // AppKit clears its own target: the pill stays while the drop wants it.
        rowView.isTargetForDropOperation = false
        #expect(rowView.isTargetForDropOperation)
        rowView.isDropPill = false
        #expect(!rowView.isTargetForDropOperation)
        #expect(pixels() == plain)
    }

    /// The drag image of a row is the row's label at its own size, inside
    /// the row, with no background box (ui-review 0824).
    @Test
    func the_drag_image_of_a_row_is_its_label() throws {
        let log = Log()
        let (coordinator, window) = makeOutline(log: log)
        defer { window.close() }
        let outline = coordinator.outline
        let cell = try #require(outline.view(atColumn: 0, row: 2, makeIfNecessary: true) as? SidebarHostingCell)
        let drag = try #require(cell.dragImage())
        #expect(drag.frame.width > 0 && drag.frame.height > 0)
        #expect(drag.frame.height <= cell.bounds.height)
        #expect(cell.bounds.insetBy(dx: -0.5, dy: -0.5).contains(drag.frame))
        let rep = try #require(drag.image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)))
        // No box: the corners are clear, and the label draws pixels.
        let corners = [(0, 0), (rep.pixelsWide - 1, 0), (0, rep.pixelsHigh - 1), (rep.pixelsWide - 1, rep.pixelsHigh - 1)]
        for (x, y) in corners {
            #expect((rep.colorAt(x: x, y: y)?.alphaComponent ?? 1) == 0)
        }
        var opaque = 0
        for x in 0 ..< rep.pixelsWide {
            for y in 0 ..< rep.pixelsHigh where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                opaque += 1
            }
        }
        #expect(opaque > 20)
        #expect(opaque < rep.pixelsWide * rep.pixelsHigh / 2)
    }

    /// A row with native views (the hover tracker of a project header, the
    /// spinner of a working tab) gets no yellow placeholder of `ImageRenderer`
    /// in its drag image, and a long title fits the row with no scaling.
    @Test
    func the_drag_image_leaves_out_native_views() throws {
        let cell = SidebarHostingCell()
        cell.frame = NSRect(x: 0, y: 0, width: 200, height: 28)
        let window = NSWindow(contentRect: cell.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(cell)
        let content = HStack {
            Label("A long project title that does not fit in the row", systemImage: "folder")
            HiddenInSidebarDragImage { ProgressView().controlSize(.mini) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HiddenInSidebarDragImage { RowHoverTracker(isHovered: .constant(false)) })
        cell.configure(item: .project(outer), content: AnyView(content), passesMouse: { _, _, _ in false })
        cell.layoutSubtreeIfNeeded()
        let drag = try #require(cell.dragImage())
        #expect(drag.frame.width <= cell.bounds.width + 0.5)
        #expect(drag.frame.size == drag.image.size)
        let rep = try #require(drag.image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)))
        var yellow = 0, opaque = 0
        for x in 0 ..< rep.pixelsWide {
            for y in 0 ..< rep.pixelsHigh {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { continue }
                opaque += 1
                if color.redComponent > 0.8, color.greenComponent > 0.7, color.blueComponent < 0.3 { yellow += 1 }
            }
        }
        #expect(yellow == 0)
        #expect(opaque > 20)
        #expect(opaque < rep.pixelsWide * rep.pixelsHigh / 2)
    }

    /// A help text is an AppKit view (`appKitHelp`), which `ImageRenderer`
    /// draws as a yellow box. The drag images of a row leave it out (UI
    /// review 1218). The same content in a plain render draws the box, so
    /// the count can see one.
    @Test
    func the_drag_image_leaves_out_the_help_view() throws {
        let cell = SidebarHostingCell()
        cell.frame = NSRect(x: 0, y: 0, width: 200, height: 28)
        let window = NSWindow(contentRect: cell.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView?.addSubview(cell)
        let content = HStack {
            Image(systemName: "terminal").appKitHelp("Idle")
            Text(verbatim: "zsh").appKitHelp(verbatim: "/Users/admin/notes.md")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        cell.configure(item: .project(outer), content: AnyView(content), passesMouse: { _, _, _ in false })
        cell.layoutSubtreeIfNeeded()
        let drag = try #require(cell.dragImage())
        #expect(try yellowPixels(in: drag.image) == 0)
        for conversion in [SidebarDragConversion.pinned, .scratch, .projectTab(fromPinned: true)] {
            let image = try #require(SidebarRowDragImage.image(
                row: AnyView(content), width: 200, isSelected: false, conversion: conversion, in: cell
            ))
            #expect(try yellowPixels(in: image) == 0)
        }
        let plain = ImageRenderer(content: content.frame(width: 200, height: 28))
        plain.scale = 2
        #expect(try yellowPixels(in: #require(plain.nsImage)) > 0)
    }

    private func yellowPixels(in image: NSImage) throws -> Int {
        let rep = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)))
        var yellow = 0
        for x in 0 ..< rep.pixelsWide {
            for y in 0 ..< rep.pixelsHigh {
                guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { continue }
                if color.redComponent > 0.8, color.greenComponent > 0.7, color.blueComponent < 0.3 { yellow += 1 }
            }
        }
        return yellow
    }

    /// The model's offset of a landing: the index of the row after it, or
    /// the end when that row is gone.
    @Test
    func a_landing_names_the_offset_of_the_row_after_it() {
        let ids = [o0, i0, d0]
        #expect(SidebarOutlineDrag.offset(before: i0, in: ids) == 1)
        #expect(SidebarOutlineDrag.offset(before: nil, in: ids) == 3)
        #expect(SidebarOutlineDrag.offset(before: UUID(), in: ids) == 3)
    }

    @Test
    func a_row_writes_its_drag_data_at_once() throws {
        let tabItem = try #require(SidebarOutlineDrag.writer(for: .tab(projectID: next, tabID: n0)))
        let projectItem = try #require(SidebarOutlineDrag.writer(for: .project(deep)))
        let tabBoard = pasteboard(with: tabItem)
        let projectBoard = pasteboard(with: projectItem)
        defer {
            tabBoard.releaseGlobally()
            projectBoard.releaseGlobally()
        }
        guard case let .tab(tab)? = SidebarOutlineDrag.item(on: tabBoard) else {
            Issue.record("no tab on the pasteboard")
            return
        }
        #expect(tab.tabID == n0)
        #expect(tab.sourceProjectID == next)
        guard case let .project(project)? = SidebarOutlineDrag.item(on: projectBoard) else {
            Issue.record("no project on the pasteboard")
            return
        }
        #expect(project.projectID == deep)
    }
}

/// A window that ends the drag over its rows when it closes, as AppKit
/// ends every real drag on its destination with an exit or a drop. An
/// outline view with an open gap keeps reading the drag in its layout.
private final class DragTestWindow: NSWindow {
    weak var scroll: NSScrollView?

    override func close() {
        if let scroll, let drag = FakeDrag.last(in: self) {
            scroll.draggingExited(drag)
        }
        super.close()
    }
}

private final class FakeDrag: NSObject, NSDraggingInfo {
    var location: NSPoint
    let pasteboard: NSPasteboard
    weak var window: NSWindow?

    /// Every fake drag stays alive to the end of the tests. An outline view
    /// keeps the dragging info of the last validation without a retain, and
    /// reads it again in its layout and in an exit, also after the test. A
    /// real drag's info is AppKit's own and lives as long as the drag.
    @MainActor private static var all: [FakeDrag] = []

    @MainActor
    init(location: NSPoint, pasteboard: NSPasteboard, window: NSWindow) {
        self.location = location
        self.pasteboard = pasteboard
        self.window = window
        super.init()
        Self.all.append(self)
    }

    @MainActor
    static func last(in window: NSWindow) -> FakeDrag? {
        all.last { $0.window === window }
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.move] }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to _: NSPoint) {}
    func resetSpringLoading() {}
    /// The one dragged item, as AppKit gives it to the destination.
    let item = NSDraggingItem(pasteboardWriter: NSPasteboardItem())

    func enumerateDraggingItems(
        options _: NSDraggingItemEnumerationOptions = [],
        for _: NSView?,
        classes _: [AnyClass],
        searchOptions _: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {
        var stop: ObjCBool = false
        block(item, 0, &stop)
    }
}
