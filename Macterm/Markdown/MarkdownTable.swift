import AppKit

/// A table that gives each column at least the width of its longest word, and
/// of each short value, such as "33 kg" (issue 1239). AppKit shares the width by the percentages of the cells and
/// does not use `NSTextBlock.Dimension.minimumWidth`, so in a narrow pane it
/// broke words into one letter per line.
///
/// A table whose columns do not fit is wider than the text column, and scrolls to
/// the side in it (`MarkdownTableScroller`). The page does not.
final class MarkdownTable: NSTextTable {
    /// The part of the width that each column wants (`MarkdownTableGrid.columnShares`).
    private var shares: [CGFloat] = []
    /// The smallest width of each column, with its padding (`measure`).
    private(set) var minimums: [CGFloat] = []
    /// The width up to which each column keeps a part of its share.
    private var kept: [CGFloat] = []
    /// The smallest room that the whole table fits in (`fittingRoom`).
    private var fitting: CGFloat = 0
    /// The cells of the last row. A cell keeps its table, so they are weak.
    private let lastRow = NSHashTable<NSTextTableBlock>.weakObjects()
    /// The most rows that one cell goes over.
    private(set) var longestSpan = 1
    /// The space for the scroll bar that the last row has now.
    private var barSpace: CGFloat?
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
        kept = minimums
        numberOfColumns = shares.count
        hidesEmptyCells = false
    }

    private var indent: CGFloat { width(for: .margin, edge: .minX) }

    /// The columns of an image or a video, and the space at its two sides.
    private struct MediaPlace: Hashable {
        let column: Int
        let span: Int
        let padding: CGFloat
    }

    /// The full width of the widest image or video in each place (`measure`).
    private var media: [MediaPlace: CGFloat] = [:]

    /// The images and videos of a table have one width limit, so that two equal
    /// screenshots have one size when the text beside them gives their columns
    /// different widths (UI review 1416). It is the smallest room of a column
    /// that is too narrow for its own image. A column of icons is no limit, also
    /// when the whole points of its edges cut a part of a point. Each column has
    /// `MarkdownMediaCell.tableWidth` (times the text scale) for a larger image,
    /// so the limit is not smaller.
    var mediaLimit: CGFloat {
        guard let edges = columns?.edges else { return .greatestFiniteMagnitude }
        return media.reduce(.greatestFiniteMagnitude) { limit, media in
            let room = edges[media.key.column + media.key.span] - edges[media.key.column] - media.key.padding
            return media.value > room + 1 ? min(limit, room) : limit
        }
    }

    /// The smallest width of the whole table.
    var minimumWidth: CGFloat { indent + fitting }

    /// The part of its share that a column keeps when other columns need more
    /// than theirs, so that a long path does not make a tall row.
    private static let keptShare: CGFloat = 0.75

    /// The smallest widths of the columns in `room`: each column also keeps a
    /// part of its share, up to its `kept` width.
    private static func smallest(in room: CGFloat, shares: [CGFloat], minimums: [CGFloat], kept: [CGFloat]) -> [CGFloat] {
        let total = shares.reduce(0, +)
        return shares.indices.map { max(minimums[$0], min(keptShare * room * shares[$0] / total, kept[$0])) }
    }

    /// The smallest room for `smallest`. In less room, the table scrolls.
    static func fittingRoom(shares: [CGFloat], minimums: [CGFloat], kept: [CGFloat]) -> CGFloat {
        var room = minimums.reduce(0, +)
        // For each point of more room, the columns need at most `keptShare`
        // of a point more, so this ends.
        while true {
            let next = smallest(in: room, shares: shares, minimums: minimums, kept: kept).reduce(0, +)
            guard next > room + 0.1 else { return next }
            room = next
        }
    }

    /// The width of each column. The columns share `room` by `shares`, and a
    /// column that would be too narrow gets its smallest width. When these do
    /// not fit, the table scrolls.
    ///
    /// No column gets narrower when the room gets larger, also where the table
    /// stops to scroll. A row of text is thus never higher in a wider pane (UI
    /// review 1466). A picture still grows with its column.
    static func widths(room: CGFloat, shares: [CGFloat], minimums: [CGFloat], kept: [CGFloat]) -> [CGFloat] {
        let minimums = smallest(in: room, shares: shares, minimums: minimums, kept: kept)
        if minimums.reduce(0, +) > room + 0.5 { return minimums }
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
            let widths = Self.widths(room: room, shares: shares, minimums: minimums, kept: kept)
            // Edges on whole points, so that the lines of the cells meet, also
            // after the table moves.
            var end: CGFloat = 0
            columns = (room, [0] + widths.map { width in
                end += width
                return end.rounded()
            })
        }
        area = (rect.minX + indent, room)
        setBarSpace()
        guard let edges = columns?.edges else { return (rect.minX, rect.width) }
        let start = edges[cell.startingColumn]
        return (rect.minX + indent + start, edges[cell.startingColumn + cell.columnSpan] - start)
    }

    /// Gives the last row the space of a scroll bar that always shows. AppKit
    /// makes a row as high as its highest cell, so the space is in the padding
    /// of each cell and counts one time. AppKit reads the padding before it
    /// asks for the place of the cell, so the first cell of the table sets it.
    private func setBarSpace() {
        let space = overflow > 0 ? MainActor.assumeIsolated { MarkdownTableScroller.room } : 0
        guard space != barSpace else { return }
        barSpace = space
        for cell in lastRow.allObjects {
            cell.setWidth(cell.width(for: .padding, edge: .minY) + space, type: .absoluteValueType, for: .padding, edge: .maxY)
        }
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
        content.size.width = max(place.width - cell.sidePadding, MarkdownTextContainer.smallestLine)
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
        /// A column of a table has a new smallest width, or its images or
        /// videos have a new one.
        var changed = false
    }

    /// Finds the smallest width of the columns of each table in the text. A
    /// word longer than `limit` can break, because no pane shows it on one line.
    @MainActor
    static func measure(_ text: NSAttributedString, limit: CGFloat) -> Measurement {
        var result = Measurement()
        var tables: [MarkdownTable] = []
        var cells: [ObjectIdentifier: [Cell]] = [:]
        // The blocks around each table, the outer one first.
        var parents: [ObjectIdentifier: ArraySlice<NSTextBlock>] = [:]

        /// Gives the width of a content to the cell around it. With no cell
        /// around it, the content is a table on the page.
        func add(_ width: CGFloat, kept: CGFloat, in blocks: ArraySlice<NSTextBlock>) {
            var width = width
            var kept = kept
            for (index, block) in zip(blocks.indices, blocks).reversed() {
                width += block.sidePadding
                kept += block.sidePadding
                guard let cell = block as? NSTextTableBlock, let table = cell.table as? MarkdownTable else { continue }
                if parents[ObjectIdentifier(table)] == nil {
                    tables.append(table)
                    parents[ObjectIdentifier(table)] = blocks[..<index]
                }
                cells[ObjectIdentifier(table), default: []].append(Cell(cell: cell, width: width, kept: kept))
                return
            }
            result.widest = max(result.widest, width)
        }

        var media: [ObjectIdentifier: [MediaPlace: CGFloat]] = [:]

        /// The width of the widest image or video in a paragraph, for its
        /// column.
        func mediaWidth(in range: NSRange, _ style: NSParagraphStyle) -> CGFloat {
            var widest: CGFloat = 0
            text.enumerateAttribute(.attachment, in: range) { value, _, _ in
                guard let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownMediaCell,
                      let index = style.textBlocks.lastIndex(where: { ($0 as? NSTextTableBlock)?.table is MarkdownTable }),
                      let block = style.textBlocks[index] as? NSTextTableBlock
                else { return }
                let place = MediaPlace(
                    column: block.startingColumn,
                    span: block.columnSpan,
                    padding: style.textBlocks[index...].reduce(style.headIndent) { $0 + $1.sidePadding }
                )
                cell.table = block.table as? MarkdownTable
                cell.measuredWidths = cell.widths
                media[ObjectIdentifier(block.table), default: [:]][place, default: 0] = max(
                    media[ObjectIdentifier(block.table)]?[place] ?? 0,
                    cell.fullWidth
                )
                widest = max(widest, cell.columnWidth)
            }
            return widest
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
            // A `<br>` starts a line in the same paragraph.
            string.enumerateSubstrings(in: range, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
                let (smallest, kept) = words.widths(in: line, of: text)
                let width = max(min(smallest, limit), mediaWidth(in: line, style))
                add(style.headIndent + width, kept: style.headIndent + max(width, kept), in: style.textBlocks[...])
            }
        }
        // A table in a cell comes after the table around it, or was found
        // first when it starts the cell. The deepest table goes first.
        for table in tables.sorted(by: { parents[ObjectIdentifier($0)]?.count ?? 0 > parents[ObjectIdentifier($1)]?.count ?? 0 }) {
            let old = (table.minimums, table.kept)
            table.setMinimums(cells[ObjectIdentifier(table)] ?? [])
            if (table.minimums, table.kept) != old { result.changed = true }
            // A video that loads can change the limit of the images in the other
            // rows while the columns stay the same.
            let own = media[ObjectIdentifier(table)] ?? [:]
            if table.media != own {
                table.media = own
                result.changed = true
            }
            add(table.minimumWidth, kept: table.minimumWidth, in: parents[ObjectIdentifier(table)] ?? [])
        }
        return result
    }

    /// A cell with its smallest width, and the width up to which it keeps its share.
    private struct Cell {
        let cell: NSTextTableBlock
        let width: CGFloat
        let kept: CGFloat
    }

    private func setMinimums(_ cells: [Cell]) {
        let rows = cells.map { $0.cell.startingRow + $0.cell.rowSpan }.max() ?? 0
        longestSpan = cells.map(\.cell.rowSpan).max() ?? 1
        lastRow.removeAllObjects()
        for cell in cells.map(\.cell) where cell.startingRow + cell.rowSpan == rows {
            lastRow.add(cell)
        }
        barSpace = nil
        let old = (minimums, kept)
        // A section that opens in other text measures this table again, with
        // the same result. Its columns stay, because it gets no new layout.
        defer { if (minimums, kept) != old { columns = nil } }
        minimums = shares.map { _ in 0 }
        kept = minimums
        for own in cells where own.cell.columnSpan == 1 {
            kept[own.cell.startingColumn] = max(kept[own.cell.startingColumn], own.kept)
            minimums[own.cell.startingColumn] = max(minimums[own.cell.startingColumn], own.width)
        }
        // A cell over more than one column widens them only when they are too
        // narrow together.
        for own in cells where own.cell.columnSpan > 1 {
            let span = own.cell.startingColumn ..< own.cell.startingColumn + own.cell.columnSpan
            let missing = own.width - minimums[span].reduce(0, +)
            guard missing > 0 else { continue }
            for index in span {
                minimums[index] += missing / CGFloat(span.count)
            }
        }
        fitting = Self.fittingRoom(shares: shares, minimums: minimums, kept: kept)
    }
}

