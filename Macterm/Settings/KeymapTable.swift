import AppKit
import SwiftUI

/// The keybind table of Settings → Keymaps: an `NSTableView` in one row of the
/// pane's form, with a SwiftUI row in each cell (issue 1609).
///
/// The table reuses its cells. A row that scrolls into view takes a cell that
/// scrolled out, and SwiftUI changes only its values: the AppKit views in a
/// row (the pull-down, the keybind's hover area and clear badge, the help
/// areas) are made once for each cell, not at each scroll. A `LazyVStack` made
/// them again for each row that came into view, and made the heights of the
/// rows that it did not show yet up. In the macOS VM with a Release build, a
/// scroll from the top to the end and back dropped 30 to 110 frames, with
/// blocks of 25 to 55 ms on the main thread, and the height of the table
/// changed about 90 times. The Appearance pane dropped none.
///
/// The height of each row is known before it shows: one sizing view for each
/// kind of row measures a row once for each `heightKey`, so the form gets the
/// whole height at once and the scroll bar does not jump. The table builds
/// only the rows in view, as the stack did, so the pane opens as fast
/// (issue 1438).
///
/// The table draws nothing of its own: no selection, no background, no grid.
/// The rows draw their separators. It never takes the keys, so Tab goes to the
/// controls in the rows as in a form.
struct KeymapTable<Item: Identifiable, Row: View>: NSViewRepresentable {
    let items: [Item]
    /// The kind of a row. Only rows of one kind share a cell, so a cell keeps
    /// the AppKit views of its kind.
    let kind: (Item) -> String
    /// Equal for two rows of one kind with the same height at each width.
    let heightKey: (Item) -> AnyHashable
    let row: (Item) -> Row

