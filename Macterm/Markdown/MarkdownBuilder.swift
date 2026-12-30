import AppKit

/// The tree of a Markdown document as one attributed string, with system text
/// styles, system colors and SF Symbols only (design 019 §1 and §4).
///
/// The builder stays after the first build: it builds one `<details>` section
/// again when the user opens or closes it (`section(_:)`).
@MainActor
final class MarkdownBuilder {
    /// How the text at one place of the tree looks. Each element changes its
    /// own copy for what is in it.
    private struct Style {
        var size: CGFloat
        var weight = NSFont.Weight.regular
        var isItalic = false
        var isMonospaced = false
        /// The spaces and the lines stay as they are (`<pre>`).
        var isPreformatted = false
        var isInlineCode = false
        var isKey = false
        var isStruck = false
        var isUnderlined = false
        var color = NSColor.labelColor
        var link: String?
        var baseline: CGFloat = 0
        var blocks: [NSTextBlock] = []
        var lists: [NSTextList] = []
        var indent: CGFloat = 0
        var alignment = NSTextAlignment.natural
        var spacingBefore: CGFloat = 0
        var spacing: CGFloat = 8
        var heading: Int?
        var sections: [String] = []
    }

    /// One `<details>`, as the builder found it.
    private struct Section {
        let node: MarkdownNode
        let style: Style
        let marker: NSAttributedString?
    }

    /// The scheme of the link on the summary of a section.
    nonisolated static let sectionScheme = "macterm-details:"

    let scale: CGFloat
    private let outline: MarkdownOutline
    /// The sections that the user opened or closed, by key. The others follow
    /// the `open` attribute.
    private(set) var openSections: [String: Bool]

    private var sections: [String: Section] = [:]
    /// The space after a section that ends a list or a quote. The element
    /// around it set it, so a new text of the section needs it again.
    private var spacingAfterSections: [String: CGFloat] = [:]
    private var output = NSMutableAttributedString()
    /// The open paragraph.
    private var line = NSMutableAttributedString()
    /// The bullet, the number or the symbol of the list item that starts.
    private var marker: NSAttributedString?
    /// Anchors that wait for the next character.
    private var pendingAnchors: [String] = []

    /// The file of the document. Images and videos are relative to it.
    private let document: URL
    /// Cells of the text before, for the same images and videos: a new text
    /// of the same file keeps a video playing and an image loaded.
    private var reusable: [MarkdownMediaCell]
    /// Reads the images and videos of a document on a host.
    var files: RemoteFileReader?

    init(
        outline: MarkdownOutline,
        document: URL,
        scale: CGFloat = 1,
        openSections: [String: Bool] = [:],
        reusing cells: [MarkdownMediaCell] = []
    ) {
        self.outline = outline
        self.document = document
        self.scale = scale
        self.openSections = openSections
        reusable = cells
    }

    func build() -> NSAttributedString {
        let style = Style(size: size(of: .body))
        defer { reusable = [] }
        return collect {
            walk(outline.root, style)
            endParagraph(style)
        }
    }

    // MARK: Sections

    func isOpen(_ key: String) -> Bool {
        openSections[key] ?? (outline.sections[key]?.attributes["open"] != nil)
    }

    /// Opens or closes a section. Returns its new text, the summary included,
    /// or nil when the section is not in the text.
    func setOpen(_ isOpen: Bool, section key: String) -> NSAttributedString? {
        openSections[key] = isOpen
        guard let section = sections[key] else { return nil }
        marker = section.marker
        return collect {
            if let anchor = section.node.attributes["id"] { pendingAnchors.append(anchor) }
            details(section.node, key: key, section.style)
            if let spacing = spacingAfterSections[key] { setLastSpacing(spacing, from: 0, in: section.style) }
        }
    }

    private func collect(_ body: () -> Void) -> NSAttributedString {
        output = NSMutableAttributedString()
        line = NSMutableAttributedString()
        pendingAnchors = []
        body()
        defer { output = NSMutableAttributedString() }
        return output
    }

