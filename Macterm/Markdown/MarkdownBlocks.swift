import AppKit

extension NSAttributedString.Key {
    /// The names that a link in the document can go to (`MarkdownNames`), on the
    /// first character of their place.
    static let markdownAnchors = NSAttributedString.Key("macterm.markdown.anchors")
    /// The level of a heading (`Int`), for the headings rotor of VoiceOver.
    static let markdownHeading = NSAttributedString.Key("macterm.markdown.heading")
    /// The `<details>` sections that a paragraph is in (`MarkdownNames`, the
    /// outer one first), so that a section finds its own text.
    static let markdownSections = NSAttributedString.Key("macterm.markdown.sections")
    /// The code block (`MarkdownCodeBlock`), on all its text, when it has a
    /// language.
    static let markdownCode = NSAttributedString.Key("macterm.markdown.code")
    /// The background of inline code or of a key has a thin edge.
    static let markdownKeyCap = NSAttributedString.Key("macterm.markdown.keyCap")
    /// The label of an image or a video (`true`), in the text right after its
    /// cell (issue 1043). It draws no glyph and takes no space, so the cell is
    /// the one thing on screen, but Find and VoiceOver read it as text.
    static let markdownMediaLabel = NSAttributedString.Key("macterm.markdown.mediaLabel")
}

/// Names as the value of a text attribute. An array is not a good value: its
/// hash is its count, and AppKit keeps the attributes of a text in a hash
/// table, so a document with thousands of headings took minutes.
final class MarkdownNames: NSObject {
    let names: [String]

    init(_ names: [String]) {
        self.names = names
    }

    override var hash: Int { names.hashValue }

    override func isEqual(_ object: Any?) -> Bool {
        (object as? MarkdownNames)?.names == names
    }
}

/// A block of text with a drawing behind it: a fill (code, alerts), a bar
/// (quotes) or a line (a rule). The colors are system colors, so a change
/// between light and dark needs no new text.
final class MarkdownBlock: NSTextBlock {
    enum Backdrop {
        case fill
        case bar
        case rule
    }

    private(set) var backdrop = Backdrop.fill

    convenience init(_ backdrop: Backdrop, scale: CGFloat) {
        self.init()
        self.backdrop = backdrop
        setContentWidth(100, type: .percentageValueType)
        switch backdrop {
        case .fill: setWidth(12 * scale, type: .absoluteValueType, for: .padding)
        case .bar: setWidth(14 * scale, type: .absoluteValueType, for: .padding, edge: .minX)
        case .rule: break
        }
    }

    override func rectForLayout(
        at point: NSPoint,
        in rect: NSRect,
        textContainer: NSTextContainer,
        characterRange: NSRange
    ) -> NSRect {
        let room = MarkdownTextContainer.room(for: self, in: rect, of: textContainer, at: characterRange.location)
        var content = super.rectForLayout(at: point, in: room, textContainer: textContainer, characterRange: characterRange)
        content.size.width = max(content.size.width, MarkdownTextContainer.smallestLine)
        return content
    }

    override func boundsRect(
        forContentRect contentRect: NSRect,
        in rect: NSRect,
        textContainer: NSTextContainer,
        characterRange: NSRange
    ) -> NSRect {
        let room = MarkdownTextContainer.room(for: self, in: rect, of: textContainer, at: characterRange.location)
        return super.boundsRect(forContentRect: contentRect, in: room, textContainer: textContainer, characterRange: characterRange)
    }

    override func drawBackground(
        withFrame frame: NSRect,
        in _: NSView?,
        characterRange: NSRange,
        layoutManager: NSLayoutManager
    ) {
        guard let layoutManager = layoutManager as? MarkdownLayoutManager else { return drawBackdrop(frame) }
        layoutManager.clip(self, at: characterRange.location) { drawBackdrop(frame) }
    }

