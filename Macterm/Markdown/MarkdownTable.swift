import AppKit

/// A table that gives each column at least the width of its longest word
/// (issue 1239). AppKit shares the width by the percentages of the cells and
/// does not use `NSTextBlock.Dimension.minimumWidth`, so in a narrow pane it
/// broke words into one letter per line.
///
/// A table whose words do not fit is wider than the text column, and scrolls to
/// the side in it (`MarkdownTableScroller`). The page does not.
final class MarkdownTable: NSTextTable {
    /// The part of the width that each column wants (`MarkdownTableGrid.columnShares`).
    private var shares: [CGFloat] = []
    /// The smallest width of each column, with its padding (`measure`).
    private(set) var minimums: [CGFloat] = []
    private var rows = 0
    /// The columns for one width of the text, because each layout of a cell
    /// asks for them.
    private var columns: (room: CGFloat, edges: [CGFloat])?

    /// The place of the table in the text container, as wide as its room. A
    /// layout of a cell sets it.
    private(set) var area: (x: CGFloat, width: CGFloat) = (0, 0)
    /// How far the user scrolled the table to the side. A wide pane shows the
    /// whole table and does not change it, so a narrow pane has it again.
    var scroll: CGFloat = 0

    /// How far the table goes over its room.
    var overflow: CGFloat {
        guard let end = columns?.edges.last, end > area.width + 0.5 else { return 0 }
        return end - area.width
    }

    /// How far the table is moved to the left now.
    var offset: CGFloat { min(max(scroll, 0), overflow) }

    convenience init(shares: [CGFloat]) {
        self.init()
        self.shares = shares
        minimums = shares.map { _ in 0 }
        numberOfColumns = shares.count
        hidesEmptyCells = false
    }

    private var indent: CGFloat { width(for: .margin, edge: .minX) }

    var minimumWidth: CGFloat { indent + minimums.reduce(0, +) }

    /// The width of each column. The columns share `room` by `shares`, and a
    /// column that would be too narrow for its words gets its smallest width.
    /// When the words do not fit, the table scrolls, and each column also keeps
    /// its share, so that a long path does not make a tall row.
    static func widths(room: CGFloat, shares: [CGFloat], minimums: [CGFloat]) -> [CGFloat] {
        if minimums.reduce(0, +) > room + 0.5 {
            let total = shares.reduce(0, +)
            return zip(shares, minimums).map { max($1, room * $0 / total) }
        }
        var widths = minimums
        var open = Array(shares.indices)
        var room = room
        while !open.isEmpty {
            let total = open.reduce(0) { $0 + shares[$1] }
            let narrow = open.filter { room * shares[$0] / total < minimums[$0] }
            guard !narrow.isEmpty else {
                for index in open {
                    widths[index] = room * shares[index] / total
                }
                break
            }
            room -= narrow.reduce(0) { $0 + minimums[$1] }
            open.removeAll { narrow.contains($0) }
        }
        return widths
    }

    // MARK: Layout

    /// The left edge and the width of a cell. AppKit places the rows.
    private func place(of cell: NSTextTableBlock, in rect: NSRect) -> (x: CGFloat, width: CGFloat) {
        let room = rect.width - indent
        if columns?.room != room {
            let widths = Self.widths(room: room, shares: shares, minimums: minimums)
            // Edges on whole points, so that the lines of the cells meet, also
            // after the table moves.
            var end: CGFloat = 0
            columns = (room, [0] + widths.map { width in
                end += width
                return end.rounded()
            })
        }
        area = (rect.minX + indent, room)
        guard let edges = columns?.edges else { return (rect.minX, rect.width) }
        let start = edges[cell.startingColumn]
        return (rect.minX + indent + start, edges[cell.startingColumn + cell.columnSpan] - start)
    }

    override func rect(
        for cell: NSTextTableBlock,
        layoutAt point: NSPoint,
        in rect: NSRect,
        textContainer: NSTextContainer,
        characterRange: NSRange
    ) -> NSRect {
        let room = MarkdownTextContainer.room(for: cell, in: rect, of: textContainer, at: characterRange.location)
        var content = super.rect(for: cell, layoutAt: point, in: room, textContainer: textContainer, characterRange: characterRange)
        let place = place(of: cell, in: room)
        content.origin.x = place.x + cell.width(for: .padding, edge: .minX)
        content.size.width = place.width - cell.sidePadding
        return content
    }

    override func boundsRect(
        for cell: NSTextTableBlock,
        contentRect: NSRect,
        in rect: NSRect,
        textContainer: NSTextContainer,
        characterRange: NSRange
    ) -> NSRect {
        let room = MarkdownTextContainer.room(for: cell, in: rect, of: textContainer, at: characterRange.location)
        var bounds = super.boundsRect(
            for: cell, contentRect: contentRect, in: room, textContainer: textContainer, characterRange: characterRange
        )
        (bounds.origin.x, bounds.size.width) = place(of: cell, in: room)
        if overflow > 0,
           cell.startingRow + cell.rowSpan == rows { bounds.size.height += MainActor.assumeIsolated { MarkdownTableScroller.room } }
        return bounds
    }

