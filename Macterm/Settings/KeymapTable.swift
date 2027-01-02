import AppKit
import SwiftUI

/// The keybind table of Settings → Keymaps: an `NSTableView` in one row of the
/// pane's form, with a SwiftUI row in each cell (issue 1609).
///
/// The table reuses its cells. A row that scrolls into view takes a cell that
/// scrolled out, and SwiftUI changes only its values: the AppKit views in a
/// row (the pull-down, the keybind's hover area and clear badge, the help
/// areas) are made once for each cell, not at each scroll. A `LazyVStack` made
/// them again for each row that came into view, and guessed the heights of
/// the rows that it did not show yet. In the macOS VM with a Release build, a
/// scroll from the top to the end dropped 36 to 172 frames, and the height of
/// the table changed about 90 times. With this table it drops 2 to 8, and the
/// height does not change. `KeymapTableTests` holds the count of cells.
///
/// The height of each row is known before it shows: one sizing view for each
/// kind of row measures a row once for each `heightKey` and width, so the form
/// gets the whole height at once and the scroll bar does not jump.
///
/// The table builds only the rows in view and one screen around them, so the
/// pane opens fast (issue 1438). The table is not the document of a scroll
/// view, so AppKit does not limit the rows by itself: `TableView` limits the
/// prepared rect, reports no visible rect while AppKit cannot clip it, and
/// loads the rows when the form scrolls. It holds no row before it has a
/// width.
///
/// The table draws nothing of its own: no selection, no background, no grid.
/// The rows draw their separators. It never takes the keys itself.
struct KeymapTable<Item: Identifiable, Row: View>: NSViewRepresentable {
    let items: [Item]
    /// The kind of a row. Only rows of one kind share a cell, so a cell keeps
    /// the AppKit views of its kind.
    let kind: (Item) -> String
    /// For each row, a value that is equal for two rows of one kind with the
    /// same height at each width. The keys are made in the body of the view
    /// that makes the table, so a change of a value that decides a height (a
    /// refusal note) updates the table.
    let heightKeys: [AnyHashable]
    let row: (Item) -> Row

    init(
        _ items: [Item],
        kind: @escaping (Item) -> String,
        heightKey: @escaping (Item) -> AnyHashable,
        @ViewBuilder row: @escaping (Item) -> Row
    ) {
        self.items = items
        self.kind = kind
        heightKeys = items.map(heightKey)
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
        table.onWidthChange = { [weak coordinator = context.coordinator] in coordinator?.tableWidthChanged() }
        context.coordinator.table = table
        return table
    }