    private func drawBackdrop(_ frame: NSRect) {
        // The margins are in the frame.
        let left = width(for: .margin, edge: .minX)
        let top = width(for: .margin, edge: .minY)
        let bottom = width(for: .margin, edge: .maxY)
        let area = NSRect(x: frame.minX + left, y: frame.minY + top, width: frame.width - left, height: frame.height - top - bottom)
        switch backdrop {
        case .fill:
            NSColor.quaternarySystemFill.setFill()
            NSBezierPath(roundedRect: area, xRadius: 8, yRadius: 8).fill()
        case .bar:
            NSColor.tertiaryLabelColor.setFill()
            let bar = NSRect(x: area.minX, y: area.minY, width: 3, height: area.height)
            NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
        case .rule:
            NSColor.separatorColor.setFill()
            NSRect(x: area.minX, y: area.midY, width: area.width, height: 1).fill()
        }
    }
}

/// Draws the background of inline code and of keys with round corners, and
/// code with its colors.
final class MarkdownLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    override init() {
        super.init()
        delegate = self
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// AppKit asks for the colors of the text that it draws now. To put all of
    /// them in the text takes seconds in a large file.
    func layoutManager(
        _: NSLayoutManager,
        shouldUseTemporaryAttributes attributes: [NSAttributedString.Key: Any] = [:],
        forDrawingToScreen _: Bool,
        atCharacterIndex index: Int,
        effectiveRange: NSRangePointer?
    ) -> [NSAttributedString.Key: Any]? {
        guard let textStorage, index < textStorage.length else { return attributes }
        var block = NSRange()
        guard let code = textStorage.attribute(.markdownCode, at: index, effectiveRange: &block) as? MarkdownCodeBlock else {
            if let effectiveRange { effectiveRange.pointee = NSIntersectionRange(effectiveRange.pointee, block) }
            return attributes
        }
        // Another attribute can divide the block. Only code asks for the whole
        // range, because without code that is a search through the document.
        _ = textStorage.attribute(
            .markdownCode,
            at: index,
            longestEffectiveRange: &block,
            in: NSRange(location: 0, length: textStorage.length)
        )
        let (color, range) = code.color(at: index - block.location)
        if let effectiveRange {
            let place = NSRange(location: block.location + range.location, length: range.length)
            effectiveRange.pointee = NSIntersectionRange(effectiveRange.pointee, place)
        }
        guard let color else { return attributes }
        return attributes.merging([.foregroundColor: color]) { own, _ in own }
    }

    func layoutManager(_: NSLayoutManager, shouldBreakLineByWordBeforeCharacterAt index: Int) -> Bool {
        textStorage.map { MarkdownWords.canBreak(before: index, in: $0.string as NSString) } ?? true
    }