    private func details(_ node: MarkdownNode, key: String, _ outer: Style) {
        sections[key] = Section(node: node, style: outer, marker: marker)
        let isOpen = isOpen(key)
        var style = outer
        style.sections.append(key)
        var title = style
        title.weight = .medium
        let state = isOpen
            ? String(
                localized: "markdown.section.open",
                defaultValue: "Open",
                comment: "State of a section in a Markdown document that can open and close"
            )
            : String(
                localized: "markdown.section.closed",
                defaultValue: "Closed",
                comment: "State of a section in a Markdown document that can open and close"
            )
        let chevron = symbol(
            isOpen ? "chevron.down" : "chevron.right",
            .secondaryLabelColor,
            size: size(of: .body) * 0.8,
            label: state
        )
        append(chevron)
        // The two symbols have different widths. The space after them makes up
        // for it, so that the title does not move.
        var space = attributes(title)
        space[.kern] = size(of: .body) * 0.9 - chevron.size().width
        line.append(NSAttributedString(string: "\u{2002}", attributes: space))
        if let summary = node.children.first(where: { $0.tag == "summary" }) {
            walk(summary.children, title)
        } else {
            add(String(localized: "Details", comment: "Title of a section in a Markdown document that has no title"), title)
        }
        line.addAttributes(
            [.link: Self.sectionScheme + key, .foregroundColor: NSColor.labelColor],
            range: NSRange(location: 0, length: line.length)
        )
        endParagraph(title)
        guard isOpen else { return }
        style.indent += 18 * scale
        walk(node.children.filter { $0.tag != "summary" }, style)
        endParagraph(style)
    }

    // MARK: Text

    private func size(of textStyle: NSFont.TextStyle) -> CGFloat {
        (NSFont.preferredFont(forTextStyle: textStyle).pointSize + 1) * scale
    }

