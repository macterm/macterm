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
    /// The background of inline code or of a key has a thin edge.
    static let markdownKeyCap = NSAttributedString.Key("macterm.markdown.keyCap")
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

/// Draws the background of inline code and of keys with round corners.
final class MarkdownLayoutManager: NSLayoutManager {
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