    init(
        _ items: [Item],
        kind: @escaping (Item) -> String,
        heightKey: @escaping (Item) -> AnyHashable,
        @ViewBuilder row: @escaping (Item) -> Row
    ) {
        self.items = items
        self.kind = kind
        self.heightKey = heightKey
        self.row = row
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> TableView {
        let table = TableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.gridStyleMask = []
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.focusRingType = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        context.coordinator.table = table
        return table
    }

    func updateNSView(_ table: TableView, context: Context) {
        context.coordinator.update(to: self, animated: context.transaction.animation != nil && !context.transaction.disablesAnimations)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: TableView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: context.coordinator.totalHeight(width: width))
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: KeymapTable
        weak var table: TableView?
        /// The cells that the table made, for `KeymapTableTests`: the count
        /// stays near the rows of one screen, whatever the scroll.
        private(set) var cellsMade = 0
        private var sizers: [String: NSHostingController<CellBody>] = [:]
        private var heights: [AnyHashable: CGFloat] = [:]
        private var measuredWidth: CGFloat = 0

        init(_ parent: KeymapTable) {
            self.parent = parent
        }

        func update(to parent: KeymapTable, animated: Bool) {
            let old = self.parent.items.map(\.id)
            self.parent = parent
            guard let table else { return }
            let new = parent.items.map(\.id)
            if old == new {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< new.count))
            } else {
                apply(new.difference(from: old), to: table, animated: animated)
            }
            refreshShownRows(of: table)
        }

        /// A fold, an open and each change of the search move rows: the table
        /// removes and inserts them, with AppKit's slide while SwiftUI animates.
        private func apply(_ difference: CollectionDifference<Item.ID>, to table: NSTableView, animated: Bool) {
            let removals = IndexSet(difference.removals.map(Self.offset))
            let insertions = IndexSet(difference.insertions.map(Self.offset))
            table.beginUpdates()
            table.removeRows(at: removals, withAnimation: animated ? .slideUp : [])
            table.insertRows(at: insertions, withAnimation: animated ? .slideDown : [])
            table.endUpdates()
        }

        private static func offset(_ change: CollectionDifference<Item.ID>.Change) -> Int {
            switch change {
            case let .insert(offset, _, _), let .remove(offset, _, _): offset
            }
        }

        /// The rows in view read the values of this update: a new keybind, a
        /// flag, a recording.
        private func refreshShownRows(of table: NSTableView) {
            let shown = table.rows(in: table.visibleRect)
            guard shown.length > 0 else { return }
            for index in shown.location ..< min(NSMaxRange(shown), parent.items.count) {
                guard let cell = table.view(atColumn: 0, row: index, makeIfNecessary: false) as? Cell else { continue }
                cell.host.rootView = body(of: parent.items[index])
            }
        }

        func totalHeight(width: CGFloat) -> CGFloat {
            noteWidth(width)
            return parent.items.reduce(0) { $0 + height(of: $1) }
        }

        private func noteWidth(_ width: CGFloat) {
            guard abs(width - measuredWidth) > 0.5 else { return }
            measuredWidth = width
            heights = [:]
            table?.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< parent.items.count))
        }

        private func height(of item: Item) -> CGFloat {
            let width = measuredWidth > 0 ? measuredWidth : table?.bounds.width ?? 0
            // Before the form gives a width, a row has no height to measure.
            guard width > 0 else { return 1 }
            let key = parent.heightKey(item)
            if let height = heights[key] { return height }
            let kind = parent.kind(item)
            let sizer = sizers[kind] ?? NSHostingController(rootView: body(of: item, measures: true))
            sizers[kind] = sizer
            sizer.rootView = body(of: item, measures: true)
            let height = ceil(sizer.sizeThatFits(in: CGSize(width: width, height: Self.tallestRow)).height)
            heights[key] = height
            return height
        }

        private func body(of item: Item, measures: Bool = false) -> CellBody {
            let row = parent.row
            return CellBody(measures: measures) { row(item) }
        }

        /// A finite height for the measure: AppKit refuses a view of an
        /// infinite height.
        private static var tallestRow: CGFloat {
            10000
        }

        func numberOfRows(in _: NSTableView) -> Int {
            parent.items.count
        }

        func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard parent.items.indices.contains(row) else { return 1 }
            return max(1, height(of: parent.items[row]))
        }

        func tableView(_ table: NSTableView, viewFor _: NSTableColumn?, row: Int) -> NSView? {
            let item = parent.items[row]
            let identifier = NSUserInterfaceItemIdentifier(parent.kind(item))
            if let cell = table.makeView(withIdentifier: identifier, owner: nil) as? Cell {
                cell.host.rootView = body(of: item)
                return cell
            }
            cellsMade += 1
            let cell = Cell(host: NSHostingView(rootView: body(of: item)))
            cell.identifier = identifier
            return cell
        }

        func tableView(_: NSTableView, shouldSelectRow _: Int) -> Bool {
            false
        }
    }

    /// The content of a cell. The row is made in this body, so each cell
    /// follows the values that its row reads (a recording, a refusal), as a
    /// row of a SwiftUI stack does.
    struct CellBody: View {
        /// True in the sizing view: the row takes its own height, not the
        /// height that the measure offers.
        var measures = false
        let content: () -> Row

        var body: some View {
            content().fixedSize(horizontal: false, vertical: measures)
        }
    }

    /// One cell: a hosting view that fills it. The table gives the cell the
    /// height of its row, so the hosting view adds no size constraints of its
    /// own and follows the cell by its autoresizing mask.
    final class Cell: NSTableCellView {
        let host: NSHostingView<CellBody>

        init(host: NSHostingView<CellBody>) {
            self.host = host
            super.init(frame: .zero)
            host.sizingOptions = []
            host.autoresizingMask = [.width, .height]
            host.frame = bounds
            addSubview(host)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not supported")
        }
    }

    /// The table never takes the keys: Tab goes to the controls in its rows.
    final class TableView: NSTableView {
        override var acceptsFirstResponder: Bool {
            false
        }
    }
}