    private func font(_ style: Style) -> NSFont {
        let font = style.isMonospaced
            ? NSFont.monospacedSystemFont(ofSize: style.size * 0.92, weight: style.weight)
            : NSFont.systemFont(ofSize: style.size, weight: style.weight)
        return style.isItalic ? NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) : font
    }

    private func attributes(_ style: Style) -> [NSAttributedString.Key: Any] {
        var result: [NSAttributedString.Key: Any] = [.font: font(style), .foregroundColor: style.color]
        if let link = style.link {
            result[.link] = link
            result[.foregroundColor] = NSColor.linkColor
        }
        if style.isStruck { result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if style.isUnderlined { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if style.baseline != 0 { result[.baselineOffset] = style.baseline }
        if style.isInlineCode { result[.backgroundColor] = NSColor.quaternarySystemFill }
        if style.isKey {
            result[.backgroundColor] = NSColor.tertiarySystemFill
            result[.markdownKeyCap] = true
        }
        return result
    }

    private func add(_ text: String, _ style: Style) {
        if style.isPreformatted {
            append(NSAttributedString(string: text, attributes: attributes(style)))
            return
        }
        var text = Self.collapseSpaces(style.isMonospaced ? text : MarkdownEmoji.replaceNames(in: text))
        if text.hasPrefix(" "), line.length == 0 || " \t\u{2028}".contains(line.string.last ?? " ") { text.removeFirst() }
        guard !text.isEmpty else { return }
        let piece = NSMutableAttributedString(string: text, attributes: attributes(style))
        if style.isInlineCode || style.isKey {
            // Room for the round background, with no spaces in copied text.
            Self.addSpaceAfterLastCharacter(of: piece)
            Self.addSpaceAfterLastCharacter(of: line)
        }
        append(piece)
    }

    private static func addSpaceAfterLastCharacter(of text: NSMutableAttributedString) {
        guard text.length > 0 else { return }
        text.addAttribute(.kern, value: 3, range: (text.string as NSString).rangeOfComposedCharacterSequence(at: text.length - 1))
    }

    private func append(_ piece: NSAttributedString) {
        let start = line.length
        line.append(piece)
        guard piece.length > 0, !pendingAnchors.isEmpty else { return }
        line.addAttribute(.markdownAnchors, value: MarkdownNames(pendingAnchors), range: NSRange(location: start, length: 1))
        pendingAnchors = []
    }

    /// Each run of spaces and line ends as one space, as HTML does.
    static func collapseSpaces(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        var lastIsSpace = false
        for scalar in text.unicodeScalars {
            let isSpace = scalar == " " || scalar == "\n" || scalar == "\t" || scalar == "\r"
            if !isSpace { result.append(scalar) } else if !lastIsSpace { result.append(" ") }
            lastIsSpace = isSpace
        }
        return String(result)
    }

    private func removeSpacesAtEnd() {
        while line.string.hasSuffix(" ") {
            line.deleteCharacters(in: NSRange(location: line.length - 1, length: 1))
        }
    }

    /// Ends the open paragraph. With no text in it, it does nothing.
    private func endParagraph(_ style: Style) {
        if !style.isPreformatted { removeSpacesAtEnd() }
        guard line.length > 0 else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = (style.isPreformatted ? 2 : 3) * scale
        paragraph.paragraphSpacing = style.spacing * scale
        paragraph.paragraphSpacingBefore = output.length == 0 ? 0 : style.spacingBefore * scale
        paragraph.alignment = style.alignment
        paragraph.textBlocks = style.blocks
        paragraph.textLists = style.lists
        paragraph.headIndent = style.indent
        paragraph.firstLineHeadIndent = style.indent
        if let marker, !style.lists.isEmpty {
            let start = NSMutableAttributedString(string: "\t", attributes: attributes(style))
            start.append(marker)
            start.append(NSAttributedString(string: "\t", attributes: attributes(style)))
            line.insert(start, at: 0)
            paragraph.firstLineHeadIndent = 0
            paragraph.tabStops = [
                NSTextTab(textAlignment: .right, location: style.indent - 7 * scale),
                NSTextTab(textAlignment: .left, location: style.indent),
            ]
            self.marker = nil
        }
        line.append(NSAttributedString(string: "\n", attributes: [.font: font(style)]))
        let all = NSRange(location: 0, length: line.length)
        line.addAttribute(.paragraphStyle, value: paragraph, range: all)
        if let heading = style.heading { line.addAttribute(.markdownHeading, value: heading, range: all) }
        if !style.sections.isEmpty { line.addAttribute(.markdownSections, value: MarkdownNames(style.sections), range: all) }
        output.append(line)
        line = NSMutableAttributedString()
    }

    /// The item's marker on a line of its own, when no text comes after it:
    /// an empty item, or one that starts with a code block or a table.
    private func endMarker(_ style: Style) {
        guard marker != nil, !style.lists.isEmpty else { return }
        addEmptyText(style)
        endParagraph(style)
    }

    /// A character with no shape, because a paragraph needs one.
    private func addEmptyText(_ style: Style) {
        append(NSAttributedString(string: "\u{00A0}", attributes: attributes(style)))
    }

    private func symbol(
        _ name: String,
        _ color: NSColor,
        size: CGFloat,
        label: String,
        isFilled: Bool = false
    ) -> NSAttributedString {
        let colors = isFilled ? NSImage.SymbolConfiguration(paletteColors: [.white, color]) : .init(hierarchicalColor: color)
        let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(colors)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: label)?.withSymbolConfiguration(configuration) else {
            return NSAttributedString()
        }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -size * 0.17, width: image.size.width, height: image.size.height)
        return NSAttributedString(attachment: attachment)
    }

    /// Sets the space after the last paragraph since `start`, at the end of an
    /// element with the style `outer` around it.
    private func setLastSpacing(_ spacing: CGFloat, from start: Int, in outer: Style) {
        guard output.length > start else { return }
        let last = (output.string as NSString).paragraphRange(for: NSRange(location: output.length - 1, length: 0))
        guard let current = output.attribute(.paragraphStyle, at: last.location, effectiveRange: nil) as? NSParagraphStyle,
              let changed = current.mutableCopy() as? NSMutableParagraphStyle
        else { return }
        changed.paragraphSpacing = spacing * scale
        output.addAttribute(.paragraphStyle, value: changed, range: last)
        let keys = (output.attribute(.markdownSections, at: last.location, effectiveRange: nil) as? MarkdownNames)?.names ?? []
        for key in keys where !outer.sections.contains(key) {
            spacingAfterSections[key] = spacing
        }
    }

    // MARK: Elements

    private func walk(_ nodes: [MarkdownNode], _ style: Style) {
        for node in nodes {
            walk(node, style)
        }
    }

    /// The element as paragraphs of its own.
    private func block(_ node: MarkdownNode, outer: Style, _ style: Style) {
        endParagraph(outer)
        walk(node.children, style)
        endParagraph(style)
    }

    private func walk(_ node: MarkdownNode, _ outer: Style) {
        guard node.tag != MarkdownNode.textTag else { return add(node.text, outer) }
        guard !Self.hidden.contains(node.tag) else { return }
        var style = outer
        if let anchor = node.attributes["id"] ?? node.attributes["name"] { pendingAnchors.append(anchor) }
        if let alignment = Self.alignments[node.attributes["align"]?.lowercased() ?? ""] { style.alignment = alignment }
        if node.tag == "p", let video = Self.gitHubVideo(node) { return self.video(video, outer: outer, style) }
        if Self.blocks.contains(node.tag) { return block(node, outer: outer, style) }
        switch node.tag {
        case "h1",
             "h2",
             "h3",
             "h4",
             "h5",
             "h6":
            heading(node, outer: outer, style)
        case "center":
            style.alignment = .center
            block(node, outer: outer, style)
        case "section" where node.attributes["class"] == "footnotes":
            footnotes(node, outer: outer, style)
        case "section": block(node, outer: outer, style)
        case "ul",
             "ol":
            list(node, outer: outer, style)
        case "blockquote": quote(node, outer: outer, style)
        case "pre": code(node, outer: outer, style)
        case "hr":
            endParagraph(outer)
            rule(style)
        case "table":
            endParagraph(outer)
            endMarker(outer)
            table(node, style)
        case "details":
            endParagraph(outer)
            guard let key = outline.keys[ObjectIdentifier(node)] else { return }
            details(node, key: key, style)
        case "br":
            removeSpacesAtEnd()
            append(NSAttributedString(string: "\u{2028}", attributes: attributes(style)))
        case "img": image(node, style)
        case "video": video(node, outer: outer, style)
        case "input": checkbox(node, style)
        default: inline(node, style)
        }
    }

    /// An element in a line of text. The tag of an unknown element goes away,
    /// and its text stays.
    private func inline(_ node: MarkdownNode, _ outer: Style) {
        var style = outer
        switch node.tag {
        case "strong",
             "b": style.weight = .semibold
        case "em",
             "i",
             "cite",
             "dfn",
             "var": style.isItalic = true
        case "del",
             "s",
             "strike": style.isStruck = true
        case "ins",
             "u": style.isUnderlined = true
        case "code",
             "tt",
             "samp":
            style.isMonospaced = true
            style.isInlineCode = !style.isPreformatted
        case "kbd":
            style.isKey = true
            style.isMonospaced = true
        case "sup":
            style.baseline += style.size * 0.35
            style.size *= 0.75
        case "sub":
            style.baseline -= style.size * 0.15
            style.size *= 0.75
        case "a":
            // The link back from a footnote: the number is the one link.
            if node.attributes["class"]?.contains("footnote-backref") == true { return }
            style.link = node.attributes["href"] ?? style.link
        default: break
        }
        walk(node.children, style)
    }

    /// Elements that show nothing, with no text.
    private static let hidden: Set<String> = [
        "script", "style", "head", "title", "iframe", "object", "embed", "template", "noscript",
        "select", "textarea", "button", "svg", "math", "audio", "canvas",
    ]

    /// Elements that are paragraphs with no look of their own.
    private static let blocks: Set<String> = [
        "p", "div", "article", "header", "footer", "main", "nav", "aside", "figure", "figcaption",
        "address", "dl", "dt", "dd", "fieldset", "form", "summary", "li", "caption",
    ]

    private static let alignments: [String: NSTextAlignment] = ["left": .left, "center": .center, "right": .right]

    private func heading(_ node: MarkdownNode, outer: Style, _ style: Style) {
        guard let level = node.tag.last.flatMap({ Int(String($0)) }) else { return }
        var style = style
        let sizes = [size(of: .largeTitle), size(of: .title1), size(of: .title2), size(of: .title3)]
        style.size = level <= sizes.count ? sizes[level - 1] : size(of: .body)
        style.weight = level == 1 ? .bold : .semibold
        if level == 6 { style.color = .secondaryLabelColor }
        style.spacingBefore = [0, 18, 14, 10, 8, 8][level - 1]
        style.spacing = [10, 8, 6, 6, 4, 4][level - 1]
        style.heading = level
        endParagraph(outer)
        if let anchor = outline.headingAnchors[ObjectIdentifier(node)] { pendingAnchors.append(anchor) }
        block(node, outer: outer, style)
    }

    private func list(_ node: MarkdownNode, outer: Style, _ style: Style) {
        endParagraph(outer)
        endMarker(outer)
        var style = style
        let start = output.length
        let isOrdered = node.tag == "ol"
        let format: NSTextList.MarkerFormat = isOrdered ? .decimal : (style.lists.count.isMultiple(of: 2) ? .disc : .circle)
        let list = NSTextList(markerFormat: format, options: 0)
        // The limit is the one of Markdown: nine digits.
        list.startingItemNumber = Int(node.attributes["start"] ?? "").map { min(max($0, -999_999_999), 999_999_999) } ?? 1
        style.lists.append(list)
        style.indent += 24 * scale
        style.spacing = 3
        var number = list.startingItemNumber
        for child in node.children {
            guard child.tag == "li" else {
                // HTML with a list directly in a list.
                walk(child, style)
                continue
            }
            var markerStyle = style
            markerStyle.weight = .regular
            markerStyle.color = .secondaryLabelColor
            markerStyle.link = nil
            marker = NSAttributedString(
                string: list.marker(forItemNumber: number) + (isOrdered ? "." : ""),
                attributes: attributes(markerStyle)
            )
            if let anchor = child.attributes["id"] { pendingAnchors.append(anchor) }
            walk(child.children, style)
            endParagraph(style)
            endMarker(style)
            marker = nil
            number += 1
        }
        if style.lists.count == 1 { setLastSpacing(outer.spacing + 2, from: start, in: outer) }
    }

    /// The check box of a task: a symbol in place of the item's bullet, as in
    /// Reminders. Any other form field shows nothing.
    private func checkbox(_ node: MarkdownNode, _ style: Style) {
        guard node.attributes["type"]?.lowercased() == "checkbox", !style.lists.isEmpty else { return }
        let isDone = node.attributes["checked"] != nil
        marker = symbol(
            isDone ? "checkmark.circle.fill" : "circle",
            isDone ? .controlAccentColor : .tertiaryLabelColor,
            size: style.size * 1.05,
            label: isDone
                ? String(localized: "markdown.task.done", defaultValue: "Done", comment: "State of a task in a Markdown document")
                : String(localized: "markdown.task.open", defaultValue: "Not Done", comment: "State of a task in a Markdown document"),
            isFilled: isDone
        )
    }

    /// A block that starts at the indent of the list or the section that it
    /// is in. In the block, the indent starts again at 0.
    private func addBlock(_ backdrop: MarkdownBlock.Backdrop, to style: inout Style) {
        let block = MarkdownBlock(backdrop, scale: scale)
        block.setWidth(style.indent, type: .absoluteValueType, for: .margin, edge: .minX)
        block.setWidth(4 * scale, type: .absoluteValueType, for: .margin, edge: .minY)
        block.setWidth(12 * scale, type: .absoluteValueType, for: .margin, edge: .maxY)
        style.indent = 0
        style.lists = []
        style.blocks.append(block)
    }

    private func code(_ node: MarkdownNode, outer: Style, _ style: Style) {
        endParagraph(outer)
        endMarker(outer)
        var style = style
        style.isPreformatted = true
        style.isMonospaced = true
        style.alignment = .natural
        style.spacing = 0
        addBlock(.fill, to: &style)
        var text = node.plain
        while text.hasSuffix("\n") {
            text.removeLast()
        }
        add(text, style)
        if let language = MarkdownCode.language(of: node) {
            let block = MarkdownCodeBlock(MarkdownCode(language: language, text: line.string))
            line.addAttribute(.markdownCode, value: block, range: NSRange(location: 0, length: line.length))
        }
        endParagraph(style)
    }

    private func rule(_ style: Style) {
        var style = style
        style.blocks.append(MarkdownBlock(.rule, scale: scale))
        style.spacing = 4
        addEmptyText(style)
        endParagraph(style)
    }

    private func footnotes(_ node: MarkdownNode, outer: Style, _ style: Style) {
        endParagraph(outer)
        rule(outer)
        var style = style
        style.size *= 0.9
        style.color = .secondaryLabelColor
        block(node, outer: outer, style)
    }

    // MARK: Quotes and alerts

    private struct Alert {
        let symbol: String
        let color: NSColor
        let title: String
    }

    private static func alert(_ name: Substring) -> Alert? {
        switch name.uppercased() {
        case "NOTE":
            Alert(
                symbol: "info.circle.fill",
                color: .systemBlue,
                title: String(localized: "markdown.alert.note", defaultValue: "Note", comment: "Title of an alert in a Markdown document")
            )
        case "TIP":
            Alert(
                symbol: "lightbulb.fill",
                color: .systemGreen,
                title: String(localized: "markdown.alert.tip", defaultValue: "Tip", comment: "Title of an alert in a Markdown document")
            )
        case "IMPORTANT":
            Alert(
                symbol: "exclamationmark.bubble.fill",
                color: .systemPurple,
                title: String(
                    localized: "markdown.alert.important",
                    defaultValue: "Important",
                    comment: "Title of an alert in a Markdown document"
                )
            )
        case "WARNING":
            Alert(
                symbol: "exclamationmark.triangle.fill",
                color: .systemOrange,
                title: String(
                    localized: "markdown.alert.warning",
                    defaultValue: "Warning",
                    comment: "Title of an alert in a Markdown document"
                )
            )
        case "CAUTION":
            Alert(
                symbol: "exclamationmark.octagon.fill",
                color: .systemRed,
                title: String(
                    localized: "markdown.alert.caution",
                    defaultValue: "Caution",
                    comment: "Title of an alert in a Markdown document"
                )
            )
        default: nil
        }
    }

    private func quote(_ node: MarkdownNode, outer: Style, _ style: Style) {
        endParagraph(outer)
        endMarker(outer)
        let start = output.length
        var style = style
        // An alert is a quote whose first line is only `[!NOTE]`.
        if let first = node.children.first(where: { $0.tag != MarkdownNode.textTag }), first.tag == "p",
           let text = first.children.first, text.tag == MarkdownNode.textTag,
           let match = text.text.prefixMatch(of: /\s*\[!([A-Za-z]+)\][ \t]*(\n|$)/),
           let alert = Self.alert(match.1)
        {
            addBlock(.fill, to: &style)
            var title = style
            title.weight = .semibold
            title.spacing = 4
            // The name comes after the symbol, so VoiceOver skips the symbol.
            line.append(symbol(alert.symbol, alert.color, size: style.size, label: "", isFilled: alert.symbol != "lightbulb.fill"))
            line.append(NSAttributedString(string: "\u{2002}", attributes: attributes(title)))
            add(alert.title, title)
            endParagraph(title)
            let rest = MarkdownNode(tag: MarkdownNode.textTag, text: String(text.text[match.range.upperBound...]))
            walk([rest] + first.children.dropFirst(), style)
            endParagraph(style)
            walk(node.children.filter { $0 !== first }, style)
        } else {
            addBlock(.bar, to: &style)
            style.color = .secondaryLabelColor
            walk(node.children, style)
        }
        endParagraph(style)
        // The last paragraph has no space after it in the block.
        setLastSpacing(0, from: start, in: outer)
    }

    // MARK: Tables

    private func table(_ node: MarkdownNode, _ outer: Style) {
        for caption in node.children where caption.tag == "caption" {
            walk(caption, outer)
        }
        let grid = MarkdownTableGrid(node)
        guard grid.columns > 0 else { return }
        let shares = grid.columnShares
        let table = MarkdownTable(shares: shares)
        table.setWidth(outer.indent, type: .absoluteValueType, for: .margin, edge: .minX)
        let total = shares.reduce(0, +)
        for cell in grid.cells {
            let block = NSTextTableBlock(
                table: table, startingRow: cell.row, rowSpan: cell.rowSpan, startingColumn: cell.column, columnSpan: cell.columnSpan
            )
            block.setWidth(6 * scale, type: .absoluteValueType, for: .padding)
            block.setWidth(16 * scale, type: .absoluteValueType, for: .padding, edge: .maxX)
            if cell.row + cell.rowSpan < grid.rows {
                block.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                block.setBorderColor(.separatorColor)
            }
            block.verticalAlignment = .topAlignment
            // For the text that a user copies. In the view, the table gives its
            // columns their width.
            let share = shares[cell.column ..< cell.column + cell.columnSpan].reduce(0, +)
            block.setValue(share / total * 100, type: .percentageValueType, for: .width)
            var style = outer
            style.indent = 0
            style.lists = []
            style.blocks.append(block)
            style.spacing = 0
            style.alignment = Self.alignments[cell.node.attributes["align"]?.lowercased() ?? ""] ?? .natural
            if cell.node.tag == "th" {
                style.weight = .semibold
                style.color = .secondaryLabelColor
            }
            let start = output.length
            walk(cell.node.children, style)
            endParagraph(style)
            if output.length == start {
                addEmptyText(style)
                endParagraph(style)
            }
        }
        // A table needs a paragraph after it, so that the next table or block
        // does not join it. It is also the space under the table.
        var after = outer
        after.size = 4 * scale
        after.spacing = 4
        addEmptyText(after)
        endParagraph(after)
    }

    // MARK: Images and videos

    /// An image, or its alt text when the viewer does not load its source.
    private func image(_ node: MarkdownNode, _ style: Style) {
        let alt = node.attributes["alt"] ?? ""
        guard let src = node.attributes["src"], let source = MarkdownMedia.Source(src, from: document) else { return add(alt, style) }
        let media = MarkdownMedia(
            kind: .image,
            source: source,
            label: alt,
            width: MarkdownMedia.number(node.attributes["width"]),
            height: MarkdownMedia.number(node.attributes["height"])
        )
        append(cell(media, style))
    }

    /// A video, in a paragraph of its own. Its label is its file name,
    /// because a video has no alt text. A video with no source that the
    /// viewer loads shows the text in it.
    private func video(_ node: MarkdownNode, outer: Style, _ style: Style) {
        /// libxml2 puts a `<source>` in the one before it, because the tag has
        /// no end.
        func sources(in node: MarkdownNode) -> [String?] {
            node.children.filter { $0.tag == "source" }.flatMap { [$0.attributes["src"]] + sources(in: $0) }
        }
        let sources = ([node.attributes["src"]] + sources(in: node))
            .compactMap { $0.flatMap { MarkdownMedia.Source($0, from: document) } }
        // A `<source>` that AVFoundation can play comes first.
        let media = sources.map { source in
            MarkdownMedia(
                kind: .video(loops: node.attributes["loop"] != nil, autoplays: node.attributes["autoplay"] != nil),
                source: source,
                label: node.attributes["data-macterm-label"] ?? source.url.lastPathComponent,
                width: MarkdownMedia.number(node.attributes["width"]),
                height: MarkdownMedia.number(node.attributes["height"])
            )
        }
        guard let media = media.first(where: \.playsInText) ?? media.first else {
            return block(node, outer: outer, style)
        }
        endParagraph(outer)
        append(cell(media, style))
        endParagraph(style)
    }

    /// A paragraph that is only a link to a video that GitHub keeps, as
    /// GitHub writes a video: the link becomes the video. Its label is the
    /// link, which shows when the video does not load (a private one).
    private static func gitHubVideo(_ node: MarkdownNode) -> MarkdownNode? {
        let parts = node.children.filter { !($0.tag == MarkdownNode.textTag && $0.text.allSatisfy(\.isWhitespace)) }
        guard parts.count == 1, parts[0].tag == "a", let href = parts[0].attributes["href"],
              parts[0].plain.trimmingCharacters(in: .whitespaces) == href,
              let url = URL(string: href), MarkdownMedia.isGitHubVideo(url)
        else { return nil }
        return MarkdownNode(tag: "video", attributes: ["src": href, "controls": "", "data-macterm-label": href])
    }

    /// The size of the font of a label in the text (`markdownMediaLabel`):
    /// so small that it adds no height to its line.
    static let labelFontSize: CGFloat = 0.01

    private func cell(_ media: MarkdownMedia, _ style: Style) -> NSAttributedString {
        let cell: MarkdownMediaCell
        // A local image is read again, because a reload can come from a new
        // image.
        if !(media.kind == .image && media.source.url.isFileURL), let index = reusable.firstIndex(where: { $0.media == media }) {
            cell = reusable.remove(at: index)
            cell.scale = scale
            cell.labelAttributes = attributes(style)
        } else {
            cell = MarkdownMediaCell(media, scale: scale, labelAttributes: attributes(style))
            cell.files = files
        }
        cell.isInTable = style.blocks.contains { $0 is NSTextTableBlock }
        cell.table = nil
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        let text = NSMutableAttributedString(attachment: attachment)
        text.addAttributes(attributes(style), range: NSRange(location: 0, length: text.length))
        // The label follows the cell as text with no glyph, so that Find and
        // VoiceOver read it (issue 1043). It is one line, as the cell draws it.
        // A space at its end would remove the space before the next word.
        let label = media.label.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if !label.isEmpty {
            var hidden = attributes(style)
            hidden[.markdownMediaLabel] = true
            // A font of the text size would make the line deeper by its
            // descent, also with no glyph.
            hidden[.font] = NSFont.systemFont(ofSize: Self.labelFontSize)
            text.append(NSAttributedString(string: label, attributes: hidden))
        }
        return text
    }
}