    /// The label of an image or a video has no glyph (`markdownMediaLabel`).
    /// AppKit gives the parameters.
    func layoutManager( // swiftlint:disable:this function_parameter_count
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes: UnsafePointer<Int>,
        font: NSFont,
        forGlyphRange range: NSRange
    ) -> Int {
        guard let textStorage, range.length > 0 else { return 0 }
        let first = characterIndexes[0]
        let characters = NSRange(location: first, length: characterIndexes[range.length - 1] - first + 1)
        var hasLabel = false
        textStorage.enumerateAttribute(.markdownMediaLabel, in: characters) { value, _, stop in
            guard value != nil else { return }
            hasLabel = true
            stop.pointee = true
        }
        guard hasLabel else { return 0 }
        var changed = Array(UnsafeBufferPointer(start: properties, count: range.length))
        for index in 0 ..< range.length
            where textStorage.attribute(.markdownMediaLabel, at: characterIndexes[index], effectiveRange: nil) != nil
        {
            changed[index] = .null
        }
        layoutManager.setGlyphs(glyphs, properties: changed, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }

    // MARK: Tables that scroll

    /// Moves the text and the cells of a table with a layout to the left, with
    /// no new layout. AppKit then has the right place of each character, for a
    /// press, the selection, Find and VoiceOver.
    func move(_ table: MarkdownTable, in range: NSRange, by distance: CGFloat) {
        guard let textStorage else { return }
        isMoving = true
        defer { isMoving = false }
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var index = glyphs.location
        while index < NSMaxRange(glyphs) {
            var line = NSRange()
            let rect = lineFragmentRect(forGlyphAt: index, effectiveRange: &line, withoutAdditionalLayout: true)
            // A line with no layout gets its place in its layout.
            guard rect.width > 0, line.length > 0 else {
                index = max(NSMaxRange(line), index + 1)
                continue
            }
            let used = lineFragmentUsedRect(forGlyphAt: index, effectiveRange: nil, withoutAdditionalLayout: true)
            setLineFragmentRect(
                rect.offsetBy(dx: -distance, dy: 0), forGlyphRange: line, usedRect: used.offsetBy(dx: -distance, dy: 0)
            )
            let style = textStorage.attribute(.paragraphStyle, at: characterIndexForGlyph(at: index), effectiveRange: nil)
            for block in Self.movedBlocks(style) {
                var cell = NSRange()
                let bounds = boundsRect(for: block, at: index, effectiveRange: &cell)
                // A block has more than one line, and moves with the first.
                if cell.location == line.location { setBoundsRect(bounds.offsetBy(dx: -distance, dy: 0), for: block, glyphRange: cell) }
            }
            index = NSMaxRange(line)
        }
    }

    private var isMoving = false

    /// A point beside a table is at the edge of its room, not on a hidden cell:
    /// a press, a link and a tooltip.
    override func glyphIndex(
        for point: NSPoint, in container: NSTextContainer, fractionOfDistanceThroughGlyph fraction: UnsafeMutablePointer<CGFloat>?
    ) -> Int {
        let glyph = super.glyphIndex(for: point, in: container, fractionOfDistanceThroughGlyph: fraction)
        guard let textStorage, glyph < numberOfGlyphs,
              let table = MarkdownTable.outermost(in: textStorage.attribute(
                  .paragraphStyle, at: characterIndexForGlyph(at: glyph), effectiveRange: nil
              )),
              !table.shows(x: point.x)
        else { return glyph }
        let edge = NSPoint(x: min(max(point.x, table.area.x), table.area.x + table.area.width), y: point.y)
        return super.glyphIndex(for: edge, in: container, fractionOfDistanceThroughGlyph: fraction)
    }

    /// The blocks of a paragraph that move with the table that scrolls: its
    /// cell, and the blocks in it.
    private static func movedBlocks(_ style: Any?) -> ArraySlice<NSTextBlock> {
        let blocks = (style as? NSParagraphStyle)?.textBlocks ?? []
        return blocks[(blocks.firstIndex { $0 is NSTextTableBlock } ?? blocks.endIndex)...]
    }

    /// How far a new layout moves a line to the left.
    private func offset(at glyphs: NSRange, of block: NSTextBlock? = nil) -> CGFloat {
        guard !isMoving, glyphs.length > 0, let textStorage else { return 0 }
        let style = textStorage.attribute(.paragraphStyle, at: characterIndexForGlyph(at: glyphs.location), effectiveRange: nil)
        guard let table = MarkdownTable.outermost(in: style) else { return 0 }
        if let block, !Self.movedBlocks(style).contains(where: { $0 === block }) { return 0 }
        return table.offset
    }

    // AppKit draws the text in strips. For a strip that starts under the last
    // cell of a row, it does not look back at a higher cell before it, and a
    // cell beside the pane is not in the strip. The lines of a cell were then
    // missing on screen. A strip has the whole rows that it touches.

    override func glyphRange(forBoundingRect rect: NSRect, in container: NSTextContainer) -> NSRange {
        wholeRows(super.glyphRange(forBoundingRect: rect, in: container), in: rect, of: container)
    }

    override func glyphRange(forBoundingRectWithoutAdditionalLayout rect: NSRect, in container: NSTextContainer) -> NSRange {
        wholeRows(super.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: container), in: rect, of: container)
    }

