import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The cost of a row of the Keymaps table, and its heights (issue 1609). A
/// scroll from the top to the end and back reuses the cells, so the table
/// makes the AppKit views of a row for about one screen of rows, not for each
/// row that comes into view. Each row in view has its cell. The height of each
/// row is the height of its content, also after a change that keeps the rows
/// or moves them, and a scroll does not change the height of the table. The
/// table runs in a grouped form in a window that is not shown, because the
/// rows that the table makes and their heights are facts of the laid-out view.
@MainActor
@Suite(.serialized)
struct KeymapTableTests {
    struct Item: Identifiable, Hashable {
        let id: Int
        var lines = 1
    }

    @MainActor @Observable
    final class Model {
        var items: [Item]

        init(count: Int) {
            items = (0 ..< count).map { Item(id: $0) }
        }
    }

    private typealias Table = KeymapTable<Item, AnyView>

    private struct Content: View {
        let model: Model

        var body: some View {
            let last = model.items.last?.id
            Form {
                Section {
                    Text(verbatim: "Above the table")
                    Table(model.items, kind: { _ in "keybind" }, heightKey: { [$0.lines, $0.id == last ? 1 : 0] }, row: { item in
                        // The parts of a real Keymaps row that make AppKit views:
                        // the keybind button with its hover area, clear badge and
                        // help areas. The last row has no space under it.
                        AnyView(VStack(spacing: 0) {
                            HStack {
                                Text(verbatim: (0 ..< item.lines).map { "Action \(item.id), line \($0)" }.joined(separator: "\n"))
                                Spacer(minLength: 0)
                                KeybindButton(
                                    shortcut: "cmd+shift+k", isCapturing: false, isUnmapped: false,
                                    onRecord: {}, onClear: {}
                                )
                                .frame(width: 140)
                            }
                            .padding(.top, 10)
                            .padding(.bottom, item.id == last ? 0 : 10)
                            if item.id != last { Divider() }
                        })
                    })
                }
            }
            .formStyle(.grouped)
        }
    }

    @MainActor
    private struct Harness {
        let model: Model
        let window: NSWindow
        let scrollView: NSScrollView
        let table: Table.TableView

        init(count: Int) async throws {
            model = Model(count: count)
            window = NSWindow(
                contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: CGSize(width: 600, height: 500)),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: Content(model: model))
            window.alphaValue = 0
            window.orderFrontRegardless()
            try await Task.sleep(for: .milliseconds(300))
            window.contentView?.layoutSubtreeIfNeeded()
            let content = try #require(window.contentView)
            table = try #require(Self.find(Table.TableView.self, in: content))
            scrollView = try #require(table.enclosingScrollView)
        }

        private static func find<View: NSView>(_: View.Type, in view: NSView) -> View? {
            if let view = view as? View { return view }
            return view.subviews.lazy.compactMap { find(View.self, in: $0) }.first
        }

        var coordinator: Table.Coordinator? {
            table.delegate as? Table.Coordinator
        }

        /// Scrolls the form to `y` and lets the table load the rows in view.
        func scroll(to y: CGFloat) {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        func settle() async throws {
            try await Task.sleep(for: .milliseconds(300))
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        var documentHeight: CGFloat {
            scrollView.documentView?.frame.height ?? 0
        }

        /// The rows in view that have no cell.
        var rowsInViewWithNoCell: [Int] {
            let rows = table.rows(in: table.visibleRect)
            return (rows.lowerBound ..< rows.upperBound).filter {
                table.view(atColumn: 0, row: $0, makeIfNecessary: false) == nil
            }
        }

        /// The rows in view whose height is not the height of their content.
        var rowsInViewWithWrongHeight: [Int] {
            let rows = table.rows(in: table.visibleRect)
            return (rows.lowerBound ..< rows.upperBound).filter { row in
                guard let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? Table.Cell else { return true }
                // The cell's own content, measured apart from the table's cache.
                let probe = NSHostingController(rootView: Table.CellBody(measures: true, content: cell.host.rootView.content))
                let height = probe.sizeThatFits(in: CGSize(width: table.bounds.width, height: 10000)).height
                return abs(ceil(height) - table.rect(ofRow: row).height) > 1
            }
        }

        var sumOfRows: CGFloat {
            (0 ..< table.numberOfRows).reduce(0) { $0 + table.rect(ofRow: $1).height }
        }

        func close() {
            window.orderOut(nil)
            window.close()
        }
    }

    @Test
    func a_scroll_reuses_the_cells_and_keeps_the_height() async throws {
        let harness = try await Harness(count: 150)
        defer { harness.close() }
        let coordinator = try #require(harness.coordinator)
        let height = harness.documentHeight
        let rowHeight = harness.table.rect(ofRow: 0).height
        try #require(rowHeight > 0)
        // The whole table has its height before a scroll.
        #expect(abs(harness.table.frame.height - harness.sumOfRows) < 1)

        let shown = Int((harness.scrollView.contentView.bounds.height / rowHeight).rounded(.up))
        let end = max(0, height - harness.scrollView.contentView.bounds.height)
        var y: CGFloat = 0
        while y < end {
            harness.scroll(to: y)
            #expect(harness.documentHeight == height)
            #expect(harness.rowsInViewWithNoCell.isEmpty, "at \(y)")
            y += rowHeight / 3
        }
        while y > 0 {
            y = max(0, y - rowHeight / 3)
            harness.scroll(to: y)
            #expect(harness.documentHeight == height)
            #expect(harness.rowsInViewWithNoCell.isEmpty, "at \(y)")
        }

        // About one screen of rows, with room for the rows that AppKit keeps
        // ready above and below the view. A layout that makes a row for each
        // row that comes into view makes all 150.
        #expect(coordinator.cellsMade > 0)
        #expect(coordinator.cellsMade <= 2 * shown + 8, "made \(coordinator.cellsMade) cells for \(shown) rows in view")
    }

    /// A note makes a row taller with the same rows, and a fold or a search
    /// makes another row the last one.
    @Test
    func each_row_has_the_height_of_its_content_after_a_change() async throws {
        let harness = try await Harness(count: 8)
        defer { harness.close() }
        #expect(harness.rowsInViewWithWrongHeight.isEmpty)

        harness.model.items[2].lines = 3
        try await harness.settle()
        #expect(harness.rowsInViewWithWrongHeight.isEmpty)
        #expect(abs(harness.table.frame.height - harness.sumOfRows) < 1)

        harness.model.items.removeLast(2)
        harness.model.items[1].lines = 2
        try await harness.settle()
        #expect(harness.table.numberOfRows == 6)
        #expect(harness.rowsInViewWithWrongHeight.isEmpty)
        #expect(abs(harness.table.frame.height - harness.sumOfRows) < 1)
    }
}
