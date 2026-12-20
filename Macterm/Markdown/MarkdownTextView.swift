import AppKit

/// The text of the document, in the middle of the view, with a limit on its width.
///
/// It is on TextKit 1 on purpose. TextKit 2 draws no text tables and no text
/// blocks, so AppKit would go back to TextKit 1 at the first one.
final class MarkdownTextView: NSTextView {
    /// The margin around the text.
    private static let margin: CGFloat = 28
    /// The widest line of text, at the actual size.
    private static let lineWidth: CGFloat = 720

    /// The text took the keys.
    var onFocus: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus() }
        return took
    }

    /// The text is wider when it is larger, so that a line keeps its number
    /// of characters.
    var scale: CGFloat = 1 {
        didSet { setFrameSize(frame.size) }
    }

    static func make() -> MarkdownTextView {
        let storage = NSTextStorage()
        let layoutManager = MarkdownLayoutManager()
        // Only the text on screen needs a layout, so a long file opens fast.
        layoutManager.allowsNonContiguousLayout = true
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        let view = MarkdownTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.displaysLinkToolTips = true
        // The background of the host shows through.
        view.drawsBackground = false
        // The builder sets the color of a link.
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return view
    }

    override func setFrameSize(_ size: NSSize) {
        let side = max(Self.margin, (size.width - Self.lineWidth * scale) / 2)
        if abs(textContainerInset.width - side) > 0.5 { textContainerInset = NSSize(width: side, height: Self.margin) }
        super.setFrameSize(size)
    }

    /// Escape goes to the document view, which closes the find bar.
    /// Space is Page Down, as in a web page. A text view that nobody can edit
    /// makes no command from these keys.
    override func keyDown(with event: NSEvent) {
        switch (event.keyCode, event.modifierFlags.intersection(HotkeyRegistry.comparableModifierMask)) {
        case (53, []): nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: nil)
        case (49, []): pageDown(nil)
        case (49, .shift): pageUp(nil)
        default: super.keyDown(with: event)
        }
    }

    // MARK: Places in the text

    /// The top of the line with the character, in the view. All text above it
    /// gets a layout first, because without one its height is an estimate.
    func top(ofCharacterAt index: Int) -> CGFloat {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return 0 }
        let index = min(index, textStorage.length - 1)
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: index + 1))
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        let line = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        return line.minY + textContainerOrigin.y
    }

    /// The first character on screen, and how far its line is from the top of
    /// the visible part.
    var firstVisible: (index: Int, offset: CGFloat) {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0, visibleRect.minY > 0 else { return (0, 0) }
        let point = NSPoint(x: 0, y: visibleRect.minY - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        // The line as it is on screen. `top(ofCharacterAt:)` would make the
        // layout above it, which can move it.
        let line = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        return (index, point.y - line.minY)
    }

    func scroll(toCharacter index: Int, offset: CGFloat = -12) {
        let y = index == 0 && offset <= 0 ? 0 : max(0, top(ofCharacterAt: index) + offset)
        if let layoutManager, let textContainer {
            // The view is only as high as the text with a layout, so the text
            // under the new place needs one too.
            let screen = NSRect(x: 0, y: y - textContainerOrigin.y, width: frame.width, height: visibleRect.height * 2)
            layoutManager.ensureLayout(forBoundingRect: screen, in: textContainer)
            sizeToFit()
        }
        scroll(NSPoint(x: 0, y: y))
    }

    // MARK: Copy

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let textStorage else { return super.writeSelection(to: pasteboard, type: type) }
        let parts = selectedRanges.map { Self.plainText(of: textStorage.attributedSubstring(from: $0.rangeValue)) }
        return pasteboard.setString(parts.joined(separator: "\n"), forType: .string)
    }

    /// The text with a tab between the cells of a table row, and with no
    /// symbols. AppKit puts each cell on its own line.
    static func plainText(of text: NSAttributedString) -> String {
        let string = text.string as NSString
        var result = ""
        var lastCell: NSTextTableBlock?
        var start = 0
        while start < string.length {
            let range = string.paragraphRange(for: NSRange(location: start, length: 0))
            start = NSMaxRange(range)
            let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let cell = style?.textBlocks.lazy.compactMap { $0 as? NSTextTableBlock }.last
            if !result.isEmpty {
                let isSameRow = cell != nil && cell?.table === lastCell?.table && cell?.startingRow == lastCell?.startingRow
                // The paragraphs of one cell stay in it.
                result += cell != nil && cell === lastCell ? " " : isSameRow ? "\t" : "\n"
            }
            lastCell = cell
            result += plainLine(string.substring(with: range), isListItem: !(style?.textLists.isEmpty ?? true))
        }
        return string.hasSuffix("\n") ? result + "\n" : result
    }

    private static func plainLine(_ line: String, isListItem: Bool) -> String {
        var line = line.replacingOccurrences(of: "\u{FFFC}\u{2002}", with: "").replacingOccurrences(of: "\u{FFFC}", with: "")
        if line.hasSuffix("\n") { line.removeLast() }
        if isListItem, line.hasPrefix("\t") {
            // The marker is between two tabs.
            let parts = line.dropFirst().split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 { line = parts[0].isEmpty ? String(parts[1]) : parts[0] + " " + parts[1] }
        }
        if line == "\u{00A0}" { return "" }
        return line.replacingOccurrences(of: "\u{2028}", with: "\n")
    }

    // MARK: Accessibility

    /// VoiceOver does not find the headings in a text view, so the view gives
    /// them in the Headings rotor.
    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        super.accessibilityCustomRotors().filter { $0.type != .heading }
            + [NSAccessibilityCustomRotor(rotorType: .heading, itemSearchDelegate: self)]
    }
}

extension MarkdownTextView: @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate {
    func rotor(
        _: NSAccessibilityCustomRotor,
        resultFor parameters: NSAccessibilityCustomRotor.SearchParameters
    ) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let heading = heading(
            from: parameters.currentItem?.targetRange,
            forward: parameters.searchDirection == .next,
            filter: parameters.filterString
        )
        else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: self)
        result.targetRange = heading
        return result
    }

    /// The range of the next or the previous heading. With no range, the
    /// first or the last one.
    func heading(from current: NSRange?, forward: Bool, filter: String = "") -> NSRange? {
        guard let textStorage else { return nil }
        let string = textStorage.string as NSString
        var headings: [NSRange] = []
        textStorage.enumerateAttribute(.markdownHeading, in: NSRange(location: 0, length: string.length)) { level, range, _ in
            guard level != nil else { return }
            // Headings of one level that follow each other are one range.
            string.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, heading, _, _ in
                headings.append(heading)
            }
        }
        let matches = headings.filter { range in
            if let current, current.location != NSNotFound {
                guard forward ? range.location > current.location : range.location < current.location else { return false }
            }
            return filter.isEmpty || string.substring(with: range).localizedCaseInsensitiveContains(filter)
        }
        return forward ? matches.first : matches.last
    }
}