    func updateNSView(_ table: TableView, context: Context) {
        context.coordinator.update(to: self, transaction: context.transaction)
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
        /// The heights for each width, in whole points: SwiftUI asks the
        /// total at more than one width, and the table's rows use the width of
        /// the table.
        private var heights: [Int: [AnyHashable: CGFloat]] = [:]
        /// The width of the rows that the table holds. The table holds no row
        /// until it has a width: a row with no width has no height, and a
        /// load of rows of 1 pt makes a cell for each row.
        private var rowWidth: CGFloat = 0

        init(_ parent: KeymapTable) {
            self.parent = parent
        }

        /// A row that stays can change its height too: a fold or a search
        /// makes another row the first or the last, and a note comes or goes.
        /// So each update measures all rows again, from the cache.
        func update(to parent: KeymapTable, transaction: Transaction) {
            let old = self.parent.items.map(\.id)
            self.parent = parent
            guard let table, rowWidth > 0 else { return }
            let new = parent.items.map(\.id)
            if old != new {
                let animated = transaction.animation != nil && !transaction.disablesAnimations
                apply(new.difference(from: old), to: table, animated: animated)
            }
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< new.count))
            withTransaction(transaction) { refreshShownRows(of: table) }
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
            case let .insert(offset, _, _),
                 let .remove(offset, _, _): offset
            }
        }

        /// The rows that the table holds read the values of this update: a new
        /// keybind, a flag, a recording, a fold. This includes the rows that
        /// an insert or a remove moves while it animates.
        private func refreshShownRows(of table: NSTableView) {
            table.enumerateAvailableRowViews { rowView, index in
                guard parent.items.indices.contains(index), let cell = rowView.view(atColumn: 0) as? Cell else { return }
                cell.host.rootView = body(of: parent.items[index])
            }
        }

        func totalHeight(width: CGFloat) -> CGFloat {
            parent.items.indices.reduce(0) { $0 + height(ofRow: $1, at: width) }
        }

        /// SwiftUI gives the table its width: the first width loads the rows,
        /// and a later one measures them again.
        func tableWidthChanged() {
            guard let table else { return }
            let width = table.frame.width
            guard abs(width - rowWidth) > 0.5 else { return }
            let hadRows = rowWidth > 0
            rowWidth = width
            if hadRows {
                table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0 ..< parent.items.count))
            } else {
                table.reloadData()
            }
        }

        private func height(ofRow index: Int, at width: CGFloat) -> CGFloat {
            guard width > 0 else { return 1 }
            let item = parent.items[index]
            let column = Int(width.rounded())
            let key = parent.heightKeys[index]
            if let height = heights[column]?[key] { return height }
            if heights[column] == nil, heights.count >= 8 { heights = [:] }
            let kind = parent.kind(item)
            let sizer = sizers[kind] ?? NSHostingController(rootView: body(of: item, measures: true))
            sizers[kind] = sizer
            sizer.rootView = body(of: item, measures: true)
            let height = ceil(sizer.sizeThatFits(in: CGSize(width: width, height: Self.tallestRow)).height)
            heights[column, default: [:]][key] = height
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
            rowWidth > 0 ? parent.items.count : 0
        }

        func tableView(_: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard parent.items.indices.contains(row) else { return 1 }
            return max(1, height(ofRow: row, at: rowWidth))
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
        var onWidthChange: (() -> Void)?

        override var acceptsFirstResponder: Bool {
            false
        }

        private var isSettingFrame = false

        /// The one column takes the width of the frame first. With no scroll
        /// view, the table sizes itself to its columns, so a column of another
        /// width sets the frame again from inside the table's own update.
        override func setFrameSize(_ newSize: NSSize) {
            guard !isSettingFrame else { return super.setFrameSize(newSize) }
            isSettingFrame = true
            defer { isSettingFrame = false }
            let changed = newSize.width != frame.width
            if let column = tableColumns.first, column.width != newSize.width { column.width = newSize.width }
            super.setFrameSize(newSize)
            if changed { onWidthChange?() }
        }

        /// The table is a row of the form, not the document of a scroll view,
        /// so AppKit prepares its whole height and makes a cell for each row.
        /// The table prepares the rows in view and one screen around them.
        override func prepareContent(in rect: NSRect) {
            super.prepareContent(in: rect.intersection(shownArea))
        }

        /// While SwiftUI sets the frame, AppKit can report an infinite visible
        /// rect, and the table then loads each row. A rect that AppKit cannot
        /// clip shows no row: the rows load at the next layout or scroll.
        override var visibleRect: NSRect {
            let rect = super.visibleRect
            guard window != nil, rect.width.isFinite, rect.height.isFinite, rect.width < 1e6, rect.height < 1e6 else {
                return .zero
            }
            return rect.intersection(bounds)
        }

        private var shownArea: NSRect {
            let visible = visibleRect
            guard !visible.isEmpty else { return .zero }
            return visible.insetBy(dx: 0, dy: -visible.height)
        }

        /// The form's scroll moves the table: the rows that come into view
        /// load.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
            guard window != nil, let clip = enclosingScrollView?.contentView else { return }
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(formScrolled), name: NSView.boundsDidChangeNotification, object: clip
            )
        }

        @objc
        private func formScrolled() {
            prepareContent(in: shownArea)
        }
    }
}
