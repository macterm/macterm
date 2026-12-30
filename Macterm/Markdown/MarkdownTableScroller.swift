import AppKit

/// The native scroller of a table that is wider than the text (issue 1239). It
/// is over the table, with an empty document as wide as the table, and shows no
/// text: the text stays in the text view, which moves the table by the scroll
/// (`MarkdownLayoutManager.move`). A press goes through it to the text. Only the
/// images and the videos of the table are in it, so that its edges clip them.
final class MarkdownTableScroller: NSScrollView {
    let table: MarkdownTable
    /// The user scrolled the table.
    var onScroll: (CGFloat) -> Void = { _ in }

    /// How far a scroller goes under its table: into the space after it.
    static let depth: CGFloat = 8

    /// The scroll bars of the system. A test sets it.
    static var style: () -> NSScroller.Style = { NSScroller.preferredScrollerStyle }

    /// The space under the last row for a scroll bar that always shows. An
    /// overlay scroll bar needs none.
    static var room: CGFloat {
        guard style() == .legacy else { return 0 }
        return max(0, NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) - depth)
    }

    init(_ table: MarkdownTable) {
        self.table = table
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = true
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .none
        documentView = MarkdownTableDocument()
        // The text view has the text of the table for VoiceOver.
        setAccessibilityElement(false)
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSScrollView.didLiveScrollNotification, object: self
        )
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// The user scrolled: a gesture, a wheel or the scroll bar. AppKit also
    /// moves the clip view on its own, by a part of a pixel, to align it with
    /// the pixels. It does so more than one time when the view goes to another
    /// window, and the parts add up to a point. So a change of the bounds is
    /// not a scroll.
    @objc
    private func scrolled() {
        if !isAtOffset { onScroll(contentView.bounds.minX) }
    }

    /// Whether the scroller is at the table, to less than one pixel of the
    /// screen. AppKit can align the clip view between two offsets of the table.
    private var isAtOffset: Bool {
        abs(convertToBacking(NSSize(width: contentView.bounds.minX - table.offset, height: 0)).width) < 0.99
    }

    /// Follows the layout of the table. It is no scroll of the user.
    func place(_ frame: NSRect) {
        if self.frame != frame { self.frame = frame }
        let size = NSSize(width: table.area.width + table.overflow, height: contentSize.height)
        if documentView?.frame.size != size { documentView?.setFrameSize(size) }
        guard !isAtOffset else { return }
        contentView.scroll(to: NSPoint(x: table.offset, y: 0))
        reflectScrolledClipView(contentView)
    }

    /// AppKit asks this of a view with its own `scrollWheel`.
    override static var isCompatibleWithResponsiveScrolling: Bool { true }

    /// An event over the scroll bar comes here first. The text decides what
    /// scrolls, as for an event over the table: an up or down scroll is the
    /// page's.
    override func scrollWheel(with event: NSEvent) {
        guard let text = superview as? MarkdownTextView, text.tableWheelEvent !== event else { return super.scrollWheel(with: event) }
        text.scrollWheel(with: event)
    }

    /// The scroller, or a video of the table. All else is the text's.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), hit !== self, hit !== contentView, hit !== documentView else { return nil }
        return hit
    }
}

private final class MarkdownTableDocument: NSView {
    override var isFlipped: Bool { true }
}

extension MarkdownTable {
    /// Whether a place in the text container is in the room of the table.
    func shows(x: CGFloat) -> Bool {
        overflow == 0 || (area.x ... area.x + area.width).contains(x)
    }
}

extension MarkdownTextView {
    /// Puts a scroller over each wide table near the screen. A table that goes
    /// over the ends of `characters` gets it on that part, because the height
    /// of the rest needs a layout.
    func placeTables(in characters: NSRange) {
        guard let layoutManager, let textStorage else { return }
        var placed: [MarkdownTableScroller] = []
        for (table, range) in tables.tables {
            let near = NSIntersectionRange(range, characters)
            guard near.length > 0 else { continue }
            let glyphs = layoutManager.glyphRange(forCharacterRange: near, actualCharacterRange: nil)
            /// The cell of the table with a glyph.
            func cell(at glyph: Int) -> NSRect {
                let index = layoutManager.characterIndexForGlyph(at: glyph)
                let style = textStorage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
                guard let block = style?.textBlocks.first(where: { ($0 as? NSTextTableBlock)?.table === table }) else { return .zero }
                return layoutManager.boundsRect(for: block, at: glyph, effectiveRange: nil)
            }
            let first = cell(at: glyphs.location)
            let last = cell(at: NSMaxRange(glyphs) - 1)
            guard table.overflow > 0 else { continue }
            let scroller = tableScrollers.first { $0.table === table } ?? MarkdownTableScroller(table)
            scroller.onScroll = { [weak self, weak table] in
                if let self, let table { scroll(table, to: $0) }
            }
            let origin = textContainerOrigin
            scroller.place(NSRect(
                x: origin.x + table.area.x,
                y: origin.y + first.minY,
                width: table.area.width,
                height: last.maxY - first.minY + MarkdownTableScroller.depth
            ))
            if scroller.superview !== self { addSubview(scroller) }
            placed.append(scroller)
        }
        for scroller in tableScrollers where !placed.contains(where: { $0 === scroller }) {
            scroller.removeFromSuperview()
        }
        tableScrollers = placed
    }

    func removeTableScrollers() {
        tableScrollers.forEach { $0.removeFromSuperview() }
        tableScrollers = []
    }