    private func wholeRows(_ glyphs: NSRange, in rect: NSRect, of container: NSTextContainer) -> NSRange {
        var rows: NSRange? = glyphs.length > 0 ? glyphs : nil
        func take(_ row: TableRow) {
            guard row.bottom > rect.minY else { return }
            rows = rows.map { NSUnionRange($0, row.glyphs) } ?? row.glyphs
        }
        guard let last = rows.map({ NSMaxRange($0) - 1 }) ?? lastGlyph(over: rect, in: container) else { return glyphs }
        if let row = row(at: last) { take(row) }
        var start = rows?.location ?? last
        if let row = row(at: start) {
            take(row)
            start = row.glyphs.location
        }
        // A higher cell can be in a row before this one. A cell over N rows
        // starts at most N rows before.
        var count = 0
        while start > 0, let row = row(at: start - 1), count < row.table.longestSpan {
            take(row)
            start = row.glyphs.location
            count += 1
        }
        return rows ?? glyphs
    }

    /// The last glyph over a strip where AppKit finds none.
    private func lastGlyph(over rect: NSRect, in container: NSTextContainer) -> Int? {
        var height = max(rect.height, 50)
        while rect.maxY > 0 {
            height *= 2
            let higher = NSRect(x: 0, y: rect.maxY - height, width: container.size.width, height: height)
            let glyphs = super.glyphRange(forBoundingRectWithoutAdditionalLayout: higher, in: container)
            if glyphs.length > 0 { return NSMaxRange(glyphs) - 1 }
            guard higher.minY > 0 else { return nil }
        }
        return nil
    }

    private struct TableRow {
        let table: MarkdownTable
        let glyphs: NSRange
        let bottom: CGFloat
    }

    /// The row at a glyph, of the outermost table with cells side by side. A
    /// table with one column can be around a whole file, and needs no whole row.
    private func row(at glyph: Int) -> TableRow? {
        guard let textStorage, glyph < numberOfGlyphs else { return nil }
        func cell(at character: Int) -> NSTextTableBlock? {
            let style = textStorage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle
            return style?.textBlocks.lazy.compactMap { $0 as? NSTextTableBlock }.first { $0.table.numberOfColumns > 1 }
        }
        let character = characterIndexForGlyph(at: glyph)
        guard let own = cell(at: character), let table = own.table as? MarkdownTable else { return nil }
        var row = NSRange(location: character, length: 0)
        var bottom: CGFloat = 0
        func add(_ cell: NSTextTableBlock, at character: Int) {
            row = NSUnionRange(row, textStorage.range(of: cell, at: character))
            bottom = max(bottom, boundsRect(for: cell, at: glyphIndexForCharacter(at: character), effectiveRange: nil).maxY)
        }
        func isInRow(_ cell: NSTextTableBlock) -> Bool {
            cell.table === table && cell.startingRow == own.startingRow
        }
        add(own, at: character)
        while row.location > 0, let cell = cell(at: row.location - 1), isInRow(cell) {
            add(cell, at: row.location - 1)
        }
        while NSMaxRange(row) < textStorage.length, let cell = cell(at: NSMaxRange(row)), isInRow(cell) {
            add(cell, at: NSMaxRange(row))
        }
        return TableRow(table: table, glyphs: glyphRange(forCharacterRange: row, actualCharacterRange: nil), bottom: bottom)
    }

    // The typesetter needs each cell in the container, so a cell moves when the
    // typesetter gives its place. The layout rectangle of the cell does not
    // move, because the next lines and rows come from it.

    override func setLineFragmentRect(_ rect: NSRect, forGlyphRange glyphs: NSRange, usedRect: NSRect) {
        let offset = offset(at: glyphs)
        super.setLineFragmentRect(rect.offsetBy(dx: -offset, dy: 0), forGlyphRange: glyphs, usedRect: usedRect.offsetBy(dx: -offset, dy: 0))
    }

    override func setBoundsRect(_ rect: NSRect, for block: NSTextBlock, glyphRange glyphs: NSRange) {
        let offset = offset(at: glyphs, of: block)
        guard offset > 0 else { return super.setBoundsRect(rect, for: block, glyphRange: glyphs) }
        // A row that gets higher sets its blocks again, from the place that is
        // already moved. The layout rectangle never moves.
        var rect = rect
        let sides: [NSTextBlock.Layer] = block is NSTextTableBlock ? [.padding, .border] : [.padding, .border, .margin]
        func inset(_ edge: NSRectEdge) -> CGFloat {
            sides.reduce(0) { $0 + block.width(for: $1, edge: edge) }
        }
        let content = layoutRect(for: block, glyphRange: glyphs)
        rect.origin.x = content.minX - inset(.minX) - offset
        rect.size.width = inset(.minX) + content.width + inset(.maxX)
        super.setBoundsRect(rect, for: block, glyphRange: glyphs)
    }