private extension NSTextBlock {
    /// The space at the two sides of the content. The margin of a table cell
    /// is on its table.
    var sidePadding: CGFloat {
        [NSRectEdge.minX, .maxX].reduce(0) { $0 + width(for: .padding, edge: $1) + width(for: .margin, edge: $1) }
    }
}

/// The smallest width of a text. A word ends where a line can break: at a
/// space, after a slash or a hyphen, and between the letters of Chinese and
/// Japanese.
struct MarkdownWords {
    /// A longer text has room for some letters on a line, also when it breaks
    /// between its letters.
    private static let shortestLine: CGFloat = 4
    /// The width of the longest short value, in text sizes: about 20 Latin
    /// letters.
    private static let shortValue: CGFloat = 10
    /// The same for a path or a file name, which has no spaces and is often
    /// code: about 30 letters of code.
    private static let shortPath: CGFloat = 18.5
    /// A longer text keeps its share of the pane up to this width, in text
    /// sizes: about 24 Latin letters. With no limit, a table with a picture and
    /// a long text would scroll in each pane.
    private static let longText: CGFloat = 12

    private let tokenizer: CFStringTokenizer?

    init(_ text: String) {
        let text = text as CFString
        let all = CFRange(location: 0, length: CFStringGetLength(text))
        tokenizer = CFStringTokenizerCreate(nil, text, all, kCFStringTokenizerUnitLineBreak, nil)
    }

