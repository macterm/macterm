import AppKit
@testable import Macterm
import SwiftUI
import Testing
import UniformTypeIdentifiers

@MainActor
struct SidebarDragFeedbackTests {
    /// Two sidebar Lists in one window, as the native sidebar and the overlay
    /// sidebar are. Only the List with the probe gets the guard. Both keep
    /// AppKit's insertion line.
    @Test
    func only_the_list_with_the_probe_gets_the_guard() async throws {
        let guarded = GuardFlag()
        let content = HStack(spacing: 0) {
            sidebarList().background {
                SidebarDragFeedback(isGuarded: Binding(get: { guarded.value }, set: { guarded.value = $0 }))
            }
            sidebarList()
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        let outlines = try #require(await poll {
            let found = Self.outlines(in: window.contentView!)
            return found.count == 2 ? found : nil
        })
        let sorted = outlines.sorted {
            $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX
        }
        let probed = await poll { OutlineDropGuard.isGuarded(sorted[0]) ? true : nil }
        #expect(probed == true)
        #expect(!OutlineDropGuard.isGuarded(sorted[1]))
        #expect(sorted.allSatisfy { $0.draggingDestinationFeedbackStyle == .sourceList })
        // The List adds the project drop slots only when it knows that the
        // guard is on.
        #expect(await poll { guarded.value ? true : nil } == true)
    }

    @Test
    func a_frame_that_no_outline_covers_finds_nothing() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        #expect(SidebarDragFeedback.ProbeView.outline(at: NSRect(x: 0, y: 0, width: 50, height: 50), in: root) == nil)
        #expect(SidebarDragFeedback.ProbeView.outline(at: .zero, in: root) == nil)
    }

    /// A drag across a section, out of the outline view (as onto a project
    /// header with its own drop destination), back in, and a drop.
    @Test
    func a_drag_that_leaves_the_outline_and_comes_back_drops_at_its_slot() async throws {
        let drops = DropLog()
        let content = List {
            ForEach(["A", "B"], id: \.self) { key in
                DisclosureGroup(isExpanded: .constant(true)) {
                    ForEach(["\(key)0", "\(key)1"], id: \.self) { Text($0) }
                        .dropDestination(for: String.self) { items, offset in
                            drops.entries.append("\(key) \(items) \(offset)")
                        }
                } label: {
                    Text(key).dropDestination(for: String.self) { _, _ in true }
                }
            }
        }
        .listStyle(.sidebar)
        .background { SidebarDragFeedback(isGuarded: .constant(false)) }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows == 6 ? $0 : nil
            }
        })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("A1", forType: .string)
        func point(row: Int, fraction: CGFloat) -> NSPoint {
            let rect = outline.rect(ofRow: row)
            return outline.convert(NSPoint(x: rect.midX, y: rect.minY + rect.height * fraction), to: nil)
        }
        let drag = FakeDrag(location: point(row: 1, fraction: 0.2), pasteboard: pasteboard, window: window)

        #expect(!outline.draggingEntered(drag).isEmpty)
        // Into the rows of section B (rows: A, A0, A1, B, B0, B1).
        drag.location = point(row: 4, fraction: 0.8)
        #expect(!outline.draggingUpdated(drag).isEmpty)
        outline.draggingExited(drag)
        #expect(drops.entries.isEmpty)
        // Back in, above A1, and drop.
        drag.location = point(row: 2, fraction: 0.2)
        #expect(!outline.draggingEntered(drag).isEmpty)
        #expect(outline.prepareForDragOperation(drag))
        #expect(outline.performDragOperation(drag))
        outline.concludeDragOperation(drag)

        let log = await poll { drops.entries.isEmpty ? nil : drops.entries }
        #expect(log == ["A [\"A1\"] 1"])
    }

    /// A project drag shows its line at the project slot nearest to the
    /// pointer, and the drop lands at that slot. The rows: A (A0, A1),
    /// B (B0, B.x (Bx0), B.y), C, D (D0, D.e), and scratch rows S0 and S1, as
    /// the sidebar has them. B.y, C and D.e have no rows. The scratch
    /// `ForEach` takes a project at its first slot, as with the drop guard in
    /// the app. The test calls the outline view, so the header rows
    /// do not take the drag here as their own drop views do in the app.
    @Test
    func a_project_drag_drops_at_the_slot_of_its_line() async throws {
        let drops = DropLog()
        let paths = DragPaths()
        let tree = [
            ProbeNode(name: "A", tabs: ["A0", "A1"], children: []),
            ProbeNode(name: "B", tabs: ["B0"], children: [
                ProbeNode(name: "B.x", tabs: ["Bx0"], children: []),
                ProbeNode(name: "B.y", tabs: [], children: []),
            ]),
            ProbeNode(name: "C", tabs: [], children: []),
            ProbeNode(name: "D", tabs: ["D0"], children: [ProbeNode(name: "D.e", tabs: [], children: [])]),
        ]
        let projectType = NSPasteboard.PasteboardType(UTType.mactermProject.identifier)
        let content = List {
            ForEach(tree) { ProbeProjectRow(node: $0, drops: drops) }
                .dropDestination(for: MovableProject.self) { _, offset in
                    drops.entries.append("top \(offset)")
                }
            ForEach(["S0", "S1"], id: \.self) { Text($0) }
                .dropDestination(for: MovableProject.self) { _, offset in
                    drops.entries.append("scratch \(offset)")
                }
        }
        .listStyle(.sidebar)
        .background {
            SidebarDragFeedback(
                branches: .init(types: [projectType], topLevelCount: tree.count, trailingCount: 2),
                isGuarded: .constant(false)
            ) { event in
                if case let .over(_, path, _) = event { paths.values.append(path) }
            }
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        // Rows: 0 A, 1 A0, 2 A1, 3 B, 4 B0, 5 B.x, 6 Bx0, 7 B.y, 8 C, 9 D,
        // 10 D0, 11 D.e, 12 S0, 13 S1.
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows == 14 ? $0 : nil
            }
        })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try pasteboard.setData(JSONEncoder().encode(MovableProject(projectID: UUID())), forType: projectType)

        /// `x` is a fraction of the width: AppKit puts the line at the
        /// level of the pointer, so a pointer at the left edge takes the top
        /// level.
        func drop(row: Int, fraction: CGFloat, x: CGFloat = 0.5) async -> [String] {
            drops.entries = []
            let rect = outline.rect(ofRow: row)
            let location = outline.convert(
                NSPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * fraction),
                to: nil
            )
            let drag = FakeDrag(location: location, pasteboard: pasteboard, window: window)
            _ = outline.draggingEntered(drag)
            _ = outline.draggingUpdated(drag)
            guard outline.prepareForDragOperation(drag), outline.performDragOperation(drag) else {
                outline.draggingExited(drag)
                return []
            }
            outline.concludeDragOperation(drag)
            return await poll { drops.entries.isEmpty ? nil : drops.entries } ?? []
        }
        /// The project path that a validation at the point reports
        /// (`OutlineDropGuard.projectPath`): the project of the line's slot.
        func path(row: Int, fraction: CGFloat, x: CGFloat = 0.5) async -> [Int]?? {
            paths.values = []
            let rect = outline.rect(ofRow: row)
            let location = outline.convert(
                NSPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * fraction),
                to: nil
            )
            let drag = FakeDrag(location: location, pasteboard: pasteboard, window: window)
            _ = outline.draggingEntered(drag)
            let value = await poll { paths.values.last }
            outline.draggingExited(drag)
            return value
        }

        // The slot's project: B for a slot among the projects inside B, D
        // for a slot inside D, and none for a slot at the top level.
        #expect(await path(row: 4, fraction: 0.5) == .some([1]))
        #expect(await path(row: 6, fraction: 0.5) == .some([1]))
        #expect(await path(row: 11, fraction: 0.9) == .some([3]))
        #expect(await path(row: 3, fraction: 0.1) == .some(nil))
        #expect(await path(row: 12, fraction: 0.5, x: 0.02) == .some(nil))

        // On A's tabs (A has no projects inside): the nearer of the slots
        // before A and after A.
        #expect(await drop(row: 1, fraction: 0.2) == ["top 0"])
        #expect(await drop(row: 2, fraction: 0.5) == ["top 1"])
        // On the upper half of B's row: before B, the same slot.
        #expect(await drop(row: 3, fraction: 0.1) == ["top 1"])
        // On B's tab: inside B, before its first project, which is nearer
        // than the slot before B.
        #expect(await drop(row: 4, fraction: 0.5) == ["into B 0"])
        // On the tab of B.x: after B.x, inside B.
        #expect(await drop(row: 6, fraction: 0.5) == ["into B 1"])
        // On the upper half of C's row, at the left edge: before C. Farther
        // right, the line is at the level of B's projects: after B.y.
        #expect(await drop(row: 8, fraction: 0.1, x: 0.02) == ["top 2"])
        #expect(await drop(row: 8, fraction: 0.1) == ["into B 2"])
        // Below B.y and below C, which have no rows (no crash): after them.
        #expect(await drop(row: 7, fraction: 0.9) == ["into B 2"])
        #expect(await drop(row: 8, fraction: 0.9) == ["top 3"])
        // On D's tab, where the only project inside has no rows: inside D.
        #expect(await drop(row: 10, fraction: 0.5) == ["into D 0"])
        #expect(await drop(row: 11, fraction: 0.9) == ["into D 1"])
        // On the scratch rows, at the left edge: the slot after the last
        // project, which is the first slot of the scratch rows. Farther
        // right on the first scratch row, the line is inside D: after D.e.
        #expect(await drop(row: 12, fraction: 0.5, x: 0.02) == ["scratch 0"])
        #expect(await drop(row: 12, fraction: 0.5) == ["into D 1"])
        #expect(await drop(row: 13, fraction: 0.9) == ["scratch 0"])
    }

    /// A project dropped at the bottom of the list goes to the end of the
    /// top level, also when the last project has a project inside it
    /// (issue 0637). Before, a drop on the lower half of the last row and
    /// just below it went into the last project, and a drop far below the
    /// rows went to the top of the list.
    @Test
    func a_project_drag_at_the_bottom_of_the_list_goes_to_the_top_level() async throws {
        let drops = DropLog()
        let tree = [
            ProbeNode(name: "A", tabs: ["A0"], children: []),
            ProbeNode(name: "D", tabs: ["D0"], children: [ProbeNode(name: "D.e", tabs: ["De0"], children: [])]),
        ]
        let projectType = NSPasteboard.PasteboardType(UTType.mactermProject.identifier)
        let content = List {
            ForEach(tree) { ProbeProjectRow(node: $0, drops: drops) }
                .dropDestination(for: MovableProject.self) { _, offset in
                    drops.entries.append("top \(offset)")
                }
        }
        .listStyle(.sidebar)
        .background {
            SidebarDragFeedback(
                branches: .init(types: [projectType], topLevelCount: tree.count),
                isGuarded: .constant(false)
            )
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        // Rows: 0 A, 1 A0, 2 D, 3 D0, 4 D.e, 5 De0.
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows == 6 ? $0 : nil
            }
        })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try pasteboard.setData(JSONEncoder().encode(MovableProject(projectID: UUID())), forType: projectType)

        func drop(row: Int, fraction: CGFloat, x: CGFloat = 0.5) async -> [String] {
            drops.entries = []
            let rect = outline.rect(ofRow: row)
            let location = outline.convert(
                NSPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * fraction),
                to: nil
            )
            let drag = FakeDrag(location: location, pasteboard: pasteboard, window: window)
            _ = outline.draggingEntered(drag)
            _ = outline.draggingUpdated(drag)
            guard outline.prepareForDragOperation(drag), outline.performDragOperation(drag) else {
                outline.draggingExited(drag)
                return []
            }
            outline.concludeDragOperation(drag)
            return await poll { drops.entries.isEmpty ? nil : drops.entries } ?? []
        }

        // The upper half of the last row: inside D, as before.
        #expect(await drop(row: 5, fraction: 0.2) == ["into D 1"])
        // The lower half of the last row, just below it, and far below it,
        // at the left and in the middle: the end of the top level.
        for fraction: CGFloat in [0.7, 1.5, 4] {
            for x: CGFloat in [0.05, 0.5] {
                #expect(await drop(row: 5, fraction: fraction, x: x) == ["top 2"], "\(fraction) \(x)")
            }
        }
        // The other slots do not change: on D's tab, inside D.
        #expect(await drop(row: 3, fraction: 0.5) == ["into D 0"])
    }

    /// Issue 0728 and ui-reviews 0738 and 0749: a tab of Inner held over
    /// the tabs of Outer, its parent, while the CLI adds a tab to Outer,
    /// closes one, and adds one to Inner. In the gap style, AppKit raised
    /// "Setting the gap row while updating" in the row updates: the app
    /// crashed, or the List drew no change again and the drop was lost. With
    /// the insertion line, the rows change under the held drag, the drag
    /// validates again, and the drop lands.
    @Test
    func a_held_drag_over_rows_that_the_cli_changes_drops_at_its_slot() async throws {
        let tabs = ProbeTabs(outer: ["O0", "O1", "O2", "O3"], inner: ["I0", "I1", "I2"])
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ProbeTabsList(tabs: tabs))
        window.layoutIfNeeded()

        // Rows: 0 Outer, 1-4 O0-O3, 5 Inner, 6-8 I0-I2.
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows == 9 ? $0 : nil
            }
        })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try pasteboard.setData(
            JSONEncoder().encode(MovableTab(tabID: UUID(), sourceProjectID: UUID())),
            forType: NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
        )
        func point(row: Int, fraction: CGFloat) -> NSPoint {
            let rect = outline.rect(ofRow: row)
            return outline.convert(NSPoint(x: rect.midX, y: rect.minY + rect.height * fraction), to: nil)
        }
        let drag = FakeDrag(location: point(row: 2, fraction: 0.8), pasteboard: pasteboard, window: window)
        drag.source = outline
        #expect(!outline.draggingEntered(drag).isEmpty)

        // `tab new --project Outer`, a small move, `tab close`, `tab new
        // --project Inner`, a move: each change in a turn of its own.
        tabs.outer.append("O4")
        #expect(await poll { outline.numberOfRows == 10 ? true : nil } == true)
        drag.location = point(row: 2, fraction: 0.75)
        #expect(!outline.draggingUpdated(drag).isEmpty)
        tabs.outer.remove(at: 2)
        #expect(await poll { outline.numberOfRows == 9 ? true : nil } == true)
        tabs.inner.append("I3")
        #expect(await poll { outline.numberOfRows == 10 ? true : nil } == true)
        // Rows: 0 Outer, 1 O0, 2 O1, 3 O3, 4 O4, 5 Inner, 6-9 I0-I3. The
        // lower half of O1: the slot after it.
        drag.location = point(row: 2, fraction: 0.8)
        #expect(!outline.draggingUpdated(drag).isEmpty)
        #expect(outline.prepareForDragOperation(drag))
        #expect(outline.performDragOperation(drag))
        outline.concludeDragOperation(drag)
        #expect(await poll { tabs.drops.isEmpty ? nil : tabs.drops } == ["Outer 2"])

        // The List still follows the model, and the next drag drops.
        tabs.outer.append("O5")
        #expect(await poll { outline.numberOfRows == 11 ? true : nil } == true)
        tabs.drops = []
        drag.location = point(row: 1, fraction: 0.2)
        #expect(!outline.draggingEntered(drag).isEmpty)
        #expect(outline.prepareForDragOperation(drag))
        #expect(outline.performDragOperation(drag))
        outline.concludeDragOperation(drag)
        #expect(await poll { tabs.drops.isEmpty ? nil : tabs.drops } == ["Outer 0"])
    }

    /// Pinned rows above the projects, and headers with their own drop
    /// views, as in the sidebar. A project drag has no slot among the pinned
    /// rows (ui-review 0613: a gap opened after the last pinned row). On the
    /// first tab of a project, the slot before the project would move the
    /// header under the pointer, where its drop view takes the drag. So the
    /// gap goes after the tabs there. (The fake drag calls the outline view,
    /// so the test checks the slot, not the routing to the header.)
    @Test
    func a_project_drag_has_no_slot_on_pinned_rows_and_a_stable_slot_on_a_first_tab() async throws {
        let drops = DropLog()
        let tree = [
            ProbeNode(name: "P", tabs: ["T0", "T1", "T2"], children: []),
            ProbeNode(name: "Q", tabs: ["Q0"], children: []),
        ]
        let projectType = NSPasteboard.PasteboardType(UTType.mactermProject.identifier)
        let content = List {
            Section {
                ForEach(["W0", "W1"], id: \.self) { Text($0) }
                    .dropDestination(for: MovableTab.self) { _, offset in
                        drops.entries.append("pinned \(offset)")
                    }
            }
            ForEach(tree) { ProbeProjectRow(node: $0, drops: drops, headerTakesDrops: true) }
                .dropDestination(for: MovableProject.self) { _, offset in
                    drops.entries.append("top \(offset)")
                }
        }
        .listStyle(.sidebar)
        .background {
            SidebarDragFeedback(
                branches: .init(types: [projectType], topLevelCount: tree.count),
                isGuarded: .constant(false)
            )
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        // Rows: (the section), W0, W1, P, T0, T1, T2, Q, Q0.
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows >= 8 ? $0 : nil
            }
        })
        let base = outline.numberOfRows - 8
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try pasteboard.setData(JSONEncoder().encode(MovableProject(projectID: UUID())), forType: projectType)

        func drop(row: Int, fraction: CGFloat) async -> [String] {
            drops.entries = []
            let rect = outline.rect(ofRow: base + row)
            let location = outline.convert(NSPoint(x: rect.midX, y: rect.minY + rect.height * fraction), to: nil)
            let drag = FakeDrag(location: location, pasteboard: pasteboard, window: window)
            _ = outline.draggingEntered(drag)
            _ = outline.draggingUpdated(drag)
            guard outline.prepareForDragOperation(drag), outline.performDragOperation(drag) else {
                outline.draggingExited(drag)
                return []
            }
            outline.concludeDragOperation(drag)
            return await poll { drops.entries.isEmpty ? nil : drops.entries } ?? []
        }

        // On the pinned rows: the guard gives AppKit no slot, so no gap
        // opens and no drop lands.
        for (row, fraction) in [(0, 0.2), (0, 0.5), (1, 0.5), (1, 0.9)] {
            let rect = outline.rect(ofRow: base + row)
            let location = outline.convert(NSPoint(x: rect.midX, y: rect.minY + rect.height * fraction), to: nil)
            let drag = FakeDrag(location: location, pasteboard: pasteboard, window: window)
            #expect(outline.draggingEntered(drag).isEmpty, "pinned row \(row) at \(fraction)")
            #expect(outline.draggingUpdated(drag).isEmpty, "pinned row \(row) at \(fraction)")
            outline.draggingExited(drag)
        }
        #expect(await drop(row: 1, fraction: 0.9).isEmpty)
        // On the first tab of P: before P at its upper edge, else after P.
        #expect(await drop(row: 3, fraction: 0.1) == ["top 0"])
        #expect(await drop(row: 3, fraction: 0.5) == ["top 1"])
        // On the last tab of P and on the one tab of Q: after the project.
        #expect(await drop(row: 5, fraction: 0.5) == ["top 1"])
        #expect(await drop(row: 7, fraction: 0.5) == ["top 2"])
    }

    /// The sidebar opens its pin band while a tab drag is on the rows
    /// (`PinTabDropZone`). The probe reports each validation, the exit and
    /// the drop, after the AppKit call: a state change inside a validation
    /// lost a tab drop between rows. A row update during the
    /// drag is not an exit.
    @Test
    func the_probe_reports_a_row_drag_until_it_exits_or_drops() async throws {
        let drops = DropLog()
        let expansion = ProbeExpansion(open: ["A"])
        let tree = [
            ProbeNode(name: "A", tabs: ["A0", "A1"], children: []),
            ProbeNode(name: "B", tabs: ["B0"], children: []),
        ]
        let reports = DragReports()
        let content = List {
            ForEach(tree) { ProbeProjectRow(node: $0, drops: drops, expansion: expansion) }
        }
        .listStyle(.sidebar)
        .background {
            SidebarDragFeedback(isGuarded: .constant(false)) { event in
                switch event {
                case .over: reports.values.append("over")
                case .exited: reports.values.append("exited")
                case .ended: reports.values.append("ended")
                }
            }
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        // Rows: 0 A, 1 A0, 2 A1, 3 B (closed).
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows == 4 ? $0 : nil
            }
        })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try pasteboard.setData(
            JSONEncoder().encode(MovableTab(tabID: UUID(), sourceProjectID: UUID())),
            forType: NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
        )
        func point(row: Int, fraction: CGFloat) -> NSPoint {
            let rect = outline.rect(ofRow: row)
            return outline.convert(NSPoint(x: rect.midX, y: rect.minY + rect.height * fraction), to: nil)
        }

        let drag = FakeDrag(location: point(row: 1, fraction: 0.8), pasteboard: pasteboard, window: window)
        #expect(!outline.draggingEntered(drag).isEmpty)
        // Not inside the validation: on a later turn of the run loop.
        #expect(reports.values.isEmpty)
        #expect(await poll { reports.values.last == "over" ? true : nil } == true)
        // B opens under the held drag: no exit.
        expansion.open.insert("B")
        #expect(await poll { outline.numberOfRows == 5 ? true : nil } == true)
        #expect(!reports.values.contains("exited"))
        outline.draggingExited(drag)
        #expect(await poll { reports.values.last == "exited" ? true : nil } == true)
        // Back in, and a drop between A0 and A1.
        drag.location = point(row: 1, fraction: 0.8)
        #expect(!outline.draggingEntered(drag).isEmpty)
        #expect(await poll { reports.values.last == "over" ? true : nil } == true)
        #expect(outline.prepareForDragOperation(drag))
        #expect(outline.performDragOperation(drag))
        outline.concludeDragOperation(drag)
        #expect(await poll { reports.values.last == "ended" ? true : nil } == true)
        let log = await poll { drops.entries.isEmpty ? nil : drops.entries }
        #expect(log == ["tab A 1"])
    }

    /// Each validation reports the project that a drop at its slot goes
    /// into, as a path (`OutlineDropGuard.projectPath`): on a slot among a
    /// project's tabs, among the projects inside it, and in a nested
    /// project. A slot with no project, or a slot that the rows refuse,
    /// reports none. The sidebar highlights the row of that project.
    @Test
    func a_validation_reports_the_project_of_its_slot() async throws {
        let drops = DropLog()
        let reports = DragPaths()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        // A leading row before the projects, as the pinned rows.
        window.contentView = NSHostingView(rootView: ProbeNestedList(drops: drops, leadingRow: true) { event in
            if case let .over(_, path, _) = event { reports.values.append(path) }
        })
        window.layoutIfNeeded()
        // Rows: the leading section, then 0 Outer, 1 O0, 2 O1, 3 Inner, 4 I0,
        // 5 I1, 6 Next, 7 N0 after it. The section can add a row of its own.
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows > 8 ? $0 : nil
            }
        })
        let first = outline.numberOfRows - 8
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try pasteboard.setData(
            JSONEncoder().encode(MovableTab(tabID: UUID(), sourceProjectID: UUID())),
            forType: NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
        )
        /// `row` counts from Outer. A negative row is in the leading section.
        func path(row: Int, fraction: CGFloat, x: CGFloat? = nil) async -> [Int]?? {
            reports.values = []
            let rect = outline.rect(ofRow: first + row)
            let location = outline.convert(NSPoint(x: x ?? rect.midX, y: rect.minY + rect.height * fraction), to: nil)
            let drag = FakeDrag(location: location, pasteboard: pasteboard, window: window)
            _ = outline.draggingEntered(drag)
            let value = await poll { reports.values.last }
            outline.draggingExited(drag)
            return value
        }
        func indent(_ row: Int) -> CGFloat {
            outline.frameOfCell(atColumn: 0, row: first + row).minX + 4
        }
        let tabIndent = indent(5)
        let innerIndent = indent(3)
        // Between O0 and O1: Outer.
        #expect(await path(row: 1, fraction: 0.8) == .some([0]))
        // Between I0 and I1: Inner, the third row of Outer.
        #expect(await path(row: 4, fraction: 0.8) == .some([0, 2]))
        // On the middle of a tab row, AppKit proposes a drop on the row.
        // SwiftUI gives AppKit a slot beside the row (`setDropItem`), and the
        // line and the project are those of that slot.
        #expect(await path(row: 1, fraction: 0.5) == .some([0]))
        #expect(await path(row: 4, fraction: 0.5) == .some([0, 2]))
        // Below I1, by the indent: Inner, or Outer after its tabs.
        #expect(await path(row: 5, fraction: 0.9, x: tabIndent) == .some([0, 2]))
        #expect(await path(row: 5, fraction: 0.9, x: innerIndent) == .some([0]))
        // Next's tab: Next.
        #expect(await path(row: 7, fraction: 0.2) == .some([1]))
        // The top edge of Next at the top level: the rows refuse the tab.
        #expect(await path(row: 6, fraction: 0.1, x: indent(0)) == .some(nil))
        // The last row of the leading section is in no project.
        #expect(await path(row: -1, fraction: 0.5) == .some(nil))
    }

    /// The project row that shows the pill is the project that a drop at the
    /// pointer puts the tab in, over the whole height of the last tab of a
    /// nested project and the top edge of the next project, at several
    /// indents (ui-reviews 0770, 0784). Each case glides in from a point
    /// that shows a pill, so a pill that a later validation does not replace
    /// fails. Every drop that lands has a line. A pill shows only with a
    /// line, and a drop there goes into that project.
    @Test
    func the_pill_names_the_project_that_takes_the_drop_across_the_last_tab_row() async throws {
        let drops = DropLog()
        let reports = DragPaths()
        let lines = DragLines()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ProbeDeepList(drops: drops) { event in
            switch event {
            case let .over(_, path, line):
                reports.values.append(path)
                lines.values.append(line)
            case .exited,
                 .ended: reports.values.append(nil)
            }
        })
        window.layoutIfNeeded()
        // After the leading section: 0 Outer, 1 O0, 2 Inner, 3 I0, 4 Deep,
        // 5 D0, 6 D1, 7 Next, 8 N0.
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows > 9 ? $0 : nil
            }
        })
        let first = outline.numberOfRows - 9
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try pasteboard.setData(
            JSONEncoder().encode(MovableTab(tabID: UUID(), sourceProjectID: UUID())),
            forType: NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
        )
        func point(row: Int, fraction: CGFloat, x: CGFloat) -> NSPoint {
            let rect = outline.rect(ofRow: first + row)
            return outline.convert(NSPoint(x: x, y: rect.minY + rect.height * fraction), to: nil)
        }
        /// The project path of the place where a drop landed.
        func project(of landing: String) -> [Int]? {
            if landing.hasPrefix("tab Deep") { return [0, 1, 1] }
            if landing.hasPrefix("tab Inner") || landing == "after the tabs of Inner" { return [0, 1] }
            if landing.hasPrefix("tab Outer") || landing == "after the tabs of Outer" { return [0] }
            if landing.hasPrefix("tab Next") { return [1] }
            return nil
        }
        func indent(_ row: Int) -> CGFloat {
            outline.frameOfCell(atColumn: 0, row: first + row).minX + 4
        }
        let tabIndent = indent(6)
        let cases: [(row: Int, fraction: CGFloat)] =
            stride(from: 0.05, through: 0.95, by: 0.075).map { (6, CGFloat($0)) }
                + [(6, 0.99), (7, 0.01), (7, 0.05), (7, 0.15), (7, 0.3)]
        var failures: [String] = []
        var pills = 0
        for x in [CGFloat(2), 10, 20, indent(0), indent(2), indent(4), tabIndent] {
            for (row, fraction) in cases {
                drops.entries = []
                reports.values = []
                // Start where Deep shows the pill: the line between D0 and D1.
                let drag = FakeDrag(location: point(row: 6, fraction: 0.05, x: tabIndent), pasteboard: pasteboard, window: window)
                _ = outline.draggingEntered(drag)
                guard await poll({ reports.values.last.flatMap(\.self) }) == [0, 1, 1] else {
                    failures.append("no start pill")
                    outline.draggingExited(drag)
                    continue
                }
                drag.location = point(row: row, fraction: fraction, x: x)
                _ = outline.draggingUpdated(drag)
                try await Task.sleep(for: .milliseconds(40))
                let pill = reports.values.last.flatMap(\.self)
                let line = lines.values.last ?? false
                var landing = "refused"
                if outline.prepareForDragOperation(drag), outline.performDragOperation(drag) {
                    outline.concludeDragOperation(drag)
                    landing = await poll { drops.entries.isEmpty ? nil : drops.entries.joined() } ?? "none"
                } else {
                    outline.draggingExited(drag)
                }
                // Every drop that lands has a line. A pill means a line and
                // a drop into its project.
                if landing != "refused", !line {
                    failures.append("x \(Int(x)) row \(row) at \(fraction): no line, drop \(landing)")
                }
                if let pill {
                    if !line { failures.append("x \(Int(x)) row \(row) at \(fraction): pill \(pill) with no line") }
                    pills += 1
                    if pill != project(of: landing) {
                        failures.append("x \(Int(x)) row \(row) at \(fraction): pill \(pill), drop \(landing)")
                    }
                }
            }
        }
        #expect(failures.isEmpty, "\(failures)")
        // The seams between rows show a pill.
        #expect(pills > 0)

        // The one rule of the pill, for the slot that AppKit keeps: a line
        // (an index of 0 or more) and an operation, or no pill.
        let deep = outline.item(atRow: first + 4) as AnyObject?
        let branches = OutlineDropGuard.Branches(topLevelCount: 2)
        func pill(_ item: AnyObject?, _ index: Int, _ operation: NSDragOperation) -> [Int]? {
            OutlineDropGuard.highlightPath(
                of: OutlineDropGuard.Slot(item: item, index: index),
                operation: operation,
                in: outline,
                branches: branches
            )
        }
        #expect(pill(deep, 2, .move) == [0, 1, 1])
        #expect(pill(deep, 0, .move) == [0, 1, 1])
        #expect(pill(deep, 2, []) == nil)
        #expect(pill(deep, NSOutlineViewDropOnItemIndex, .move) == nil)
        #expect(pill(deep, -2, .move) == nil)
        #expect(pill(nil, 1, .move) == nil)
    }

    /// Where a tab goes below the last tab of a nested project (Inner in
    /// Outer), by the indent of the pointer. The line starts at the indent of
    /// the project that takes the drop.
    /// - At the indent of the tabs (straight below the last tab): into
    ///   Inner, at its end.
    /// - At the indent of Inner's header: into Outer, after its tabs. A tab
    ///   always goes before the projects inside its project.
    /// - Farther left: the top level takes no tab, so AppKit falls back to
    ///   Inner. Over the next top-level project, no drop.
    @Test
    func a_tab_below_the_last_tab_of_a_nested_project_goes_by_the_indent() async throws {
        let drops = DropLog()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 400),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: ProbeNestedList(drops: drops))
        window.layoutIfNeeded()
        // Rows: 0 Outer, 1 O0, 2 O1, 3 Inner, 4 I0, 5 I1, 6 Next, 7 N0.
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows == 8 ? $0 : nil
            }
        })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try pasteboard.setData(
            JSONEncoder().encode(MovableTab(tabID: UUID(), sourceProjectID: UUID())),
            forType: NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
        )
        func drop(row: Int, fraction: CGFloat, x: CGFloat) async -> [String] {
            drops.entries = []
            let rect = outline.rect(ofRow: row)
            let location = outline.convert(NSPoint(x: x, y: rect.minY + rect.height * fraction), to: nil)
            let drag = FakeDrag(location: location, pasteboard: pasteboard, window: window)
            _ = outline.draggingEntered(drag)
            _ = outline.draggingUpdated(drag)
            guard outline.prepareForDragOperation(drag), outline.performDragOperation(drag) else {
                outline.draggingExited(drag)
                return ["refused"]
            }
            outline.concludeDragOperation(drag)
            return await poll { drops.entries.isEmpty ? nil : drops.entries } ?? ["none"]
        }
        func indent(_ row: Int) -> CGFloat {
            outline.frameOfCell(atColumn: 0, row: row).minX
        }
        let tabIndent = indent(5) + 4
        let innerIndent = indent(3) + 4
        let outerIndent = indent(0) + 4
        // The lower half of I1, and the top edge of Next below it.
        for (row, fraction) in [(5, 0.9), (6, 0.1)] {
            #expect(await drop(row: row, fraction: fraction, x: tabIndent) == ["tab Inner 2"])
            #expect(await drop(row: row, fraction: fraction, x: innerIndent) == ["after the tabs of Outer"])
        }
        #expect(await drop(row: 5, fraction: 0.9, x: outerIndent) == ["tab Inner 2"])
        #expect(await drop(row: 5, fraction: 0.9, x: 2) == ["tab Inner 2"])
        #expect(await drop(row: 6, fraction: 0.1, x: outerIndent) == ["refused"])
    }

    /// The empty Pin Tab band, as the sidebar wires it: the row observer
    /// opens it for a tab drag on the rows (no pinned tab), not for a project
    /// drag, and it closes after the drop and after an exit.
    @Test
    func the_pin_band_opens_for_a_tab_drag_on_the_rows_and_closes_after_it() async throws {
        let drops = DropLog()
        let presence = PinDragPresence()
        let tree = [ProbeNode(name: "A", tabs: ["A0", "A1"], children: [])]
        let content = List {
            ForEach(tree) { ProbeProjectRow(node: $0, drops: drops) }
        }
        .listStyle(.sidebar)
        .background {
            // The same handler as `SidebarContent`.
            SidebarDragFeedback(isGuarded: .constant(false)) { event in
                switch event {
                case let .over(pasteboard, _, _):
                    presence.set(.rows, holds: PinDragPresence.isPinnable(pasteboard))
                case .exited:
                    presence.set(.rows, holds: false)
                case .ended:
                    presence.reset()
                }
            }
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        // Rows: 0 A, 1 A0, 2 A1.
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows == 3 ? $0 : nil
            }
        })
        func band() -> Bool {
            PinTabDropZone.isBandVisible(showsBand: true, isDragOnSidebar: presence.isActive, isTargeted: false)
        }
        let tabType = NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        try pasteboard.setData(JSONEncoder().encode(MovableTab(tabID: UUID(), sourceProjectID: UUID())), forType: tabType)
        let rect = outline.rect(ofRow: 1)
        let drag = FakeDrag(
            location: outline.convert(NSPoint(x: rect.midX, y: rect.minY + rect.height * 0.8), to: nil),
            pasteboard: pasteboard,
            window: window
        )

        // A drop on the rows.
        _ = outline.draggingEntered(drag)
        #expect(await poll { band() ? true : nil } == true)
        #expect(outline.prepareForDragOperation(drag))
        #expect(outline.performDragOperation(drag))
        outline.concludeDragOperation(drag)
        #expect(await poll { band() ? nil : true } == true)
        // A drag that leaves.
        _ = outline.draggingEntered(drag)
        #expect(await poll { band() ? true : nil } == true)
        outline.draggingExited(drag)
        #expect(await poll { band() ? nil : true } == true)
        // A project drag does not open it.
        pasteboard.clearContents()
        try pasteboard.setData(
            JSONEncoder().encode(MovableProject(projectID: UUID())),
            forType: NSPasteboard.PasteboardType(UTType.mactermProject.identifier)
        )
        _ = outline.draggingEntered(drag)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!band())
        outline.draggingExited(drag)
    }

    /// The geometry of a header with a drop destination of the height of
    /// its label, as in the sidebar: over the middle of the row, the
    /// header's own drop view takes the drag. Near the top or bottom edge,
    /// the outline view takes it.
    @Test
    func the_middle_of_a_header_takes_the_drop_and_its_edges_do_not() async throws {
        let drops = DropLog()
        let tree = [
            ProbeNode(name: "A", tabs: ["A0"], children: []),
            ProbeNode(name: "B", tabs: ["B0"], children: []),
        ]
        let content = List {
            ForEach(tree) { ProbeProjectRow(node: $0, drops: drops, headerTakesDrops: true) }
        }
        .listStyle(.sidebar)
        .background { SidebarDragFeedback(isGuarded: .constant(false)) }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: content)
        window.layoutIfNeeded()

        // Rows: 0 A, 1 A0, 2 B, 3 B0.
        let outline = try #require(await poll {
            window.contentView.flatMap { Self.outlines(in: $0).first }.flatMap {
                OutlineDropGuard.isGuarded($0) && $0.numberOfRows == 4 ? $0 : nil
            }
        })
        func taker(row: Int, fraction: CGFloat) -> NSView? {
            let rect = outline.rect(ofRow: row)
            let point = outline.convert(NSPoint(x: rect.midX, y: rect.minY + rect.height * fraction), to: nil)
            return OutlineDropGuard.dropView(at: point, in: outline)
        }
        for row in [0, 2] {
            let middle = try #require(taker(row: row, fraction: 0.5))
            #expect(middle !== outline)
            #expect(middle.isDescendant(of: outline))
            #expect(taker(row: row, fraction: 0.03) === outline)
            #expect(taker(row: row, fraction: 0.97) === outline)
        }
    }

    private func sidebarList() -> some View {
        List {
            Section {
                ForEach(0 ..< 3, id: \.self) { Text("row \($0)") }
            }
        }
        .listStyle(.sidebar)
    }

    private static func outlines(in view: NSView) -> [NSOutlineView] {
        (view as? NSOutlineView).map { [$0] } ?? view.subviews.flatMap { outlines(in: $0) }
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

private struct ProbeNode: Identifiable {
    let name: String
    let tabs: [String]
    let children: [ProbeNode]
    var id: String { name }
}

/// A project row of the sidebar's shape: its tabs, then the projects inside
/// it. Only a `ForEach` with rows has a drop destination, as in the app.
private struct ProbeProjectRow: View {
    let node: ProbeNode
    let drops: DropLog
    /// The open projects. Nil: every project is open.
    var expansion: ProbeExpansion?
    /// The header has its own drop destination, as in the sidebar.
    var headerTakesDrops = false

    var body: some View {
        DisclosureGroup(isExpanded: Binding(
            get: { expansion?.open.contains(node.name) ?? true },
            set: { isOpen in
                if isOpen { expansion?.open.insert(node.name) } else { expansion?.open.remove(node.name) }
            }
        )) {
            if node.tabs.isEmpty {
                ForEach(node.tabs, id: \.self) { Text($0) }
            } else {
                ForEach(node.tabs, id: \.self) { Text($0) }
                    .dropDestination(for: MovableTab.self) { _, offset in
                        drops.entries.append("tab \(node.name) \(offset)")
                    }
            }
            if node.children.isEmpty {
                ForEach(node.children) { ProbeProjectRow(node: $0, drops: drops, expansion: expansion) }
            } else {
                ForEach(node.children) { ProbeProjectRow(node: $0, drops: drops, expansion: expansion) }
                    .dropDestination(for: MovableProject.self) { _, offset in
                        drops.entries.append("into \(node.name) \(offset)")
                        drops.afterDrop?()
                    }
            }
        } label: {
            if headerTakesDrops {
                // The full width of the row, as the sidebar's header.
                Text(node.name)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .dropDestination(for: MovableTab.self) { _, _ in true }
            } else {
                Text(node.name)
            }
        }
    }
}

@MainActor @Observable
private final class ProbeExpansion {
    var open: Set<String>
    init(open: Set<String>) {
        self.open = open
    }
}

/// Outer (O0, O1) with Inner (I0, I1) inside, then Next (N0) at the top
/// level. As in the sidebar, the tab `ForEach` takes tabs at a slot, and the
/// `ForEach` of the projects inside a project takes tabs after its last tab.
private struct ProbeNestedList: View {
    let drops: DropLog
    /// A top-level row before the projects, as the pinned rows.
    var leadingRow = false
    var onRowDrag: (OutlineDropGuard.RowDrag) -> Void = { _ in }

    var body: some View {
        List {
            if leadingRow {
                Section { Text("Pinned") }
            }
            ForEach(["Outer", "Next"], id: \.self) { name in
                DisclosureGroup(isExpanded: .constant(true)) {
                    ForEach(name == "Outer" ? ["O0", "O1"] : ["N0"], id: \.self) { Text($0) }
                        .dropDestination(for: MovableTab.self) { _, offset in
                            drops.entries.append("tab \(name) \(offset)")
                        }
                    if name == "Outer" {
                        ForEach(["Inner"], id: \.self) { _ in
                            DisclosureGroup(isExpanded: .constant(true)) {
                                ForEach(["I0", "I1"], id: \.self) { Text($0) }
                                    .dropDestination(for: MovableTab.self) { _, offset in
                                        drops.entries.append("tab Inner \(offset)")
                                    }
                            } label: { Text("Inner") }
                        }
                        .dropDestination(for: MovableTab.self) { _, _ in
                            drops.entries.append("after the tabs of Outer")
                        }
                    }
                } label: { Text(name) }
            }
        }
        .listStyle(.sidebar)
        .background {
            // Two top-level projects, no scratch rows: as the sidebar
            // counts them for the guard.
            SidebarDragFeedback(
                branches: OutlineDropGuard.Branches(topLevelCount: 2),
                isGuarded: .constant(false),
                onRowDrag: onRowDrag
            )
        }
    }
}

/// Outer (O0) with Inner (I0) inside, with Deep (D0, D1) inside Inner, then
/// Next (N0) at the top level, after a leading section. As in the sidebar
/// with the drop guard on, the `ForEach` of the projects inside a project
/// also takes tabs, after the project's last tab.
private struct ProbeDeepList: View {
    let drops: DropLog
    var onRowDrag: (OutlineDropGuard.RowDrag) -> Void = { _ in }

    var body: some View {
        List {
            Section { Text("Pinned") }
            ForEach(["Outer", "Next"], id: \.self) { name in
                DisclosureGroup(isExpanded: .constant(true)) {
                    tabs(name == "Outer" ? ["O0"] : ["N0"], of: name)
                    if name == "Outer" {
                        ForEach(["Inner"], id: \.self) { _ in
                            DisclosureGroup(isExpanded: .constant(true)) {
                                tabs(["I0"], of: "Inner")
                                ForEach(["Deep"], id: \.self) { _ in
                                    DisclosureGroup(isExpanded: .constant(true)) {
                                        tabs(["D0", "D1"], of: "Deep")
                                    } label: { Text("Deep") }
                                }
                                .dropDestination(for: MovableTab.self) { _, _ in
                                    drops.entries.append("after the tabs of Inner")
                                }
                            } label: { Text("Inner") }
                        }
                        .dropDestination(for: MovableTab.self) { _, _ in
                            drops.entries.append("after the tabs of Outer")
                        }
                    }
                } label: { Text(name) }
            }
        }
        .listStyle(.sidebar)
        .background {
            SidebarDragFeedback(
                branches: OutlineDropGuard.Branches(topLevelCount: 2),
                isGuarded: .constant(false),
                onRowDrag: onRowDrag
            )
        }
    }

    private func tabs(_ names: [String], of project: String) -> some View {
        ForEach(names, id: \.self) { Text($0) }
            .dropDestination(for: MovableTab.self) { _, offset in
                drops.entries.append("tab \(project) \(offset)")
            }
    }
}

/// The tabs of two projects that a test changes, as the CLI does.
@MainActor @Observable
private final class ProbeTabs {
    var outer: [String]
    var inner: [String]
    var drops: [String] = []
    init(outer: [String], inner: [String]) {
        self.outer = outer
        self.inner = inner
    }
}

/// Outer with its tabs, then Inner inside it with its tabs. A view, so
/// that SwiftUI follows the changes of `tabs`.
private struct ProbeTabsList: View {
    let tabs: ProbeTabs

    var body: some View {
        List {
            DisclosureGroup(isExpanded: .constant(true)) {
                ForEach(tabs.outer, id: \.self) { Text($0) }
                    .dropDestination(for: MovableTab.self) { _, offset in
                        tabs.drops.append("Outer \(offset)")
                    }
                ForEach(["Inner"], id: \.self) { _ in
                    DisclosureGroup(isExpanded: .constant(true)) {
                        ForEach(tabs.inner, id: \.self) { Text($0) }
                            .dropDestination(for: MovableTab.self) { _, offset in
                                tabs.drops.append("Inner \(offset)")
                            }
                    } label: { Text("Inner") }
                }
            } label: { Text("Outer") }
        }
        .listStyle(.sidebar)
        .background { SidebarDragFeedback(isGuarded: .constant(false)) }
    }
}

@MainActor
private final class GuardFlag {
    var value = false
}

@MainActor
private final class DragReports {
    var values: [String] = []
}

@MainActor
private final class DragLines {
    var values: [Bool] = []
}

@MainActor
private final class DragPaths {
    var values: [[Int]?] = []
}

@MainActor
private final class DropLog {
    var entries: [String] = []
    /// Runs in the drop handler, after the entry.
    var afterDrop: (() -> Void)?
}

/// A drag that the test moves by hand. AppKit reads only the location, the
/// pasteboard, the window and the operation mask from it here.
private final class FakeDrag: NSObject, NSDraggingInfo {
    var location: NSPoint
    let pasteboard: NSPasteboard
    weak var window: NSWindow?

    init(location: NSPoint, pasteboard: NSPasteboard, window: NSWindow) {
        self.location = location
        self.pasteboard = pasteboard
        self.window = window
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.move, .copy, .generic] }
    /// The number of reads of `draggingLocation`: AppKit reads it at each
    /// drag update.
    private(set) var locationReads = 0
    var draggingLocation: NSPoint {
        locationReads += 1
        return location
    }

    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    /// The outline view for a drag of one of its rows, as AppKit gives it.
    weak var source: AnyObject?
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to _: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options _: NSDraggingItemEnumerationOptions = [],
        for _: NSView?,
        classes _: [AnyClass],
        searchOptions _: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
