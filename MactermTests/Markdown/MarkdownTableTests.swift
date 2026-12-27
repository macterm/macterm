import AppKit
@testable import Macterm
import Testing

/// The width of the columns of a table (issue 1239).
@MainActor
struct MarkdownTableTests {
    private static let document = URL(filePath: "/tmp/a.md")
    private static let settings = """
    Before the table, a paragraph that is long enough to wrap at the edge of a narrow pane.

    | Setting | Default | What it does | File |
    | --- | --- | --- | --- |
    | `scrollback` | 10000 | The number of lines that the terminal keeps for each pane | /Users/someone/Library/configuration.yaml |
    | **transparency** | none | See https://example.com/documentation/transparency for the values | ~/.config/macterm |

    After the table, a paragraph that is long enough to wrap at the edge of a narrow pane.
    """

    /// The text in a pane of a width, with its layout.
    private func show(_ source: String, width: CGFloat, scale: CGFloat = 1, isLaidOut: Bool = true) throws -> MarkdownTextView {
        let outline = MarkdownOutline(MarkdownParser.parse(source))
        let view = MarkdownTextView.make()
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 600))
        scrollView.documentView = view
        view.scale = scale
        view.textStorage?.setAttributedString(MarkdownBuilder(outline: outline, document: Self.document, scale: scale).build())
        view.measureTables()
        if isLaidOut { try layOut(view) }
        return view
    }

    private func layOut(_ view: MarkdownTextView) throws {
        try #require(view.layoutManager).ensureLayout(for: #require(view.textContainer))
    }

    /// The lines of the text that has `part` in it, one string for each line.
    private func lines(of part: String, in view: MarkdownTextView) throws -> [String] {
        let layoutManager = try #require(view.layoutManager)
        let string = view.string as NSString
        let range = string.range(of: part)
        try #require(range.location != NSNotFound)
        var lines: [String] = []
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(
            forCharacterRange: range,
            actualCharacterRange: nil
        )) { _, _, _, glyphs, _ in
            let line = NSIntersectionRange(layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), range)
            lines.append(string.substring(with: line).trimmingCharacters(in: .whitespaces))
        }
        return lines
    }

    private func rect(of part: String, in view: MarkdownTextView) throws -> NSRect {
        let layoutManager = try #require(view.layoutManager)
        let glyphs = layoutManager.glyphRange(forCharacterRange: (view.string as NSString).range(of: part), actualCharacterRange: nil)
        return try layoutManager.boundingRect(forGlyphRange: glyphs, in: #require(view.textContainer))
    }

    @Test(arguments: [120, 220, 300, 400, 560, 820, 1400], [0.8, 1, 2])
    func noColumnBreaksAWord(width: CGFloat, scale: CGFloat) throws {
        let view = try show(Self.settings, width: width, scale: scale)
        for word in [
            "Setting", "Default", "does", "scrollback", "10000", "number", "terminal", "configuration.yaml", "transparency", "none",
            "documentation/", "example.com/", "macterm",
        ] {
            #expect(try lines(of: word, in: view) == [word])
        }
    }

    @Test
    func aTableWithManyColumnsKeepsItsWords() throws {
        let names = (1 ... 14).map { "Column\($0)x" }
        let row = { (cells: [String]) in "| " + cells.joined(separator: " | ") + " |" }
        let view = try show(
            [row(names), row(names.map { _ in "---" }), row(names.map { _ in "12345678" })].joined(separator: "\n"),
            width: 300
        )
        for name in names {
            #expect(try lines(of: name, in: view) == [name])
        }
        #expect(try rect(of: "Column14x", in: view).maxX < view.frame.width)
    }

    /// A table that does not fit makes the page wider. The other text still
    /// wraps in the pane.
    @Test
    func onlyAWideTableScrollsToTheSide() throws {
        let view = try show(Self.settings, width: 300)
        let scrollView = try #require(view.enclosingScrollView)
        #expect(view.frame.width > 300 && scrollView.hasHorizontalScroller)
        for start in ["Before the table", "After the table"] {
            let paragraph = (view.string as NSString).paragraphRange(for: (view.string as NSString).range(of: start))
            #expect(try rect(of: (view.string as NSString).substring(with: paragraph), in: view).maxX <= 300 - 2 * MarkdownTextView.margin)
        }
        // A larger pane has room for the table, and then a smaller one not.
        scrollView.setFrameSize(NSSize(width: 820, height: 600))
        #expect(view.frame.width == 820 && !scrollView.hasHorizontalScroller)
        scrollView.setFrameSize(NSSize(width: 250, height: 600))
        try layOut(view)
        #expect(view.frame.width > 250 && scrollView.hasHorizontalScroller)
        #expect(try lines(of: "transparency", in: view) == ["transparency"])
    }

    /// A line can break after each letter of these languages, so a column
    /// needs only some letters.
    @Test
    func koreanAndChineseBreakBetweenLetters() throws {
        let korean = "터미널이각창에보관하는줄의수입니다"
        let chinese = "终端为每个窗格保留的行数和其他内容"
        let view = try show("| 설정 | 说明 |\n| --- | --- |\n| \(korean) | \(chinese) |", width: 240)
        #expect(view.frame.width == 240)
        for text in [korean, chinese] {
            let lines = try lines(of: text, in: view)
            #expect(lines.count > 1 && lines.dropLast().allSatisfy { $0.count >= 3 })
        }
    }

    @Test
    func aWordLongerThanEachPageCanBreak() throws {
        let view = try show("| a | b |\n| --- | --- |\n| \(String(repeating: "x", count: 2000)) | word |", width: 300)
        #expect(view.frame.width < 1000)
        #expect(try lines(of: "word", in: view) == ["word"])
    }

    @Test
    func aCellOverColumnsAndATableInACellKeepTheirWords() throws {
        let view = try show("""
        <table>
        <tr><td colspan="2">Internationalization</td><td>c</td></tr>
        <tr><td>a</td><td>b</td><td><table><tr><td>Configuration</td><td>Transparency</td></tr></table></td></tr>
        </table>

        > | Implementation | Documentation | Internationalized |
        > | --- | --- | --- |
        > | a | b | c |
        """, width: 200)
        for word in ["Internationalization", "Configuration", "Transparency", "Implementation", "Documentation", "Internationalized"] {
            #expect(try lines(of: word, in: view) == [word])
            #expect(try rect(of: word, in: view).maxX < view.frame.width)
        }
    }

    /// Only the text on screen gets a layout, also beside a wide table.
    @Test
    func aWideTableKeepsTheLazyLayout() throws {
        let long = (0 ..< 3000).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let view = try show(Self.settings + "\n\n" + long, width: 300, isLaidOut: false)
        #expect(view.frame.width > 300)
        let layoutManager = try #require(view.layoutManager)
        try layoutManager.ensureLayout(forBoundingRect: NSRect(x: 0, y: 20000, width: 300, height: 600), in: #require(view.textContainer))
        #expect(layoutManager.hasNonContiguousLayout)
    }

    /// The width of a word in a text of two directions.
    @Test(arguments: ["abc אנציקלופדיותיהם def", "مرحبا internationalization مرحبا"])
    func aWordInATextOfTwoDirectionsStaysWhole(text: String) throws {
        let view = try show("| a | b |\n| --- | --- |\n| \(text) | word |", width: 160)
        let word = String(text.split(separator: " ")[1])
        #expect(try lines(of: word, in: view) == [word])
    }

    /// Only a text that breaks between letters asks for more than its words.
    @Test
    func shortWordsNeedLittleRoom() throws {
        let row = "|" + String(repeating: " a b c d e f |", count: 10)
        let view = try show(row + "\n|" + String(repeating: " --- |", count: 10) + "\n" + row, width: 450)
        #expect(view.frame.width == 450)
    }

    /// The columns share the width by their longest cell while the words fit.
    @Test
    func onlyANarrowColumnGetsItsSmallestWidth() {
        #expect(MarkdownTable.widths(room: 400, shares: [1, 3], minimums: [50, 50]) == [100, 300])
        #expect(MarkdownTable.widths(room: 400, shares: [1, 3, 4], minimums: [90, 50, 50]).map { $0.rounded() } == [90, 133, 177])
        #expect(MarkdownTable.widths(room: 100, shares: [1, 3], minimums: [90, 50]) == [90, 50])
        #expect(MarkdownTable.widths(room: 400, shares: [], minimums: []).isEmpty)
    }
}