    /// A line of Korean breaks at a space, and after a slash or a hyphen, as a
    /// line of English does. AppKit breaks it between all its letters. With
    /// `NSParagraphStyle.LineBreakStrategy.hangulWordPriority` it still breaks
    /// "3번" and "Macterm을". The layout asks here too (`MarkdownLayoutManager`).
    static func canBreak(before index: Int, in text: NSString) -> Bool {
        guard index > 0, index < text.length else { return true }
        let last = text.character(at: index - 1)
        let next = text.character(at: index)
        guard isKorean(last) || isKorean(next), next != 0xFFFC, let scalar = Unicode.Scalar(last) else { return true }
        // The two sides of an image, a space with no width and a soft hyphen
        // are places to break.
        return scalar.properties.isWhitespace || "/\u{FFFC}\u{200B}\u{AD}".unicodeScalars.contains(scalar)
            || scalar.properties.generalCategory == .dashPunctuation
    }

    private static func isKorean(_ character: unichar) -> Bool {
        switch character {
        case 0x1100 ... 0x11FF,
             0x3130 ... 0x318F,
             0xA960 ... 0xA97F,
             0xAC00 ... 0xD7FF: true
        default: false
        }
    }

    /// A text with no spaces that breaks after a slash or a hyphen. Chinese has
    /// no spaces either, and breaks between its letters.
    private static func isPath(_ text: String) -> Bool {
        text.contains { $0 == "/" || $0 == "-" } && !text.contains(where: \.isWhitespace)
    }