    /// Moves a table to the side. The page and its reading place stay.
    func scroll(_ table: MarkdownTable, to x: CGFloat) {
        // A pane with room for the table keeps the scroll for a narrow one.
        guard table.overflow > 0, let layoutManager = layoutManager as? MarkdownLayoutManager,
              let range = tables.tables.first(where: { $0.table === table })?.range
        else { return }
        let old = table.offset
        let pixel = window?.backingScaleFactor ?? 1
        table.scroll = min(max((x * pixel).rounded() / pixel, 0), table.overflow)
        guard table.offset != old else { return }
        layoutManager.move(table, in: range, by: table.offset - old)
        // The whole table draws again, and not only the part that moved in.
        if let scroller = tableScrollers.first(where: { $0.table === table }) {
            scroller.place(scroller.frame)
            setNeedsDisplay(scroller.frame)
        } else {
            needsDisplay = true
        }
        updatePointer()
        moveFindMarks()
    }

    /// Find draws its marks in a window of its own over the text, and finds
    /// their places again only when the clip view moves. It moves by one point
    /// and back, with no draw between.
    private func moveFindMarks() {
        guard let scrollView = enclosingScrollView, scrollView.isFindBarVisible else { return }
        let clip = scrollView.contentView
        let origin = clip.bounds.origin
        isMovingFindMarks = true
        defer { isMovingFindMarks = false }
        onGeometryChange {
            clip.setBoundsOrigin(NSPoint(x: origin.x, y: origin.y + 1))
            clip.setBoundsOrigin(origin)
        }
    }

    /// Moves the table around `range` until its room has the text: a match of
    /// Find, or a key that selects.
    func showInTable(_ range: NSRange) {
        guard let layoutManager, let textContainer, range.length > 0,
              let table = tables.tables.first(where: { NSIntersectionRange($0.range, range) == range })?.table
        else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let text = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        let space: CGFloat = 16 * scale
        if text.minX < table.area.x || text.width > table.area.width - 2 * space {
            scroll(table, to: table.offset + text.minX - space - table.area.x)
        } else if text.maxX > table.area.x + table.area.width {
            scroll(table, to: table.offset + text.maxX + space - table.area.x - table.area.width)
        }
    }

    /// A selection drag past a side of a wide table scrolls it, faster when the
    /// pointer is farther away. A selection that goes out of the table does not.
    func dragTable(to point: NSPoint) -> Bool {
        let selection = selectedRange()
        guard let scroller = tableScrollers.first(where: { ($0.frame.minY ..< $0.frame.maxY).contains(point.y) }),
              let range = tables.tables.first(where: { $0.table === scroller.table })?.range,
              NSIntersectionRange(range, selection) == selection
        else { return false }
        let past = min(point.x - scroller.frame.minX, 0) + max(point.x - scroller.frame.maxX, 0)
        let old = scroller.table.offset
        scroll(scroller.table, to: old + min(max(past, -40), 40))
        return scroller.table.offset != old
    }

    // MARK: A new text

    /// The scroll of each table that the user moved, at the text size 1. The
    /// key is the first row of the table, so a table keeps its scroll in a new
    /// text of the file while its first row is the same.
    var tableScrolls: [String: CGFloat] {
        get {
            Dictionary(uniqueKeysWithValues: tableKeys().filter { $0.table.scroll > 0 }.map { ($0.key, $0.table.scroll / scale) })
        }
        set {
            guard !newValue.isEmpty else { return }
            for (key, table) in tableKeys() {
                table.scroll = (newValue[key] ?? 0) * scale
            }
        }
    }

    private func tableKeys() -> [(key: String, table: MarkdownTable)] {
        guard let textStorage else { return [] }
        var counts: [String: Int] = [:]
        return tables.tables.map { table, range in
            var end = range.location
            textStorage.enumerateAttribute(.paragraphStyle, in: range) { style, part, stop in
                let cell = (style as? NSParagraphStyle)?.textBlocks.lazy.compactMap { $0 as? NSTextTableBlock }.first
                if cell?.startingRow == 0 { end = NSMaxRange(part) } else { stop.pointee = true }
            }
            let row = (textStorage.string as NSString).substring(with: NSRange(location: range.location, length: end - range.location))
            counts[row, default: 0] += 1
            return ("\(counts[row, default: 0]) \(row)", table)
        }
    }

    // MARK: The wheel

    /// The table under the pointer takes a sideways scroll. The page takes all
    /// else, and a zoomed page also what the table cannot use. One gesture
    /// scrolls one of them.
    func tableScroller(for event: NSEvent) -> MarkdownTableScroller? {
        // The rest of a gesture goes to the view that has its start.
        let isStart = !event.phase.isDisjoint(with: [.mayBegin, .began]) || (event.phase.isEmpty && event.momentumPhase.isEmpty)
        guard isStart else { return wheelScroller }
        wheelScroller = nil
        let across = event.scrollingDeltaX
        let point = convert(event.locationInWindow, from: nil)
        guard abs(across) > abs(event.scrollingDeltaY), let scroller = tableScrollers.first(where: { $0.frame.contains(point) })
        else { return nil }
        let table = scroller.table
        let canMove = across > 0 ? table.offset > 0 : table.offset < table.overflow
        if canMove || enclosingScrollView?.magnification ?? 1 <= 1 { wheelScroller = scroller }
        return wheelScroller
    }
}
