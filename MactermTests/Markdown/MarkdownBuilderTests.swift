import AppKit
@testable import Macterm
import Testing

@MainActor
struct MarkdownBuilderTests {
    static let document = URL(filePath: "/tmp/docs/README.md")

    static func fixture(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/\(name).md")
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func build(_ markdown: String, open: [String: Bool] = [:]) -> NSAttributedString {
        MarkdownBuilder(
            outline: MarkdownOutline(MarkdownParser.parse(markdown)),
            document: MarkdownBuilderTests.document,
            openSections: open
        ).build()
    }

    /// The text as it is, with no symbols and with one space for each tab.
    private func text(_ markdown: String) -> String {
        MarkdownTextView.plainText(of: build(markdown)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func attributes(of part: String, in text: NSAttributedString) throws -> [NSAttributedString.Key: Any] {
        let range = (text.string as NSString).range(of: part)
        try #require(range.location != NSNotFound, "no \(part)")
        return text.attributes(at: range.location, effectiveRange: nil)
    }

    // MARK: Real files

    @Test(arguments: ["macterm", "ghostty", "bubbletea", "uv", "fzf", "sample", "html"])
    func realFilesShowNoRawTags(_ name: String) throws {
        let source = try Self.fixture(name)
        let outline = MarkdownOutline(MarkdownParser.parse(source))
        let all = Dictionary(uniqueKeysWithValues: outline.sections.keys.map { ($0, true) })
        let text = MarkdownBuilder(outline: outline, document: MarkdownBuilderTests.document, openSections: all).build()
        #expect(text.length > 200)
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { font, range, _ in
            // In code, a tag is text.
            guard (font as? NSFont)?.isFixedPitch != true else { return }
            let part = (text.string as NSString).substring(with: range)
            #expect(part.firstMatch(of: /<\/?[A-Za-z][^>]*>|<!--/) == nil, "\(part)")
        }
    }

    // MARK: Text

    @Test
    func joinsLinesAndSpacesAsHTMLDoes() {
        #expect(text("one\ntwo   three") == "one two three")
        #expect(text("one  \ntwo") == "one\ntwo")
    }

    @Test
    func replacesEmojiNamesOutsideCode() {
        #expect(text("a :rocket: b :not_a_name: `:rocket:`") == "a 🚀 b :not_a_name: :rocket:")
    }

    @Test
    func hidesTagsWithNoTextAndKeepsTheTextOfUnknownTags() {
        #expect(text("a <blink>b</blink> <!-- c --> d") == "a b d")
        #expect(text("<script>x()</script>\n\n<style>p {}</style>\n\n<iframe src=\"x\">y</iframe>\n\nz") == "z")
        #expect(text("<p>a</p><svg><text>b</text></svg><select><option>c</option></select>") == "a")
    }

    @Test
    func styleInHTMLHasNoEffect() throws {
        let text = build("<p style=\"color: red; font-size: 40px\"><font color=\"red\">a</font></p>")
        let attributes = try attributes(of: "a", in: text)
        #expect(attributes[.foregroundColor] as? NSColor == .labelColor)
        #expect((attributes[.font] as? NSFont)?.pointSize == NSFont.preferredFont(forTextStyle: .body).pointSize + 1)
    }

    @Test
    func alignsAsTheHTMLSays() throws {
        for source in [
            "<p align=\"center\">a</p>",
            "<center>a</center>",
            "<h1 align=\"center\">a</h1>",
            "<div align=\"center\">\n\na\n\n</div>",
        ] {
            let style = try attributes(of: "a", in: build(source))[.paragraphStyle] as? NSParagraphStyle
            #expect(style?.alignment == .center, "\(source)")
        }
    }

    @Test
    func aParagraphInAHeadingStaysTheHeading() throws {
        let text = build("<h1>\n<p align=\"center\">Title</p>\n</h1>\n\ntext")
        #expect(try attributes(of: "Title", in: text)[.markdownHeading] as? Int == 1)
        #expect(try attributes(of: "text", in: text)[.markdownHeading] == nil)
    }

    @Test(arguments: ["#\n\ntext", "<h2></h2>\n<p>text</p>"])
    func aParagraphAfterAnEmptyHeadingIsNoHeading(_ source: String) throws {
        #expect(try attributes(of: "text", in: build(source))[.markdownHeading] == nil)
    }

    @Test
    func theMarkOfAParagraphInAHeadingDoesNothingElsewhere() {
        #expect(text("<div>x</div><p data-macterm-in-heading=\"\">y</p>") == "x\ny")
    }

    @Test(arguments: 1 ... 6)
    func eachHeadingKeepsItsParagraph(_ level: Int) throws {
        let found = try attributes(of: "Title", in: build("<h\(level) id=\"x\"><p align=\"center\">Title</p></h\(level)>"))
        #expect(found[.markdownHeading] as? Int == level)
        #expect((found[.paragraphStyle] as? NSParagraphStyle)?.alignment == .center)
        #expect((found[.markdownAnchors] as? MarkdownNames)?.names.contains("x") == true)
    }

    @Test
    func aKeyIsMonospaced() throws {
        #expect(try (attributes(of: "Esc", in: build("<kbd>Esc</kbd>"))[.font] as? NSFont)?.isFixedPitch == true)
    }

    @Test
    func aStartNumberInAFileCannotBeTooLarge() {
        #expect(text("<ol start=\"9223372036854775807\"><li>a</li><li>b</li></ol>").contains("b"))
    }

    @Test(arguments: ["- a\n- <details><summary>More</summary>in</details>", "> <details><summary>More</summary>in</details>"])
    func aSectionKeepsTheSpaceAfterIt(_ source: String) throws {
        let builder = MarkdownBuilder(outline: MarkdownOutline(MarkdownParser.parse(source)), document: MarkdownBuilderTests.document)
        func space(_ text: NSAttributedString) -> CGFloat? {
            (text.attribute(.paragraphStyle, at: text.length - 1, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing
        }
        let before = space(builder.build())
        #expect(try space(#require(builder.setOpen(true, section: "0#More"))) == before)
        #expect(try space(#require(builder.setOpen(false, section: "0#More"))) == before)
    }

    @Test
    func inlineCodeAndKeysHaveABackground() throws {
        let text = build("`code` <kbd>K</kbd>")
        #expect(try attributes(of: "code", in: text)[.backgroundColor] != nil)
        #expect(try attributes(of: "code", in: text)[.markdownKeyCap] == nil)
        #expect(try attributes(of: "K", in: text)[.markdownKeyCap] != nil)
    }

    @Test
    func frontMatterIsCode() throws {
        let text = build("---\ntitle: a\n---\n\nb")
        #expect(try (attributes(of: "title", in: text)[.font] as? NSFont)?.isFixedPitch == true)
        #expect(!text.string.contains("---"))
        #expect(MarkdownParser.frontMatterAsCode("---\r\ntitle: a\r\n---\r\nb").hasPrefix("~~~"))
        // A line at the top is a line.
        #expect(MarkdownParser.frontMatterAsCode("---\n\ntext\n\n---") == "---\n\ntext\n\n---")
    }

    // MARK: Headings and anchors

    @Test
    func headingsHaveLevelsAndAnchors() throws {
        let text = build("# One\n\n## It's *two*!\n\n## It's two\n\n<a name=\"here\"></a>\n\nend")
        #expect(try attributes(of: "One", in: text)[.markdownHeading] as? Int == 1)
        #expect(try (attributes(of: "One", in: text)[.markdownAnchors] as? MarkdownNames)?.names == ["one"])
        #expect(try (attributes(of: "It's", in: text)[.markdownAnchors] as? MarkdownNames)?.names == ["its-two"])
        #expect(try (attributes(of: "end", in: text)[.markdownAnchors] as? MarkdownNames)?.names == ["here"])
        let anchors = MarkdownOutline(MarkdownParser.parse("## a\n\n## a\n\n## a")).headingAnchors.values.sorted()
        #expect(anchors == ["a", "a-1", "a-2"])
    }

    @Test
    func footnotesLinkToTheirText() throws {
        let text = build("a[^1]\n\n[^1]: The note.")
        #expect(try attributes(of: "1", in: text)[.link] as? String == "#fn-1")
        #expect(try (attributes(of: "The note", in: text)[.markdownAnchors] as? MarkdownNames)?.names == ["fn-1"])
        #expect(!text.string.contains("↩"))
    }

    // MARK: Lists, quotes and tables

    @Test
    func listsHaveMarkers() {
        #expect(text("- a\n- b\n\n3. c\n4. d") == "• a\n• b\n3. c\n4. d")
        #expect(text("- a\n  - b") == "• a\n◦ b")
        #expect(text("- ```\n  code\n  ```").contains("code"))
    }

    @Test
    func tasksAreSymbolsInPlaceOfTheBullet() {
        let built = build("- [x] done\n- [ ] open")
        #expect(!built.string.contains("•"))
        var labels: [String?] = []
        built.enumerateAttribute(.attachment, in: NSRange(location: 0, length: built.length)) { value, _, _ in
            if let value = value as? NSTextAttachment { labels.append(value.image?.accessibilityDescription) }
        }
        #expect(labels == ["Done", "Not Done"])
    }

    @Test
    func alertsShowTheirName() throws {
        let text = build("> [!WARNING]\n> Take care.")
        #expect(text.string.contains("Warning\nTake care."))
        #expect(!text.string.contains("[!"))
        let style = try attributes(of: "Take", in: text)[.paragraphStyle] as? NSParagraphStyle
        #expect((style?.textBlocks.first as? MarkdownBlock)?.backdrop == .fill)
    }

    @Test
    func aQuoteThatOnlyLooksLikeAnAlertStaysAQuote() {
        #expect(text("> [!WARNING] now") == "[!WARNING] now")
        #expect(text("> [!OTHER]\n> a") == "[!OTHER] a")
    }

    @Test
    func tableCellsHaveTheirPlaces() throws {
        let table = try #require(MarkdownParser.parse("""
        <table>
        <tr><th rowspan="2">a</th><th colspan="2">b</th></tr>
        <tr><td>c</td><td>d</td></tr>
        <tr><td>e</td><td>f</td><td>g</td></tr>
        </table>
        """).first("table"))
        let grid = MarkdownTableGrid(table)
        #expect(grid.rows == 3)
        #expect(grid.columns == 3)
        let places = grid.cells.map { "\($0.node.plain)\($0.row)\($0.column)\($0.rowSpan)\($0.columnSpan)" }
        #expect(places == ["a0021", "b0112", "c1111", "d1211", "e2011", "f2111", "g2211"])
    }

    @Test
    func aSpanInAFileCannotBeTooLarge() throws {
        let table = try #require(MarkdownParser.parse("<table><tr><td colspan=\"999999999\" rowspan=\"999999999\">a</td></tr></table>")
            .first("table"))
        let grid = MarkdownTableGrid(table)
        #expect(grid.columns == 100)
        #expect(grid.cells.first?.rowSpan == 1)
    }

    @Test
    func tablesKeepTheAlignmentOfMarkdown() throws {
        let style = try attributes(of: "x", in: build("| a | b |\n| --- | ---: |\n| y | x |"))[.paragraphStyle] as? NSParagraphStyle
        #expect(style?.alignment == .right)
    }

    // MARK: Sections

    @Test
    func aSectionShowsItsTextOnlyWhenItIsOpen() throws {
        let source = "<details>\n<summary>More</summary>\n\nin **it**\n\n</details>\n\nafter"
        #expect(text(source) == "More\nafter")
        #expect(text(source.replacing("<details>", with: "<details open>")) == "More\nin it\nafter")
        let outline = MarkdownOutline(MarkdownParser.parse(source))
        let key = try #require(outline.sections.keys.first)
        let builder = MarkdownBuilder(outline: outline, document: MarkdownBuilderTests.document)
        _ = builder.build()
        #expect(!builder.isOpen(key))
        let opened = try #require(builder.setOpen(true, section: key))
        #expect(opened.string.hasSuffix("More\nin it\n"))
        #expect(builder.isOpen(key))
    }

    @Test
    func anAnchorKnowsTheSectionsAroundIt() {
        let outline = MarkdownOutline(MarkdownParser.parse("""
        <details><summary>a</summary>

        <details><summary>b</summary>

        ## In

        </details>
        </details>
        """))
        #expect(outline.sectionsOfAnchor["in"] == ["0#a", "0#b"])
    }

    // MARK: Images and videos

    @Test
    func imagesAndVideosCopyAsTheirAltTextAndFileName() {
        #expect(text("![A cat](cat.png)") == "A cat")
        #expect(text("<picture><source srcset=\"dark.png\"><img alt=\"Logo\" src=\"a.png\"></picture>") == "Logo")
        #expect(text("<video src=\"media/clip.mp4\"></video>") == "clip.mp4")
    }
}