    /// The lines between the rows end at the edges of the room.
    override func drawBackground(
        for block: NSTextTableBlock,
        withFrame frame: NSRect,
        in view: NSView,
        characterRange: NSRange,
        layoutManager: NSLayoutManager
    ) {
        let draw = {
            super.drawBackground(for: block, withFrame: frame, in: view, characterRange: characterRange, layoutManager: layoutManager)
        }
        guard let layoutManager = layoutManager as? MarkdownLayoutManager else { return draw() }
        layoutManager.clip(block, at: characterRange.location, draw)
    }

    /// The table around a character that scrolls: a table in a cell moves with
    /// the table around it.
    static func outermost(in style: Any?) -> MarkdownTable? {
        (style as? NSParagraphStyle)?.textBlocks.lazy.compactMap { ($0 as? NSTextTableBlock)?.table as? MarkdownTable }.first
    }

    // MARK: The smallest width

    struct Measurement {
        /// The tables that are in no other table, with their text.
        var tables: [(table: MarkdownTable, range: NSRange)] = []
        /// The smallest width of the widest table, with the blocks around it.
        var widest: CGFloat = 0
        /// A column of a table has a new smallest width.
        var changed = false
    }

    /// Finds the smallest width of the columns of each table in the text. A
    /// word longer than `limit` can break, because no pane shows it on one line.
    static func measure(_ text: NSAttributedString, limit: CGFloat) -> Measurement {
        var result = Measurement()
        var tables: [MarkdownTable] = []
        var cells: [ObjectIdentifier: [(cell: NSTextTableBlock, width: CGFloat)]] = [:]
        // The blocks around each table, the outer one first.
        var parents: [ObjectIdentifier: ArraySlice<NSTextBlock>] = [:]

        /// Gives the width of a content to the cell around it. With no cell
        /// around it, the content is a table on the page.
        func add(_ width: CGFloat, in blocks: ArraySlice<NSTextBlock>) {
            var width = width
            for (index, block) in zip(blocks.indices, blocks).reversed() {
                width += block.sidePadding
                guard let cell = block as? NSTextTableBlock, let table = cell.table as? MarkdownTable else { continue }
                if parents[ObjectIdentifier(table)] == nil {
                    tables.append(table)
                    parents[ObjectIdentifier(table)] = blocks[..<index]
                }
                cells[ObjectIdentifier(table), default: []].append((cell, width))
                return
            }
            result.widest = max(result.widest, width)
        }

        let string = text.string as NSString
        let words = MarkdownWords(text.string)
        text.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let style = value as? NSParagraphStyle, let table = outermost(in: style) else { return }
            if let last = result.tables.last, last.table === table {
                result.tables[result.tables.count - 1].range = NSUnionRange(last.range, range)
            } else {
                result.tables.append((table, range))
            }
            string.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, paragraph, _, _ in
                let width = min(words.longest(in: paragraph, of: text), limit)
                add(style.headIndent + width, in: style.textBlocks[...])
            }
        }
        // A table in a cell comes after the table around it, or was found
        // first when it starts the cell. The deepest table goes first.
        for table in tables.sorted(by: { parents[ObjectIdentifier($0)]?.count ?? 0 > parents[ObjectIdentifier($1)]?.count ?? 0 }) {
            let old = table.minimums
            table.setMinimums(cells[ObjectIdentifier(table)] ?? [])
            if table.minimums != old { result.changed = true }
            add(table.minimumWidth, in: parents[ObjectIdentifier(table)] ?? [])
        }
        return result
    }

    private func setMinimums(_ cells: [(cell: NSTextTableBlock, width: CGFloat)]) {
        rows = cells.map { $0.cell.startingRow + $0.cell.rowSpan }.max() ?? 0
        let old = minimums
        // A section that opens in other text measures this table again, with
        // the same result. Its columns stay, because it gets no new layout.
        defer { if minimums != old { columns = nil } }
        minimums = shares.map { _ in 0 }
        for (cell, width) in cells where cell.columnSpan == 1 {
            minimums[cell.startingColumn] = max(minimums[cell.startingColumn], width)
        }
        // A cell over more than one column widens them only when they are too
        // narrow together.
        for (cell, width) in cells where cell.columnSpan > 1 {
            let span = cell.startingColumn ..< cell.startingColumn + cell.columnSpan
            let missing = width - minimums[span].reduce(0, +)
            guard missing > 0 else { continue }
            for index in span {
                minimums[index] += missing / CGFloat(cell.columnSpan)
            }
        }
    }
}

private extension NSTextBlock {
    /// The space at the two sides of the content. The margin of a table cell
    /// is on its table.
    var sidePadding: CGFloat {
        [NSRectEdge.minX, .maxX].reduce(0) { $0 + width(for: .padding, edge: $1) + width(for: .margin, edge: $1) }
    }
}

/// The widths of the words in a text. A word ends where a line can break: at a
/// space, after a slash or a hyphen, and between the letters of Korean,
/// Chinese and Japanese.
private struct MarkdownWords {
    /// A text that breaks between its letters still shows some letters on a
    /// line.
    private static let shortestLine: CGFloat = 4

