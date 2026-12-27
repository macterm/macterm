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
        return super.rectForLayout(at: point, in: room, textContainer: textContainer, characterRange: characterRange)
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
        characterRange _: NSRange,
        layoutManager _: NSLayoutManager
    ) {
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

    override func fillBackgroundRectArray(
        _ rects: UnsafePointer<NSRect>,
        count: Int,
        forCharacterRange range: NSRange,
        color: NSColor
    ) {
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