    /// The width of a short paragraph on one line, or of the longest word of a
    /// longer paragraph, and the width up to which its column keeps its share.
    func widths(in range: NSRange, of text: NSAttributedString) -> (smallest: CGFloat, kept: CGFloat) {
        guard range.length > 0, let tokenizer else { return (0, 0) }
        let line = CTLineCreateWithAttributedString(text.attributedSubstring(from: range))
        let string = text.string as NSString
        let size = (text.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)?.pointSize ?? NSFont.systemFontSize
        let whole = CTLineGetTypographicBounds(line, nil, nil, nil)
        let limit = Self.isPath(string.substring(with: range)) ? Self.shortPath : Self.shortValue
        guard whole > size * limit else { return (whole.rounded(.up) + 1, whole.rounded(.up) + 1) }
        // The width of the text before each character. It adds the advances and
        // does not ask for the place of the insertion point: that is in the
        // middle of the space after inline code, and a line with two directions
        // has it at another edge.
        var offsets = [CGFloat](repeating: 0, count: range.length + 1)
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var advances = [CGSize](repeating: .zero, count: count)
            var characters = [CFIndex](repeating: 0, count: count)
            CTRunGetAdvances(run, CFRange(), &advances)
            CTRunGetStringIndices(run, CFRange(), &characters)
            for (advance, character) in zip(advances, characters) {
                offsets[character + 1] += advance.width
            }
        }
        for index in 1 ... range.length {
            offsets[index] += offsets[index - 1]
        }
        func width(from start: Int, to end: Int) -> CGFloat {
            offsets[end - range.location] - offsets[start - range.location]
        }
        var longest = size * Self.shortestLine
        var start = range.location
        while start < NSMaxRange(range) {
            var next = start
            repeat {
                CFStringTokenizerGoToTokenAtIndex(tokenizer, next)
                let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
                next = token.location == kCFNotFound ? NSMaxRange(range) : min(token.location + token.length, NSMaxRange(range))
            } while next < NSMaxRange(range) && !Self.canBreak(before: next, in: string)
            // The space after a word can go over the edge.
            var end = next
            while end > start, let space = Unicode.Scalar(string.character(at: end - 1)), space.properties.isWhitespace,
                  space != "\u{A0}"
            {
                end -= 1
            }
            longest = max(longest, width(from: start, to: end))
            start = max(next, start + 1)
        }
        return (longest.rounded(.up) + 1, min(whole, size * Self.longText).rounded(.up) + 1)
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

    /// The text of a block and each line in it have at least this width. AppKit
    /// starts the table row again when a line in it has no room, and the
    /// layout then never ends. Compare it with `size.width`: `NSRect.width` is
    /// never negative.
    static let smallestLine: CGFloat = 1

    private(set) var columnWidth: CGFloat = 0

    /// `table` is the smallest width of the widest table.
    func setWidth(column: CGFloat, table: CGFloat) {
        let column = max(column, Self.smallestRoom)
        // The padding at the two sides of the container is not room for a table.
        let isWide = table > column - 2 * lineFragmentPadding
        // A cell can start in the column and then needs the width of its table.
        let width = isWide ? column + table : column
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
        let isInBlock = !Self.blocks(at: index, of: self).isEmpty
        if !isInBlock { rect.size.width = min(rect.width, max(columnWidth - rect.minX, Self.smallestRoom)) }
        var line = super.lineFragmentRect(forProposedRect: rect, at: index, writingDirection: writingDirection, remaining: remaining)
        // AppKit can make a layout after the columns of a table change and
        // before `setWidth`. A cell can then start after the end of the container.
        if isInBlock, line.size.width < Self.smallestLine {
            line = rect
            line.size.width = min(max(rect.size.width, Self.smallestLine), Self.smallestRoom)
        }
        return line
    }

    /// The room of a block. AppKit gives a block on the page the width of the
    /// container, and a block in another block the width of that block.
    static func room(for block: NSTextBlock, in rect: NSRect, of container: NSTextContainer, at index: Int) -> NSRect {
        guard let container = container as? MarkdownTextContainer, blocks(at: index, of: container).first === block else { return rect }
        var rect = rect
        // The block starts after the padding of the container, and ends before
        // it, also when the container is wider than the column.
        rect.size.width = min(rect.width, max(container.columnWidth - container.lineFragmentPadding - rect.minX, smallestRoom))
        return rect
    }

    private static func blocks(at index: Int, of container: NSTextContainer) -> [NSTextBlock] {
        guard let text = container.layoutManager?.textStorage, index < text.length else { return [] }
        return (text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks ?? []
    }
}
