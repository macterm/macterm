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

    // MARK: A line has room

    // AppKit starts a table row again when a line in a cell has no room, and
    // the layout then never ends (UI review 1420). Most of these tests ask for
    // the rectangles only.

    private func tableCell(_ text: NSAttributedString, at index: Int) throws -> NSTextTableBlock {
        let style = text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
        return try #require(style?.textBlocks.last as? NSTextTableBlock)
    }

    /// AppKit makes a layout before the first measure of the tables, also in a
    /// pane that has no width yet.
    @Test(arguments: [0, 10, 60] as [CGFloat])
    func aCellNarrowerThanItsPaddingHasRoomForALine(room: CGFloat) throws {
        let outline = MarkdownOutline(MarkdownParser.parse(Self.settings))
        let text = MarkdownBuilder(outline: outline, document: Self.document, scale: 1).build()
        // No measure of the tables yet.
        let view = try show("", width: 400)
        view.textStorage?.setAttributedString(text)
        let range = (text.string as NSString).range(of: "Default")
        let cell = try tableCell(text, at: range.location), table = try #require(cell.table as? MarkdownTable)
        let content = try table.rect(
            for: cell, layoutAt: .zero, in: NSRect(x: 0, y: 0, width: room, height: 1e7),
            textContainer: #require(view.textContainer), characterRange: range
        )
        #expect(content.size.width >= MarkdownTextContainer.smallestLine)
    }

    /// The room can be as wide as the padding of the quote (14), or less.
    @Test(arguments: [14, 0, -9] as [CGFloat])
    func aQuoteInANarrowCellHasRoomForALine(width: CGFloat) throws {
        let view = try show("> > > deep", width: 400, isLaidOut: false)
        let style = try #require(view.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.textBlocks.count == 3)
        let content = try #require(style.textBlocks.last).rectForLayout(
            at: .zero, in: NSRect(x: 0, y: 0, width: width, height: 1e7),
            textContainer: #require(view.textContainer), characterRange: NSRange(location: 0, length: 4)
        )
        #expect(content.size.width >= MarkdownTextContainer.smallestLine)
    }

    /// A cell can start after the end of the container until `setWidth`.
    @Test
    func aLineOfACellAfterTheEndOfTheContainerHasRoom() throws {
        let view = try show(Self.settings, width: 400, isLaidOut: false)
        let container = try #require(view.textContainer as? MarkdownTextContainer)
        let line = container.lineFragmentRect(
            forProposedRect: NSRect(x: container.size.width + 50, y: 10, width: 60, height: 17),
            at: (view.string as NSString).range(of: "Default").location, writingDirection: .leftToRight, remaining: nil
        )
        #expect(line.size.width >= MarkdownTextContainer.smallestLine)
    }

    /// A whole layout ends in each pane, also in one that is a little too narrow
    /// for the table. The short values make the columns wider than their words,
    /// so the last cells start after the end of a container with no room for
    /// them. AppKit then gave the text after the table no layout, or never ended.
    @Test
    func theLayoutEndsInEachPane() throws {
        let row = "| " + (1 ... 6).map { "Column\($0) of six" }.joined(separator: " | ") + " |"
        let source = row + "\n|" + String(repeating: " --- |", count: 6) + "\n" + row + "\n\n> One\n>\n> > Two\n> >\n> > > Three"
        for width in Array(stride(from: 20.12, through: 120.12, by: 4)) + Array(stride(from: 380, through: 700, by: 3)) {
            #expect(try rect(of: "Three", in: show(source, width: width)).height > 0)
        }
    }

    /// The room of a block is the same in a container with room for a wide
    /// table, so its right edge stays at the edge of the text.
    @Test
    func aWideTableDoesNotMoveTheRightEdgeOfABlock() throws {
        let view = try show("> A quote", width: 600)
        let container = try #require(view.textContainer as? MarkdownTextContainer)
        let style = try #require(view.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let block = try #require(style.textBlocks.first), padding = container.lineFragmentPadding
        let room = { (width: CGFloat) in
            let rect = NSRect(x: padding, y: 0, width: width - 2 * padding, height: 1e7)
            return MarkdownTextContainer.room(for: block, in: rect, of: container, at: 0).width
        }
        #expect(room(container.columnWidth) == room(container.columnWidth + 500))
    }

    /// The column has padding at its two sides, so a table that is a little
    /// narrower than the column does not fit in it either.
    @Test(arguments: [0, 1, 5, 9, 10, 11] as [CGFloat])
    func theContainerHasRoomForATableALittleNarrowerThanTheColumn(less: CGFloat) {
        let container = MarkdownTextContainer(size: NSSize(width: 100, height: 1e7))
        container.setWidth(column: 515, table: 515 - less)
        let room = 515 - 2 * container.lineFragmentPadding
        #expect((container.size.width > 515) == (515 - less > room))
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
        let table = try #require(view.tables.tables.first?.table)
        view.scroll(table, to: 10000)
        #expect(try rect(of: "Column14x", in: view).maxX < table.area.x + table.area.width)
    }

    /// Only a table that does not fit scrolls, in the text column.
    @Test
    func onlyAWideTableScrollsToTheSide() throws {
        let view = try show(Self.settings, width: 300)
        let scrollView = try #require(view.enclosingScrollView)
        let table = try #require(view.tables.tables.first?.table)
        #expect(view.frame.width == 300 && !scrollView.hasHorizontalScroller && table.overflow > 0)
        for start in ["Before the table", "After the table"] {
            let paragraph = (view.string as NSString).paragraphRange(for: (view.string as NSString).range(of: start))
            #expect(try rect(of: (view.string as NSString).substring(with: paragraph), in: view).maxX <= 300 - 2 * MarkdownTextView.margin)
        }
        // A larger pane has room for the table, and then a smaller one not.
        scrollView.setFrameSize(NSSize(width: 820, height: 600))
        try layOut(view)
        #expect(view.frame.width == 820 && table.overflow == 0)
        scrollView.setFrameSize(NSSize(width: 250, height: 600))
        try layOut(view)
        #expect(view.frame.width == 250 && table.overflow > 0)
        #expect(try lines(of: "transparency", in: view) == ["transparency"])
    }

    /// A move has the same result as a new layout, and moves only the table.
    @Test
    func aTableMovesToTheSideAsANewLayoutPutsIt() throws {
        let view = try show("> " + Self.settings.replacingOccurrences(of: "\n", with: "\n> ") + "\n\nend", width: 300)
        let table = try #require(view.tables.tables.first?.table)
        let words = ["Before the", "Setting", "scrollback", "configuration.yaml", "~/.config/", "After the", "end"]
        let old = try words.map { try rect(of: $0, in: view) }
        /// The cells of the middle row, whose lines must meet.
        func cells() throws -> [NSRect] {
            let layoutManager = try #require(view.layoutManager)
            var found: [(cell: NSTextTableBlock, rect: NSRect)] = []
            view.textStorage?.enumerateAttribute(
                .paragraphStyle, in: NSRange(location: 0, length: (view.string as NSString).length)
            ) { style, range, _ in
                guard let cell = (style as? NSParagraphStyle)?.textBlocks.lazy.compactMap({ $0 as? NSTextTableBlock }).first,
                      cell.startingRow == 1, found.last?.cell !== cell
                else { return }
                let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
                found.append((cell, layoutManager.boundsRect(for: cell, at: glyph, effectiveRange: nil)))
            }
            return found.map(\.rect)
        }
        let oldCells = try cells()
        view.scroll(table, to: 90)
        let movedCells = try cells()
        #expect(movedCells.count > 1 && movedCells == oldCells.map { $0.offsetBy(dx: -90, dy: 0) })
        #expect(zip(movedCells, movedCells.dropFirst()).allSatisfy { $0.maxX == $1.minX && $0.minX == $0.minX.rounded() })
        let moved = try words.map { try rect(of: $0, in: view) }
        for (index, word) in words.enumerated() {
            let isInTable = (1 ... 4).contains(index)
            #expect(abs(old[index].minX - moved[index].minX - (isInTable ? 90 : 0)) < 0.01, "\(word)")
            #expect(old[index].minY == moved[index].minY)
        }
        let layoutManager = try #require(view.layoutManager)
        let all = NSRange(location: 0, length: (view.string as NSString).length)
        layoutManager.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
        try layOut(view)
        #expect(try words.map { try rect(of: $0, in: view) } == moved)
        #expect(try cells() == movedCells)
        // The end of the table is the limit, at the right edge of its room.
        view.scroll(table, to: 10000)
        #expect(table.offset == table.overflow)
        #expect(try rect(of: "~/.config/", in: view).maxX <= table.area.x + table.area.width)
    }

    /// A row that gets higher in a layout sets its cells again. The cells and
    /// the blocks in them must not move two times.
    @Test
    func aNewLayoutKeepsTheBlocksInATableThatScrolls() throws {
        let word = String(repeating: "Internationalization", count: 2)
        let inner = "<table><tr><td>a</td><td>one<br>two</td></tr><tr><td>b<br>c<br>d</td><td>e</td></tr></table>"
        let view = try show(
            "<table><tr><td>\(word)</td><td><blockquote>quote</blockquote>\(inner)</td><td>\(word)<br>x<br>y</td></tr></table>", width: 300
        )
        let layoutManager = try #require(view.layoutManager)
        let all = NSRange(location: 0, length: (view.string as NSString).length)
        func blocks() -> [NSRect] {
            var rects: [NSRect] = []
            view.textStorage?.enumerateAttribute(.paragraphStyle, in: all) { style, range, _ in
                let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
                for block in (style as? NSParagraphStyle)?.textBlocks ?? [] {
                    rects.append(layoutManager.boundsRect(for: block, at: glyph, effectiveRange: nil))
                }
            }
            return rects
        }
        let old = blocks()
        try view.scroll(#require(view.tables.tables.first?.table), to: 70)
        let moved = blocks()
        #expect(moved.count > 6 && moved == old.map { $0.offsetBy(dx: -70, dy: 0) })
        layoutManager.invalidateLayout(forCharacterRange: all, actualCharacterRange: nil)
        try layOut(view)
        #expect(blocks() == moved)
    }

    /// A path in a table that scrolls keeps most of its share of the pane.
    /// With only its longest word, it takes 12 lines or more.
    @Test
    func aTableThatScrollsKeepsTheShareOfEachColumn() throws {
        let path = "/Users/" + (0 ..< 12).map { "folder\($0)" }.joined(separator: "/")
        let long = String(repeating: "Internationalization", count: 3)
        let view = try show("| a | b |\n| --- | --- |\n| \(path) | \(long) |", width: 420)
        let table = try #require(view.tables.tables.first?.table)
        #expect(table.overflow > 0)
        #expect(try lines(of: path, in: view).count <= 7)
    }

    /// A line can break after each letter of Chinese, so a column needs only
    /// some letters.
    @Test
    func chineseBreaksBetweenLetters() throws {
        let chinese = "终端为每个窗格保留的行数和其他内容"
        let view = try show("| 设置 | 说明 |\n| --- | --- |\n| 滚动 | \(chinese) |", width: 220)
        #expect(view.tables.tables.first?.table.overflow == 0)
        let lines = try lines(of: chinese, in: view)
        #expect(lines.count > 1 && lines.dropLast().allSatisfy { $0.count >= 3 })
    }

    /// Korean breaks at a space, not between letters (UI review 1420).
    @Test(arguments: [300, 560, 820, 1400] as [CGFloat], [0.8, 1, 2] as [CGFloat])
    func aKoreanWordStaysWhole(width: CGFloat, scale: CGFloat) throws {
        let text = "매일 아침에 물을 줍니다 그리고 Macterm을 3번 엽니다 이름(설명)입니다 설정/경로 `파일`을 봅니다"
        let view = try show(
            "| 식물 | 물 주기 |\n| --- | --- |\n| 토마토 | \(text) |\n\n\(text.replacingOccurrences(of: "엽니다", with: "닫습니다"))",
            width: width,
            scale: scale
        )
        let string = view.string as NSString
        let layoutManager = try #require(view.layoutManager)
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(
            location: 0,
            length: layoutManager.numberOfGlyphs
        )) { _, _, _, glyphs, _ in
            let end = NSMaxRange(layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
            let last = string.substring(with: NSRange(location: end - 1, length: 1))
            #expect([" ", "/", "\n"].contains(last), "a line ends after \(last)")
        }
    }

    @Test
    func aLineOfKoreanBreaksAsALineOfEnglish() {
        func breaks(_ text: String) -> String {
            let string = text as NSString
            return (0 ..< string.length).map { index in
                (index > 0 && MarkdownWords.canBreak(before: index, in: string) ? "|" : "") + string
                    .substring(with: NSRange(location: index, length: 1))
            }.joined()
        }
        #expect(breaks("물을 줘") == "물을 |줘")
        #expect(breaks("값/설정-값") == "값/|설정-|값")
        #expect(breaks("3번") == "3번")
        #expect(breaks("값(가)를") == "값(가)를")
        #expect(breaks("가\u{200B}나\u{FFFC}다") == "가\u{200B}|나|\u{FFFC}|다")
        // AppKit has the rule of all other text.
        #expect(breaks("每天") == "每|天")
    }

    /// The space after inline code is a part of its word (UI review 1420).
    @Test(arguments: [220, 370, 440, 520, 600, 1200] as [CGFloat], [0.8, 0.9, 1, 1.1, 1.2, 1.5, 2] as [CGFloat])
    func aFileNameInCodeStaysWhole(width: CGFloat, scale: CGFloat) throws {
        let names = ["tomato.csv", "north-bed.yaml", "abcdefghijklmnopqrst.markdown", "a.b"]
        let view = try show(
            "| \(names.map { _ in "x" }.joined(separator: " | ")) |\n|\(names.map { _ in " --- |" }.joined())\n"
                + "| \(names.map { "`~/garden/south/\($0)`" }.joined(separator: " | ")) |",
            width: width,
            scale: scale
        )
        for word in ["tomato.csv", "bed.yaml", "abcdefghijklmnopqrst.markdown", "a.b"] {
            #expect(try lines(of: word, in: view) == [word])
        }
    }

    /// The edges of the columns are on whole points, and each column still has
    /// room for its word.
    @Test
    func aRoundedColumnHasRoomForItsWord() throws {
        for step in 0 ..< 40 {
            let scale = 0.8 + CGFloat(step) * 0.03
            let words = (3 ... 12).map { "`" + String(repeating: "m", count: $0) + ".csv`" }
            let row = "| " + words.joined(separator: " | ") + " |"
            let view = try show(row + "\n|" + words.map { _ in " --- |" }.joined() + "\n" + row, width: 300, scale: scale)
            for word in words.map({ $0.trimmingCharacters(in: ["`"]) }) {
                #expect(try lines(of: word, in: view) == [word])
            }
        }
    }

    @Test
    func aWordLongerThanEachPageCanBreak() throws {
        let view = try show("| a | b |\n| --- | --- |\n| \(String(repeating: "x", count: 2000)) | word |", width: 300)
        #expect(try #require(view.tables.tables.first?.table).overflow < 1000)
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
        }
        for (table, _) in view.tables.tables {
            view.scroll(table, to: 10000)
        }
        for word in ["Transparency", "Internationalized"] {
            #expect(try rect(of: word, in: view).maxX < 200 - 2 * MarkdownTextView.margin)
        }
    }

    /// Only the text on screen gets a layout, also beside a wide table.
    @Test
    func aWideTableKeepsTheLazyLayout() throws {
        let long = (0 ..< 3000).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let view = try show(Self.settings + "\n\n" + long, width: 300, isLaidOut: false)
        #expect(view.tables.widest > 300)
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

    /// The columns share the width by their longest cell while each has its
    /// smallest width.
    @Test
    func onlyANarrowColumnGetsItsSmallestWidth() {
        func widths(_ room: CGFloat, _ shares: [CGFloat], _ minimums: [CGFloat]) -> [CGFloat] {
            MarkdownTable.widths(room: room, shares: shares, minimums: minimums, kept: shares.map { _ in 1000 }).map { $0.rounded() }
        }
        #expect(widths(400, [1, 3], [50, 50]) == [100, 300])
        #expect(widths(400, [1, 3, 4], [90, 50, 50]) == [90, 133, 177])
        #expect(widths(100, [1, 3], [90, 50]) == [90, 56])
        #expect(widths(100, [1, 3], [95, 80]) == [95, 80])
        #expect(widths(400, [], []).isEmpty)
    }

    /// No column gets narrower in a wider pane, also where the table stops to
    /// scroll (UI review 1466).
    @Test
    func noColumnGetsNarrowerInAWiderRoom() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0 ..< 300 {
            let count = Int.random(in: 1 ... 12, using: &generator)
            let shares = (0 ..< count).map { _ in CGFloat.random(in: 1 ... 63, using: &generator) }
            let minimums = (0 ..< count).map { _ in CGFloat.random(in: 20 ... 260, using: &generator) }
            let kept = minimums.map { $0 + CGFloat.random(in: -50 ... 400, using: &generator) }
            let fitting = MarkdownTable.fittingRoom(shares: shares, minimums: minimums, kept: kept)
            #expect(fitting >= minimums.reduce(0, +) - 0.01)
            var last = minimums
            for room in stride(from: 20, through: fitting + 400, by: 7) {
                let widths = MarkdownTable.widths(room: room, shares: shares, minimums: minimums, kept: kept)
                #expect(zip(widths, last).allSatisfy { $0 >= $1 - 0.51 }, "\(shares) \(minimums) \(kept) at \(room)")
                #expect(widths.reduce(0, +) >= room - 0.51)
                // Only a table that does not fit is wider than its room.
                if room >= fitting { #expect(abs(widths.reduce(0, +) - room) < 0.51) }
                last = widths
            }
        }
    }

    nonisolated private static let plants = """
    | 식물 | 물 주기 | 햇빛 | 植物名称 | 浇水频率 | 光照条件 | 비료 | 收获时间 | 보관 방법 | 备注 |
    |---|---|---|---|---|---|---|---|---|---|
    | 토마토 | 매일 아침에 물을 줍니다 | 하루 여섯 시간 이상 | 番茄 | 每天早上浇水一次 | 充足的直射阳光 | 두 주에 한 번 | 七月到九月 | 서늘한 곳에 보관 | 支架要结实 |
    | 바질 | 흙이 마르면 물을 줍니다 | 밝은 창가 | 罗勒 | 土壤干燥时浇水 | 明亮的散射光 | 한 달에 한 번 | 全年可采 | 냉장고에 넣지 않기 | 及时摘花 |
    """
    nonisolated private static let files = """
    | Bed | Crop | File | Note |
    |---|---|---|---|
    | North | Tomato | /srv/garden/records/2026/spring/north-bed/tomato/watering-schedule-final.csv | Water in the morning, never at noon |
    | South | Basil | /srv/garden/records/2026/summer/south-bed/basil/pruning-and-harvest-notes.csv | Pinch the flowers when they show |
    """

    /// A row of text is never higher in a wider pane, and a short value is on one line
    /// in each pane (UI review 1466).
    @Test(arguments: [plants, files, manyColumns, beds], [0.8, 1, 1.5] as [CGFloat])
    func aRowIsNeverHigherInAWiderPane(source: String, scale: CGFloat) throws {
        let view = try show(source, width: 200, scale: scale)
        let scrollView = try #require(view.enclosingScrollView)
        let table = try #require(view.tables.tables.first)
        let short = ["물 주기", "하루 여섯 시간 이상", "每天早上浇水一次", "두 주에 한 번", "Tomato", "33 kg", "짧은 설명", "~/garden/south/tomato.csv"]
            .filter(source.contains)
        var last = CGFloat.greatestFiniteMagnitude
        for width: CGFloat in stride(from: 200, through: 1300, by: 20) {
            scrollView.setFrameSize(NSSize(width: width, height: 600))
            try layOut(view)
            let layoutManager = try #require(view.layoutManager)
            let glyphs = layoutManager.glyphRange(forCharacterRange: table.range, actualCharacterRange: nil)
            let height = try layoutManager.boundingRect(forGlyphRange: glyphs, in: #require(view.textContainer)).height
            // The space of the scroll bar goes when the table fits.
            #expect(height <= last + 1, "\(last) to \(height) at \(width)")
            last = height
            for value in short {
                #expect(try lines(of: value, in: view) == [value], "at \(width)")
            }
        }
    }

    nonisolated static let manyColumns: String = {
        let long = "세션 서버는 창을 닫아도 셸을 계속 실행하고 다음 실행에서 다시 연결합니다. 그래서 긴 작업이 끝까지 남아 있습니다."
        let rows = (1 ... 8)
            .map { "| 항목\($0) | \($0.isMultiple(of: 2) ? long : "짧은 설명") | \($0.isMultiple(of: 3) ? long : "값") | 33 kg | \(long) |" }
        return (["| 이름 | 설명 | 기본값 | 무게 | 비고 |", "| --- | --- | --- | --- | --- |"] + rows).joined(separator: "\n")
    }()

    /// A table that scrolls anyway keeps a short value on one line, and still
    /// wraps a long text (UI review 1384).
    @Test
    func aTableThatScrollsBreaksNoShortValue() throws {
        let view = try show(Self.manyColumns, width: 240)
        #expect(try #require(view.tables.tables.first?.table).overflow > 0)
        #expect(try lines(of: "33 kg", in: view) == ["33 kg"])
        #expect(try lines(of: "짧은 설명", in: view) == ["짧은 설명"])
        let other = try show(
            Self.settings + "\n\n| a | b | c |\n| --- | --- | --- |\n| the log of the bed | \(String(repeating: "x", count: 60)) | c |",
            width: 300
        )
        #expect(try lines(of: "the log of the bed", in: other) == ["the log of the bed"])
        #expect(try lines(of: "세션 서버는 창을 닫아도 셸을 계속 실행하고", in: view).count > 1)
    }

    /// A long text beside a wide column does not make the table scroll in each
    /// pane.
    @Test
    func aLongTextLeavesRoomForAWideColumn() throws {
        let long = Array(repeating: "a long text about it", count: 8).joined(separator: " ")
        let view = try show("| Name | Text |\n| --- | --- |\n| \(String(repeating: "x", count: 32)) | \(long) |", width: 560)
        let table = try #require(view.tables.tables.first?.table)
        #expect(table.minimums[0] > 220 && table.overflow == 0)
    }

    nonisolated private static let beds = """
    | Bed | Plant | Sown | Came up | Water | Soil | Pests | Harvest | Weight | Notes |
    |---|---|---|---|---|---|---|---|---|---|
    | North | Carrot | 2026-03-12 | 2026-03-29 | twice a week | sandy loam | carrot fly | 2026-07-04 | 33 kg | the log of the bed |
    | South | Tomato | 2026-04-02 | 2026-04-11 | each day | compost | aphids | 2026-08-19 | 41 kg | `~/garden/south/tomato.csv` |
    """

    /// A short path is on one line, also in a table that scrolls (UI review
    /// 1478).
    @Test(arguments: [300, 600, 1030] as [CGFloat], [0.8, 1, 1.5] as [CGFloat])
    func aShortPathStaysOnOneLine(width: CGFloat, scale: CGFloat) throws {
        let view = try show(Self.beds, width: width, scale: scale)
        #expect(try #require(view.tables.tables.first?.table).overflow > 0)
        #expect(try lines(of: "~/garden/south/tomato.csv", in: view) == ["~/garden/south/tomato.csv"])
    }

    /// Only a text that breaks after a slash or a hyphen is a path.
    @Test
    func aLongerTextWithASlashStillWraps() throws {
        let name = "south-bed-watering-plan-2.yaml"
        let texts = ["支持暂停/继续功能和后台自动运行", "Run `make build` in src/app now", "~/garden/records/2026/south/tomato.csv"]
        let row = "| " + (["`\(name)`"] + texts).joined(separator: " | ") + " |"
        let view = try show(row + "\n|" + String(repeating: " --- |", count: 4) + "\n" + row, width: 300)
        #expect(try lines(of: name, in: view) == [name])
        for text in texts {
            #expect(try lines(of: text.replacingOccurrences(of: "`", with: ""), in: view).count > 1)
        }
    }

    /// A path beside its description does not scroll in a wide pane.
    @Test
    func aPathLeavesRoomForItsDescription() throws {
        let long = Array(repeating: "what the file does", count: 8).joined(separator: " ")
        let path = "`src/components/Button.tsx`"
        let view = try show("| File | Test | Text |\n| --- | --- | --- |\n| \(path) | \(path) | \(long) |", width: 760)
        #expect(try #require(view.tables.tables.first?.table).overflow == 0)
    }

    /// Each line of a cell can be a short value.
    @Test
    func aLineBreakInACellKeepsAShortValue() throws {
        let cell = "33 kg<br>approximately 12 lb of them"
        let row = "|" + String(repeating: " \(cell) |", count: 6)
        let view = try show(row + "\n|" + String(repeating: " --- |", count: 6) + "\n" + row, width: 300)
        #expect(try lines(of: "33 kg", in: view) == ["33 kg"])
        #expect(try lines(of: "approximately 12 lb of them", in: view).count > 1)
    }

    /// The space of a scroll bar that always shows is in the last row one time,
    /// and not one time for each column (UI review 1384).
    @Test
    func aScrollBarThatAlwaysShowsHasItsSpaceOneTime() throws {
        let style = MarkdownTableScroller.style
        defer { MarkdownTableScroller.style = style }
        func heights() throws -> [CGFloat] {
            let view = try show(Self.manyColumns + "\n\nafter", width: 240)
            return try [rect(of: "항목8", in: view).minY, rect(of: "after", in: view).minY]
        }
        MarkdownTableScroller.style = { .overlay }
        let overlay = try heights()
        #expect(MarkdownTableScroller.room == 0)
        MarkdownTableScroller.style = { .legacy }
        let legacy = try heights()
        #expect(MarkdownTableScroller.room > 0)
        #expect(legacy == [overlay[0], overlay[1] + MarkdownTableScroller.room])
    }

    /// The last cell of each row is low, one cell goes over three rows, and one
    /// table is in a quote.
    static let highCells: String = {
        let long = String(repeating: "A long cell with many words. ", count: 8)
        let table = "| a | b | c |\n| --- | --- | --- |\n| 1 | \(long) | end |\n| \(long) | 2 | end |"
        let html = "<table><tr><td rowspan=3>\(long)\(long)</td><td>1</td></tr><tr><td>2</td></tr><tr><td>3</td></tr></table>"
        return [
            "Before", table, "Between", html, "Between",
            table.split(separator: "\n").map { "> " + $0 }.joined(separator: "\n"), "After",
        ].joined(separator: "\n\n")
    }()

    /// AppKit draws the text in strips, and left out the lines of a high cell
    /// under the last cell of its row (UI review 1404).
    @Test(arguments: [240, 400, 700] as [CGFloat], [14, 60, 512] as [CGFloat])
    func aStripHasEachLineInIt(width: CGFloat, height: CGFloat) throws {
        try expectNoLineMissing(show(Self.highCells + "\n\n" + Self.manyColumns, width: width), height: height)
    }

    /// A wide table makes the text container wider than the pane. AppKit then
    /// also left out lines of a table that fits.
    @Test
    func aStripHasEachLineOfATableBesideAWideOne() throws {
        let path = "/srv/garden/records/2026/summer/south-bed/basil/pruning-and-harvest-notes.csv"
        let wide = "|" + String(repeating: " Internationalization |", count: 12) + "\n|" + String(repeating: " --- |", count: 12)
        let view = try show("""
        | Bed | Crop | File | Note |
        | --- | --- | --- | --- |
        | North | Tomato | \(path) | Water early in the morning, not at noon |
        | South | Basil | \(path) | Pinch the flowers when they show |

        \(wide)
        """, width: 620)
        let tables = view.tables.tables.map(\.table.overflow)
        #expect(tables.count == 2 && tables[0] == 0 && tables[1] > 0)
        try expectNoLineMissing(view, height: 14)
    }

    private func expectNoLineMissing(_ view: MarkdownTextView, height: CGFloat) throws {
        let width = try #require(view.enclosingScrollView).frame.width
        let layoutManager = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        var lines: [(rect: NSRect, glyphs: NSRange)] = []
        layoutManager.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        ) { rect, _, _, glyphs, _ in
            lines.append((rect, glyphs))
        }
        let end = lines.map(\.rect.maxY).max() ?? 0
        try #require(end > 100)
        for top in stride(from: 0, to: end, by: 7) {
            let strip = NSRect(x: 0, y: top, width: width, height: height)
            let shown = layoutManager.glyphRange(forBoundingRect: strip, in: container)
            #expect(shown == layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: strip, in: container))
            let missing = lines.filter {
                $0.rect.minY < strip.maxY - 1 && $0.rect.maxY > strip.minY + 1
                    && NSIntersectionRange($0.glyphs, shown) != $0.glyphs
            }
            #expect(missing.isEmpty, "\(top)")
        }
    }

    /// A strip has only the rows that it touches, not the whole table.
    @Test
    func aStripOfALongTableHasOnlyItsRows() throws {
        let rows = (1 ... 300).map { "| row\($0) | \($0) |" }.joined(separator: "\n")
        let view = try show("| a | b |\n| --- | --- |\n" + rows, width: 400)
        let layoutManager = try #require(view.layoutManager)
        let strip = try rect(of: "row150", in: view)
        let shown = try layoutManager.glyphRange(forBoundingRect: strip, in: #require(view.textContainer))
        let text = (view.string as NSString).substring(with: layoutManager.characterRange(forGlyphRange: shown, actualGlyphRange: nil))
        #expect(text.contains("row150"))
        #expect(!text.contains("row148") && !text.contains("row152"))
    }

    /// A table with one column can be around a whole file. A strip has only the
    /// part of it that it touches.
    @Test
    func aStripOfATableAroundAFileIsNotTheWholeFile() throws {
        let words = (1 ... 200).map { "<p>word\($0)</p>" }.joined()
        let inner = "<table><tr><td>\(String(repeating: "high cell ", count: 60))</td><td>low</td></tr></table>"
        let view = try show("<table><tr><td>\(words)\(inner)</td></tr></table>", width: 400)
        let layoutManager = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        func shown(in strip: NSRect) -> String {
            let glyphs = layoutManager.glyphRange(forBoundingRect: strip, in: container)
            return (view.string as NSString).substring(with: layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        }
        let strip = try rect(of: "word100", in: view)
        #expect(shown(in: strip).contains("word100") && !shown(in: strip).contains("word90") && !shown(in: strip).contains("word110"))
        // The table in it still has its whole row.
        var low = try rect(of: "low", in: view)
        low.origin.y = low.maxY + 20
        #expect(shown(in: low).contains("high cell"))
    }
}