    /// Where the text container draws now.
    private var drawingOrigin = NSPoint.zero

    /// Draws the part of a table in its room.
    func clip(to table: MarkdownTable, _ draw: () -> Void) {
        guard table.overflow > 0 else { return draw() }
        clip(x: table.area.x, width: table.area.width, draw)
    }

    /// Draws a block in the room of the table that it moves with, if any.
    func clip(_ block: NSTextBlock, at index: Int, _ draw: () -> Void) {
        let style = textStorage?.attribute(.paragraphStyle, at: index, effectiveRange: nil)
        guard let table = MarkdownTable.outermost(in: style), Self.movedBlocks(style).contains(where: { $0 === block }) else {
            return draw()
        }
        clip(to: table, draw)
    }

    private func clip(x: CGFloat, width: CGFloat, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: drawingOrigin.x + x, y: -1e7, width: width, height: 2e7)).addClip()
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        drawingOrigin = origin
        super.drawBackground(forGlyphRange: glyphs, at: origin)
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        drawingOrigin = origin
        guard let textStorage, glyphs.length > 0 else { return super.drawGlyphs(forGlyphRange: glyphs, at: origin) }
        var parts: [(table: MarkdownTable?, characters: NSRange)] = []
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        textStorage.enumerateAttribute(.paragraphStyle, in: characters) { style, range, _ in
            let table = MarkdownTable.outermost(in: style).flatMap { $0.overflow > 0 ? $0 : nil }
            if let last = parts.last, last.table === table {
                parts[parts.count - 1].characters = NSUnionRange(last.characters, range)
            } else {
                parts.append((table, range))
            }
        }
        for part in parts {
            let own = NSIntersectionRange(glyphRange(forCharacterRange: part.characters, actualCharacterRange: nil), glyphs)
            let draw = { super.drawGlyphs(forGlyphRange: own, at: origin) }
            if let table = part.table { clip(to: table, draw) } else { draw() }
        }
    }

    override func fillBackgroundRectArray(
        _ rects: UnsafePointer<NSRect>,
        count: Int,
        forCharacterRange range: NSRange,
        color: NSColor
    ) {
        let fill = { self.fillBackground(rects, count: count, forCharacterRange: range, color: color) }
        // The container is wider than the text column for a wide table, and a
        // selected line goes to its edge.
        guard let container = textContainers.first as? MarkdownTextContainer, container.size.width > container.columnWidth,
              let textStorage, range.location < textStorage.length
        else { return fill() }
        var own = NSRange()
        let style = textStorage.attribute(.paragraphStyle, at: range.location, effectiveRange: &own)
        if let table = MarkdownTable.outermost(in: style), NSMaxRange(range) <= NSMaxRange(own) {
            clip(to: table, fill)
        } else {
            // The background of inline code goes 2 points over its text.
            clip(x: -2, width: container.columnWidth + 4, fill)
        }
    }

    private func fillBackground(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        // AppKit also fills the selection and the matches of a search here.
        // Those have their own colors and keep their own shape.
        guard let textStorage, range.location < textStorage.length,
              let own = textStorage.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor,
              own == color
        else {
            super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color)
            return
        }
        let isKey = textStorage.attribute(.markdownKeyCap, at: range.location, effectiveRange: nil) != nil
        color.setFill()
        for index in 0 ..< count {
            let rect = rects[index]
            let path = NSBezierPath(
                roundedRect: NSRect(x: rect.minX - 2, y: rect.minY, width: rect.width + 1, height: rect.height - 2),
                xRadius: 4,
                yRadius: 4
            )
            path.fill()
            guard isKey else { continue }
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }
}