    private let tokenizer: CFStringTokenizer?

    init(_ text: String) {
        let text = text as CFString
        let all = CFRange(location: 0, length: CFStringGetLength(text))
        tokenizer = CFStringTokenizerCreate(nil, text, all, kCFStringTokenizerUnitLineBreak, nil)
    }

    /// The width of the longest word of a paragraph.
    func longest(in range: NSRange, of text: NSAttributedString) -> CGFloat {
        guard range.length > 0, let tokenizer else { return 0 }
        let line = CTLineCreateWithAttributedString(text.attributedSubstring(from: range))
        let string = text.string as NSString
        let size = (text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)?.pointSize ?? NSFont.systemFontSize
        // In a line with two directions, the letters of a word are not
        // between its two offsets.
        let isMixed = (CTLineGetGlyphRuns(line) as? [CTRun] ?? []).contains { CTRunGetStatus($0).contains(.rightToLeft) }
        func width(from start: Int, to end: Int) -> CGFloat {
            if isMixed {
                let word = text.attributedSubstring(from: NSRange(location: start, length: end - start))
                return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(word), nil, nil, nil)
            }
            return CTLineGetOffsetForStringIndex(line, end - range.location, nil)
                - CTLineGetOffsetForStringIndex(line, start - range.location, nil)
        }
        func isLetter(_ index: Int) -> Bool {
            Unicode.Scalar(string.character(at: index))?.properties.isAlphabetic == true
        }
        var longest: CGFloat = 0
        var breaksInWords = false
        var start = range.location
        while start < NSMaxRange(range) {
            CFStringTokenizerGoToTokenAtIndex(tokenizer, start)
            let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            let next = token.location == kCFNotFound ? NSMaxRange(range) : min(token.location + token.length, NSMaxRange(range))
            // The space after a word can go over the edge.
            var end = next
            while end > start, let space = Unicode.Scalar(string.character(at: end - 1)), space.properties.isWhitespace, space != "\u{A0}" {
                end -= 1
            }
            longest = max(longest, width(from: start, to: end))
            if next < NSMaxRange(range), isLetter(next - 1), isLetter(next) { breaksInWords = true }
            start = max(next, start + 1)
        }
        if breaksInWords { longest = max(longest, min(CTLineGetTypographicBounds(line, nil, nil, nil), size * Self.shortestLine)) }
        return longest.rounded(.up) + 1
    }
}

/// The room of the text. It is as wide as the text column, or has room for the
/// widest table (`MarkdownTable`): AppKit makes no layout of a cell that starts
/// outside its container. Only a table uses the room after the column: the other
/// text still wraps at the edge of the column.
final class MarkdownTextContainer: NSTextContainer {
    /// A pane that slides in has less room than this for a moment. With no
    /// room, AppKit makes no lines, and the text has no height.
    private static let smallestRoom: CGFloat = 20

    private(set) var columnWidth: CGFloat = 0

    /// `table` is the smallest width of the widest table.
    func setWidth(column: CGFloat, table: CGFloat) {
        let column = max(column, Self.smallestRoom)
        // Each column has at least its share of the text column too.
        let width = table > column ? column + table : column
        guard column != columnWidth || size.width != width else { return }
        columnWidth = column
        // A new size makes a new layout. The size stays the same when only the
        // column changes, and the text wraps again then too.
        if size.width == width {
            layoutManager?.textContainerChangedGeometry(self)
        } else {
            size.width = width
        }
    }

    /// AppKit answers false for a class with its own `lineFragmentRect`, and
    /// then lays out all the text above the screen too
    /// (`allowsNonContiguousLayout`).
    override var isSimpleRectangularTextContainer: Bool { true }

    override func lineFragmentRect(
        forProposedRect rect: NSRect,
        at index: Int,
        writingDirection: NSWritingDirection,
        remaining: UnsafeMutablePointer<NSRect>?
    ) -> NSRect {
        var rect = rect
        // A block already has its width.
        if Self.blocks(at: index, of: self).isEmpty { rect.size.width = min(rect.width, max(columnWidth - rect.minX, Self.smallestRoom)) }
        return super.lineFragmentRect(forProposedRect: rect, at: index, writingDirection: writingDirection, remaining: remaining)
    }

    /// The room of a block. AppKit gives a block on the page the width of the
    /// container, and a block in another block the width of that block.
    static func room(for block: NSTextBlock, in rect: NSRect, of container: NSTextContainer, at index: Int) -> NSRect {
        guard let container = container as? MarkdownTextContainer, blocks(at: index, of: container).first === block else { return rect }
        var rect = rect
        rect.size.width = min(rect.width, max(container.columnWidth - rect.minX, smallestRoom))
        return rect
    }

    private static func blocks(at index: Int, of container: NSTextContainer) -> [NSTextBlock] {
        guard let text = container.layoutManager?.textStorage, index < text.length else { return [] }
        return (text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks ?? []
    }
}
