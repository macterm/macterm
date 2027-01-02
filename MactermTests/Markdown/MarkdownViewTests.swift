import AppKit
import AVFoundation
@testable import Macterm
import SwiftUI
import Testing

/// A window that can say that it is the key window. The app of the tests is
/// not active, so none of its windows is the key window.
private final class KeyWindow: NSWindow {
    var saysKey = false
    /// The pixels of a point. A CI runner has a 1x display.
    var scale: CGFloat?
    override var backingScaleFactor: CGFloat { scale ?? super.backingScaleFactor }
    override var isKeyWindow: Bool { saysKey || super.isKeyWindow }
}

/// The view in a window that the test does not show, next to another view
/// that can take the keys.
@MainActor
struct MarkdownViewTests {
    private let folder = TestRunFolder.url.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let window: KeyWindow = {
        let window = KeyWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 800),
            styleMask: [.titled],
            backing: .buffered,
            defer: true
        )
        window.isReleasedWhenClosed = false
        return window
    }()

    private let neighbor = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))

    private func write(_ text: String, _ name: String = "a.md") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func view(_ url: URL) async throws -> MarkdownView {
        let view = MarkdownView(url: url)
        // A jump lands at once. The glide tests turn it on (issue 1611).
        view.reduceMotion = { true }
        let content = try #require(window.contentView)
        view.frame = content.bounds
        content.addSubview(view)
        content.addSubview(neighbor)
        view.focus()
        await view.waitForLoad()
        return view
    }

    private func view(_ text: String) async throws -> MarkdownView {
        try await view(write(text))
    }

    private func close() {
        window.close()
        try? FileManager.default.removeItem(at: folder)
    }

    private func wait(_ tries: Int = 100, until condition: () -> Bool) async {
        for _ in 0 ..< tries where !condition() {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    private var long: String { (0 ..< 300).map { "Paragraph \($0)." }.joined(separator: "\n\n") }

    private func screenText(_ view: MarkdownView) -> String {
        let string = view.textView.string as NSString
        return string.substring(with: string.paragraphRange(for: NSRange(location: view.textView.firstVisible.index, length: 0)))
    }

    private func scroll(_ view: MarkdownView, to text: String) {
        view.textView.scroll(toCharacter: (view.textView.string as NSString).range(of: text).location, offset: 0)
    }

    /// An override of `mouseDown` turns off the gestures of macOS 27, and a
    /// drag then scrolls slower at the edge (issue 1275).
    @Test
    func theTextDoesNotOverrideMouseDown() {
        let mouseDown = #selector(NSResponder.mouseDown(with:))
        #expect(MarkdownTextView.instanceMethod(for: mouseDown) == NSTextView.instanceMethod(for: mouseDown))
    }

    /// A press selects the text under the pointer at each width (issue 1272).
    @Test(arguments: [700, 1200, 1500, 1700, 1904], [nil, MarkdownView.Key.zoomIn, .zoomOut])
    func aPressSelectsTheTextUnderThePointer(width: CGFloat, zoom: MarkdownView.Key?) async throws {
        window.setContentSize(NSSize(width: width, height: 800))
        let view = try await view("Programs that run in your local panes continue after the update of the app.")
        defer { close() }
        showOffScreen()
        let text = view.textView
        if let zoom { #expect(view.perform(zoom)) }
        // Over this limit, NSTextView gives the gestures a wrong column.
        if zoom == nil { #expect(try (text.textContainerInset.width > #require(text.textContainer).size.width / 2) == (width >= 1500)) }
        for word in ["Programs", "run", "panes", "update"] {
            let rect = try rect(of: word, in: text)
            text.setSelectedRange(NSRange(location: 0, length: 0))
            try drag(text, from: NSPoint(x: rect.minX + 1, y: rect.midY), to: NSPoint(x: rect.maxX - 1, y: rect.midY))
            #expect(selected(text) == word)
        }
    }

    private static let wideTable: String = {
        let names = (1 ... 16).map { "Column\($0)x" }
        let row = { (cells: [String]) in "| " + cells.joined(separator: " | ") + " |" }
        return [row(names), row(names.map { _ in "---" }), row((1 ... 16).map { "Value\($0)x" })].joined(separator: "\n")
    }()

    /// The right edge of the text column. A Mac that always shows its scroll
    /// bars has a narrower column.
    private func columnEnd(_ view: MarkdownView) throws -> CGFloat {
        try #require(view.textView.enclosingScrollView).contentSize.width - MarkdownTextView.margin
    }

    private func table(_ view: MarkdownView) throws -> MarkdownTable {
        try #require(view.textView.tables.tables.first?.table)
    }

    /// A press in a table that is scrolled to the side selects the text under
    /// the pointer, at 1x and zoomed, and the page does not move (issue 1239).
    @Test(arguments: [300, 900], [1, 2])
    func aWideTableScrollsAndItsTextCanBeSelected(width: CGFloat, zoom: CGFloat) async throws {
        window.setContentSize(NSSize(width: width, height: 600))
        let view = try await view("# One\n\n" + Self.wideTable + "\n\n## Two\n\ntext")
        defer { close() }
        showOffScreen()
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        view.pinch(by: zoom - 1, at: CGPoint(x: text.textContainerInset.width, y: 0))
        let table = try table(view)
        let place = clip.bounds
        for word in ["Column1x", "Value16x"] {
            text.showInTable((text.string as NSString).range(of: word))
            text.displayIfNeeded()
            #expect((table.offset > 0) == (word == "Value16x"))
            #expect(clip.bounds == place)
            // The column can be past the right edge of a zoomed page.
            let rect = try rect(of: word, in: text)
            text.byUser { _ = text.scrollToVisible(rect) }
            text.setSelectedRange(NSRange(location: 0, length: 0))
            try drag(text, from: NSPoint(x: rect.minX + 1, y: rect.midY), to: NSPoint(x: rect.maxX - 1, y: rect.midY))
            #expect(selected(text) == word)
            clip.scroll(to: place.origin)
        }
    }

    @Test
    func aDragPastTheEdgeOfAWideTableScrollsIt() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view("# One\n\n" + Self.wideTable + "\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        text.placeMedia()
        let table = try table(view)
        let start = try rect(of: "Value1x", in: text)
        try drag(text, from: NSPoint(x: start.minX + 1, y: start.midY), to: NSPoint(x: 330, y: start.midY))
        #expect(table.offset > 0)
        #expect(selected(text).hasPrefix("Value1x"))
    }

    /// A wheel event at a place of the text view, which goes to `target`.
    private func wheel(_ text: MarkdownTextView, at point: NSPoint, dx: Int32 = 0, dy: Int32 = 0, to target: NSView? = nil) throws {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        // With no window, the event gives its place on the screen, with y up,
        // as its place in the window.
        let place = text.convert(point, to: nil)
        event.location = try CGPoint(x: place.x, y: #require(NSScreen.screens.first).frame.maxY - place.y)
        let wheel = try #require(NSEvent(cgEvent: event))
        try #require(abs(wheel.locationInWindow.x - place.x) < 2 && abs(wheel.locationInWindow.y - place.y) < 2)
        (target ?? text).scrollWheel(with: wheel)
    }

    /// The scroll bar of a table takes the events over it first (UI review 1384).
    @Test(arguments: [false, true])
    func aWheelOverTheScrollBarOfATableScrollsAsOverTheTable(sideways: Bool) async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view("# One\n\n" + Self.wideTable + "\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        text.placeMedia()
        let scroller = try #require(text.tableScrollers.first)
        let bar = NSPoint(x: scroller.frame.midX, y: scroller.frame.maxY - 4)
        // For a moment after a scroll, also one of another view, AppKit takes
        // an event for a part of it.
        for _ in 0 ..< 60 where clip.bounds.minY == 0 && scroller.table.offset == 0 {
            try wheel(text, at: bar, dx: sideways ? -40 : 0, dy: sideways ? 0 : -40, to: #require(scroller.horizontalScroller))
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect((clip.bounds.minY > 0) == !sideways)
        #expect((scroller.table.offset > 0) == sideways)
    }

    /// A part of the pane that draws again has all its lines, also in a row
    /// with cells beside the pane (UI reviews 1384 and 1404).
    @Test
    func aStripOfAWideTableDrawsAllItsLines() async throws {
        window.setContentSize(NSSize(width: 300, height: 600))
        let view = try await view("# One\n\n" + MarkdownTableTests.manyColumns + "\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        #expect(try table(view).overflow > 0)
        let top: CGFloat = 422
        let clip = try #require(text.enclosingScrollView).contentView
        clip.scroll(to: NSPoint(x: 0, y: top))
        window.displayIfNeeded()
        /// The ink of each row of pixels.
        func ink(_ rect: NSRect) throws -> [Int] {
            let rep = try #require(text.bitmapImageRepForCachingDisplay(in: rect))
            text.cacheDisplay(in: rect, to: rep)
            return (0 ..< rep.pixelsHigh).map { y in
                (0 ..< rep.pixelsWide).count { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.3 }
            }
        }
        let area = NSRect(x: 0, y: top, width: text.bounds.width, height: 400)
        let whole = try ink(area)
        #expect(whole.contains { $0 > 0 })
        // The strips overlap, so that one has the end of a row and the start
        // of the next row.
        for y in stride(from: 0, through: area.height - 60, by: 10) {
            let strip = try ink(NSRect(x: 0, y: top + y, width: area.width, height: 60))
            let first = Int(y) * whole.count / Int(area.height)
            // A line at the edge of a strip can have another antialiasing.
            #expect(zip(whole[first...], strip).count { abs($0 - $1) > 3 } == 0, "\(y)")
        }
    }

    /// The outline puts a heading under the find bar, where it shows (UI review
    /// 1404).
    @Test
    func theOutlineShowsAHeadingBelowTheFindBar() async throws {
        let view = try await view("# Top\n\n" + long + "\n\n# One\n\n" + long + "\n\n# Two\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        let clip = try #require(text.enclosingScrollView).contentView
        func depth(of heading: String) -> CGFloat {
            text.top(ofCharacterAt: (text.string as NSString).range(of: heading).location) - clip.bounds.minY - clip.contentInsets.top
        }
        view.goToHeading(1)
        let old = depth(of: "One")
        #expect(view.perform(.find))
        await wait { clip.contentInsets.top > 0 }
        view.goToHeading(2)
        #expect(clip.contentInsets.top > 0)
        #expect(abs(old - 12) < 1 && abs(depth(of: "Two") - 12) < 1)
        view.goToHeading(0)
        #expect(abs(clip.bounds.minY + clip.contentInsets.top) < 1)
    }

    /// A heading that the user picked stays the current one when only a table
    /// scrolls, also with the find bar open.
    @Test
    func aTableScrollWithFindKeepsThePickedHeading() async throws {
        window.setContentSize(NSSize(width: 1200, height: 600))
        let view = try await view(long + "\n\n# One\n\n" + Self.wideTable + "\n\n# Two\n\n# Three")
        defer { close() }
        showOffScreen()
        #expect(view.perform(.find))
        await wait { view.textView.enclosingScrollView?.isFindBarVisible == true }
        view.goToHeading(1)
        window.displayIfNeeded()
        #expect(view.outlineView.current == 1)
        let table = try table(view)
        view.textView.scroll(table, to: 50)
        #expect(table.offset == 50 && view.outlineView.current == 1)
    }

    /// Find draws its marks in windows over the text. They move with the
    /// table, and the page stays (UI review 1384).
    @Test
    func theMarksOfFindMoveWithTheTable() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view("# One\n\n" + Self.wideTable + "\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        let scrollView = try #require(text.enclosingScrollView)
        #expect(view.perform(.find))
        await wait { scrollView.isFindBarVisible }
        func field(in view: NSView?) -> NSSearchField? {
            guard let view else { return nil }
            return view as? NSSearchField ?? view.subviews.lazy.compactMap(field(in:)).first
        }
        let search = try #require(field(in: scrollView.findBarView))
        #expect(window.makeFirstResponder(search))
        let editor = try #require(search.currentEditor() as? NSTextView)
        editor.insertText("Value2x", replacementRange: editor.selectedRange())
        func marks() -> [CGFloat] {
            // The other window of Find is as large as the pane.
            NSApp.windows.filter {
                $0.isVisible && $0.className.contains("TextFinder") && window.frame.intersects($0.frame) && $0.frame.width < 200
            }.map(\.frame.minX)
        }
        await wait { marks().count == 1 }
        let old = try #require(marks().first)
        let page = scrollView.contentView.bounds
        let place = view.readingPlace
        let table = try table(view)
        let offset = table.offset
        text.scroll(table, to: offset + 9)
        #expect(table.offset == offset + 9)
        await wait { marks() == [old - 9] }
        #expect(marks() == [old - 9])
        #expect(scrollView.contentView.bounds == page && view.readingPlace == place)
    }

    @Test
    func aSidewaysWheelScrollsTheTableUnderThePointerAndNotThePage() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view("# One\n\n" + Self.wideTable + "\n\ntext\n\n" + Self.wideTable + "\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        let reading = view.readingPlace
        text.placeMedia()
        let tables = text.tables.tables.map(\.table)
        let second = try #require(text.tableScrollers.last)
        try #require(tables.count == 2 && second.table === tables[1])
        let point = NSPoint(x: second.frame.midX, y: second.frame.minY + 10)
        // AppKit drops the first wheel event of a new scroll view.
        for _ in 0 ..< 2 {
            try wheel(text, at: point, dx: -120)
            await wait(5) { tables[1].offset > 0 }
        }
        #expect(tables[1].offset > 0 && tables[0].offset == 0)
        #expect(clip.bounds.origin.x == 0 && view.readingPlace == reading)
        // Up and down, and beside the tables, the page has the wheel.
        let offset = tables[1].offset
        try wheel(text, at: NSPoint(x: 100, y: 40), dx: -120)
        try wheel(text, at: point, dy: -50)
        await wait { clip.bounds.minY > 0 }
        #expect(clip.bounds.minY > 0 && clip.bounds.minX == 0)
        #expect(tables[1].offset == offset && tables[0].offset == 0)
    }

    /// The picture of a table at an offset has the same pixels in the pane as
    /// after a tab switch, and nothing in the margins (UI review 1320).
    @Test
    func aTabSwitchKeepsTheTextAndTheScrollOfATable() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view("# One\n\n" + Self.wideTable + "\n\ntext\n\n" + long)
        defer { close() }
        showOffScreen()
        let table = try table(view)
        view.textView.scroll(table, to: 200)
        func picture() throws -> Data {
            try #require(view.picture()?.tiffRepresentation)
        }
        let before = try picture()
        #expect(try inkColumns(view).allSatisfy { try (MarkdownTextView.margin - 1 ... columnEnd(view) + 1).contains($0) })
        // The view leaves the window, gets no size and another size, and is back.
        let parent = try #require(view.superview)
        let size = view.frame.size
        view.removeFromSuperview()
        view.setFrameSize(.zero)
        view.setFrameSize(NSSize(width: 1500, height: 500))
        view.layoutSubtreeIfNeeded()
        _ = view.picture()
        parent.addSubview(view)
        view.setFrameSize(size)
        window.displayIfNeeded()
        #expect(table.offset == 200)
        #expect(try picture() == before)
    }

    /// The text column of a wide pane can start between two pixels. AppKit
    /// then moves the scroller of a table to align it, again at each tab switch
    /// and preview, and the scroll of the table stays.
    @Test(arguments: [1, 2] as [CGFloat], [1499.5, 1500, 1501] as [CGFloat])
    func aTableKeepsItsScrollBetweenTwoPixels(scale: CGFloat, width: CGFloat) async throws {
        window.scale = scale
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view("# One\n\n" + Self.wideTable + "\n\ntext\n\n" + long)
        defer { close() }
        showOffScreen()
        let incubator = KeyWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: width, height: 500), styleMask: .borderless, backing: .buffered, defer: false
        )
        incubator.isReleasedWhenClosed = false
        incubator.scale = scale
        defer { incubator.close() }
        let table = try table(view)
        view.textView.scroll(table, to: 200)
        let parent = try #require(view.superview)
        let size = view.frame.size
        for _ in 1 ... 3 {
            view.removeFromSuperview()
            view.setFrameSize(NSSize(width: width, height: 500))
            incubator.contentView?.addSubview(view)
            _ = view.picture()
            #expect(table.offset == 200)
            parent.addSubview(view)
            view.setFrameSize(size)
            window.displayIfNeeded()
            _ = view.picture()
            #expect(table.offset == 200)
        }
    }

    /// AppKit moves the clip view of a table on its own to align it with the
    /// pixels. Only a scroll of the user changes the scroll of the table.
    @Test(arguments: [1, 1.5] as [CGFloat])
    func aMoveOfAppKitScrollsNoTable(zoom: CGFloat) async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view("# One\n\n" + Self.wideTable + "\n\n" + long)
        defer { close() }
        let table = try table(view)
        let text = view.textView
        try #require(text.enclosingScrollView).magnification = zoom
        text.scroll(table, to: 200)
        text.placeMedia()
        let scroller = try #require(text.tableScrollers.first)
        for move in [0.5, -0.5, 1, 3] as [CGFloat] {
            scroller.contentView.setBoundsOrigin(NSPoint(x: 200 + move, y: 0))
            #expect(table.offset == 200)
            text.placeMedia()
            #expect(table.offset == 200)
        }
        // The scroller is back at its table.
        #expect(abs(scroller.contentView.bounds.minX - 200) < 1)
    }

    /// AppKit scrolls to the text that was on screen in a layout. That can be
    /// one cell of a table, and the table stays, also with the find bar open.
    @Test(arguments: [false, true])
    func aScrollOfAppKitToOneCellMovesNoTable(hasFindBar: Bool) async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view("# One\n\n" + Self.wideTable + "\n\n" + long)
        defer { close() }
        let table = try table(view)
        let text = view.textView
        text.scroll(table, to: 200)
        try #require(text.enclosingScrollView).isFindBarVisible = hasFindBar
        for index in 1 ... 16 {
            let cell = (text.string as NSString).range(of: "Value\(index)x")
            if !hasFindBar { text.scrollRangeToVisible(cell) }
            text.onGeometryChange { text.scrollRangeToVisible(cell) }
            #expect(table.offset == 200)
        }
    }

    /// The x of each column of points with something drawn, from the text only.
    private func inkColumns(_ view: MarkdownView) throws -> [CGFloat] {
        view.outlineView.isHidden = true
        defer { view.outlineView.isHidden = false }
        let rep = try #require(view.picture())
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        // Not the scroll bar of the page.
        let end = Int((view.textView.enclosingScrollView?.contentSize.width ?? 0) * scale)
        let columns = (0 ..< end).filter { x in
            stride(from: 0, to: rep.pixelsHigh, by: 1).contains { (rep.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.05 }
        }.map { CGFloat($0) / scale }
        try #require(!columns.isEmpty)
        return columns
    }

    /// No text of the wider layout stays when the pane gets narrower.
    @Test
    func aNarrowerPaneHasNoTextOfTheWiderLayout() async throws {
        window.setContentSize(NSSize(width: 700, height: 400))
        let words = (0 ..< 80).map { "word\($0)" }.joined(separator: " ")
        let view = try await view(words + "\n\n" + Self.wideTable + "\n\n" + words)
        defer { close() }
        showOffScreen()
        try view.textView.scroll(table(view), to: 150)
        window.setContentSize(NSSize(width: 300, height: 400))
        view.frame = try #require(window.contentView).bounds
        window.displayIfNeeded()
        #expect(try view.textView.frame.width == columnEnd(view) + MarkdownTextView.margin)
        #expect(try inkColumns(view).allSatisfy { try $0 <= columnEnd(view) + 1 })
    }

    /// Find shows a match past the edge of the table, and copy takes the cells
    /// that are not in the pane.
    @Test
    func findAndCopyReachTheHiddenColumns() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view(Self.wideTable + "\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        let table = try table(view)
        let match = (text.string as NSString).range(of: "Value12x")
        #expect(view.perform(.find))
        let scrollView = try #require(text.enclosingScrollView)
        await wait { scrollView.isFindBarVisible }
        func field(in view: NSView?) -> NSSearchField? {
            guard let view else { return nil }
            return view as? NSSearchField ?? view.subviews.lazy.compactMap(field(in:)).first
        }
        let search = try #require(field(in: scrollView.findBarView))
        #expect(window.makeFirstResponder(search))
        let editor = try #require(search.currentEditor() as? NSTextView)
        editor.insertText("Value12x", replacementRange: editor.selectedRange())
        await wait { table.offset > 0 }
        editor.insertNewline(nil)
        await wait { text.selectedRange() == match }
        let shown = try rect(of: "Value12x", in: text)
        #expect(try table.offset > 0 && shown.minX >= MarkdownTextView.margin && shown.maxX <= columnEnd(view))
        // The bubble of Find draws at the place of the text.
        #expect(try #require(text.rects(forCharacterRange: match)?.first).rectValue.intersects(shown))
        text.setSelectedRange((text.string as NSString).range(of: "Value1x"))
        text.scrollRangeToVisible(text.selectedRange())
        #expect(table.offset < 20)
        text.setSelectedRange(NSUnionRange(text.selectedRange(), (text.string as NSString).range(of: "Value16x")))
        let pasteboard = NSPasteboard(name: .init(UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        pasteboard.declareTypes([.string], owner: nil)
        #expect(text.writeSelection(to: pasteboard, type: .string))
        #expect(pasteboard.string(forType: .string) == (1 ... 16).map { "Value\($0)x" }.joined(separator: "\t"))
    }

    /// A reload, a new text size and Back keep the scroll of each table.
    @Test
    func aNewTextKeepsTheScrollOfItsTables() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let url = try write(Self.wideTable + "\n\ntext\n\n" + Self.wideTable + "\n\n[b](b.md)")
        let other = try write("# Other", "b.md")
        let view = try await view(url)
        defer { close() }
        func offsets() throws -> [CGFloat] {
            try #require(view.textView.layoutManager).ensureLayout(for: #require(view.textView.textContainer))
            return view.textView.tables.tables.map(\.table.offset)
        }
        _ = try offsets()
        view.textView.scroll(view.textView.tables.tables[1].table, to: 100)
        #expect(try offsets() == [0, 100])
        #expect(view.perform(.zoomIn))
        #expect(try abs(offsets()[1] - 100 * view.scale) < 0.01)
        #expect(view.perform(.actualSize))
        try Data(("New.\n\n" + Self.wideTable + "\n\ntext\n\n" + Self.wideTable).utf8).write(to: url)
        await wait { view.textView.string.hasPrefix("New.") }
        #expect(try offsets() == [0, 100])
        view.follow(.document(other, anchor: nil))
        await view.waitForLoad()
        #expect(try offsets().isEmpty)
        view.goBack()
        await view.waitForLoad()
        #expect(try offsets() == [0, 100])
    }

    /// Part of a table under the margin takes no hand and no I-beam.
    @Test
    func theMarginBesideAScrolledTableHasTheArrow() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view(Self.wideTable)
        defer { close() }
        showOffScreen()
        let text = view.textView
        let table = try table(view)
        let word = try rect(of: "Value3x", in: text)
        text.scroll(table, to: word.minX - 10)
        let rect = try rect(of: "Value3x", in: text)
        #expect(rect.minX < MarkdownTextView.margin && rect.maxX > MarkdownTextView.margin)
        #expect(text.cursor(at: NSPoint(x: rect.minX + 4, y: rect.midY)) == .arrow)
        #expect(text.cursor(at: NSPoint(x: rect.maxX - 4, y: rect.midY)) == .iBeam)
    }

    /// A section that opens in other text does not change a table.
    @Test
    func aWideTableStaysWhenASectionOpensBelowIt() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view(Self.wideTable + "\n\n<details><summary>More</summary>\n\nHidden\n\n</details>\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        let table = try table(view)
        text.placeMedia()
        text.scroll(table, to: 100)
        let overflow = table.overflow
        let place = (text.string as NSString).range(of: "More").location
        let link = try #require(text.textStorage?.attribute(.link, at: place, effectiveRange: nil))
        #expect(view.textView(text, clickedOnLink: link, at: place))
        #expect(text.string.contains("Hidden"))
        #expect(overflow > 0 && table.overflow == overflow && table.offset == 100)
        text.placeMedia()
        #expect(text.tableScrollers.count == 1)
    }

    /// A click in the margin does not follow a link that is hidden there.
    @Test
    func aClickBesideAWideTableReachesNoHiddenCell() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let row = "| " + (1 ... 16).map { "[Value\($0)x](#end)" }.joined(separator: " | ") + " |"
        let view = try await view(row + "\n|" + String(repeating: " --- |", count: 16) + "\n" + row + "\n\n" + long + "\n\n# End")
        defer { close() }
        showOffScreen()
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        let table = try table(view)
        let edge = try columnEnd(view)
        // Puts a hidden link in the right margin.
        let first = try rect(of: "Value5x", in: text)
        text.placeMedia()
        text.scroll(table, to: first.minX - edge - 4)
        let hidden = try rect(of: "Value5x", in: text)
        let point = NSPoint(x: hidden.minX + 10, y: hidden.midY)
        #expect(table.offset > 0 && point.x > edge && point.x < text.bounds.maxX)
        try drag(text, from: point)
        try await Task.sleep(for: .milliseconds(200))
        #expect(clip.bounds.minY == 0)
        #expect(text.rects(forCharacterRange: (text.string as NSString).range(of: "Value9x"))?.isEmpty == true)
        // The same link in the room of the table works.
        text.scroll(table, to: table.offset + 80)
        let shown = try rect(of: "Value5x", in: text)
        try drag(text, from: NSPoint(x: shown.midX, y: shown.midY))
        await wait { clip.bounds.minY > 0 }
        #expect(clip.bounds.minY > 0)
    }

    /// An image in a wide table moves with it, and the edges of the table clip
    /// it. The scroll bar covers no row.
    @Test
    func anImageInAWideTableMovesWithIt() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "dot.png"), size: CGSize(width: 40, height: 40))
        let view = try await view(Self.wideTable.replacingOccurrences(of: "Value2x", with: "![Dot](dot.png)") + "\n\nnext")
        defer { close() }
        showOffScreen()
        let text = view.textView
        text.placeMedia()
        await wait { text.mediaCells.first?.view != nil }
        let image = try #require(text.mediaCells.first?.view)
        let scroller = try #require(text.tableScrollers.first)
        #expect(image.isDescendant(of: scroller.contentView))
        let old = text.convert(image.bounds, from: image)
        try text.scroll(table(view), to: 60)
        text.placeMedia()
        let new = text.convert(image.bounds, from: image)
        #expect(abs(old.minX - new.minX - 60) < 0.01 && old.minY == new.minY)
        let bar = try #require(scroller.horizontalScroller)
        if scroller.scrollerStyle == .legacy { #expect(text.convert(bar.bounds, from: bar).minY >= new.maxY) }
        #expect(try rect(of: "next", in: text).minY >= scroller.frame.maxY)
    }

    /// The size of each image and video in the layout, in order.
    private func mediaSizes(_ view: MarkdownView) throws -> [CGSize] {
        let text = view.textView
        let layoutManager = try #require(text.layoutManager), storage = try #require(text.textStorage)
        try layoutManager.ensureLayout(for: #require(text.textContainer))
        var sizes: [CGSize] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard (value as? NSTextAttachment)?.attachmentCell is MarkdownMediaCell else { return }
            sizes.append(layoutManager.attachmentSize(forGlyphAt: layoutManager.glyphIndexForCharacter(at: range.location)))
        }
        return sizes
    }

    /// A picture in a narrow column was as small as the longest word of the
    /// column (UI review 1410). An icon keeps its own size.
    @Test(arguments: [300, 500, 800] as [CGFloat])
    func aPictureInATableKeepsItsSize(width: CGFloat) async throws {
        window.setContentSize(NSSize(width: width, height: 500))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "pot.png"), size: CGSize(width: 320, height: 180))
        try MarkdownMediaTests.writePNG(folder.appending(path: "icon.png"), size: CGSize(width: 16, height: 16))
        let words = (1 ... 6).map { "Some words of column \($0)" }.joined(separator: " | ")
        let view = try await view("""
        | Pot | Icon | a | b | c | d | e | f |
        | --- | --- | --- | --- | --- | --- | --- | --- |
        | ![pot](pot.png) | ![icon](icon.png) | \(words) |
        """)
        defer { close() }
        let sizes = try mediaSizes(view)
        // The edges of the columns are on whole points.
        #expect(abs(sizes[0].width - 240) <= 1 && abs(sizes[0].height - 135) <= 1)
        #expect(sizes[1] == CGSize(width: 16, height: 16))
        #expect(try table(view).overflow > 0)
    }

    /// A column with room shows a picture at its own size.
    @Test
    func aPictureInAWideColumnIsNotCut() async throws {
        window.setContentSize(NSSize(width: 800, height: 500))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "pot.png"), size: CGSize(width: 320, height: 180))
        let view = try await view("| Pot | Name |\n| --- | --- |\n| ![pot](pot.png) | Pot |")
        defer { close() }
        #expect(try mediaSizes(view) == [CGSize(width: 320, height: 180)])
        #expect(try table(view).overflow == 0)
    }

    /// Equal pictures in a table have one size, when their headers give the
    /// columns different widths (UI review 1416), also in a row with only one.
    @Test(arguments: ["Before | After", "The bed before the fence | After"], [360, 700, 1000] as [CGFloat])
    func equalPicturesInATableHaveOneSize(headers: String, width: CGFloat) async throws {
        window.setContentSize(NSSize(width: width, height: 500))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "pot.png"), size: CGSize(width: 1600, height: 900))
        let view = try await view("| \(headers) |\n| --- | --- |\n| ![a](pot.png) | ![b](pot.png) |\n| ![c](pot.png) | none |")
        defer { close() }
        for width in [width, 850, 360] {
            view.frame.size.width = width
            let sizes = try mediaSizes(view)
            #expect(sizes.count == 3 && Set(sizes.map(\.width)).count == 1)
            if width == 360 {
                #expect(try sizes[0].width == 240 && table(view).overflow > 0)
            } else if headers == "Before | After", width > 700 {
                #expect(try sizes[0].width > 290 && table(view).overflow == 0)
            } else {
                #expect(try sizes[0].width >= 239 && table(view).overflow == 0)
            }
        }
    }

    /// An icon has its own size in a narrow column, so it does not make the
    /// screenshot beside it smaller, also at a text size where the edges of the
    /// columns are not on whole points by themselves.
    @Test
    func anIconIsNoLimitForAPicture() async throws {
        window.setContentSize(NSSize(width: 800, height: 500))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "pot.png"), size: CGSize(width: 1600, height: 900))
        try MarkdownMediaTests.writePNG(folder.appending(path: "icon.png"), size: CGSize(width: 100, height: 20))
        let view = try await view("| Icon | The screenshot of the garden |\n| --- | --- |\n| ![b](icon.png) | ![a](pot.png) |")
        defer { close() }
        for _ in 0 ..< 4 {
            let sizes = try mediaSizes(view)
            #expect(sizes[1].width > 400 && abs(sizes[0].width - 100 * view.scale) <= 1)
            #expect(view.perform(.zoomIn))
        }
    }

    /// A picture in a section of a cell is a limit only while the section is
    /// open, also for a picture in another row, and also when a long word keeps
    /// the columns as they are.
    @Test
    func aPictureInASectionLimitsItsTableWhileItIsOpen() async throws {
        window.setContentSize(NSSize(width: 800, height: 500))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "pot.png"), size: CGSize(width: 1600, height: 900))
        let picture = "<img src=\"pot.png\" alt=\"a\">"
        let view = try await view("""
        <table><tr><td>A cell with a long text, so that its column is wider than the other column</td>
        <td><details><summary>More</summary>\(picture)</details></td></tr>
        <tr><td>\(picture)</td><td>InternationalizationInternationalizationWords</td></tr></table>
        """)
        defer { close() }
        let text = view.textView
        let closed = try mediaSizes(view)
        #expect(closed.count == 1)
        let place = (text.string as NSString).range(of: "More").location
        let link = try #require(text.textStorage?.attribute(.link, at: place, effectiveRange: nil))
        #expect(view.textView(text, clickedOnLink: link, at: place))
        let open = try mediaSizes(view)
        #expect(open.count == 2 && open[0] == open[1] && open[0].width < closed[0].width - 20)
        #expect(view.textView(text, clickedOnLink: link, at: place))
        #expect(try mediaSizes(view) == closed)
    }

    /// The box of a video that does not play has only a name and a button, so
    /// it does not make a screenshot smaller.
    @Test
    func aVideoBoxIsNoLimitForAPicture() async throws {
        window.setContentSize(NSSize(width: 800, height: 500))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "pot.png"), size: CGSize(width: 1600, height: 900))
        let view = try await view("""
        | The screenshot of the garden | Clip |
        | --- | --- |
        | ![a](pot.png) | <video src="clip.webm"></video> |
        """)
        defer { close() }
        let sizes = try mediaSizes(view)
        #expect(sizes[0].width > sizes[1].width + 50 && sizes[1].width >= 239)
    }

    /// A video that arrives small is no limit any more, so a picture in another
    /// row gets a new size too, while the columns stay the same.
    @Test
    func aSmallVideoGivesAPictureInAnotherRowMoreRoom() async throws {
        window.setContentSize(NSSize(width: 1000, height: 500))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "pot.png"), size: CGSize(width: 1600, height: 900))
        _ = try await MarkdownMediaTests.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 240, height: 136))
        let view = try await view("""
        | A long header of the picture | Clip |
        | --- | --- |
        | ![a](pot.png) | none |
        | none | <video src="clip.mp4"></video> |
        """)
        defer { close() }
        let first = try mediaSizes(view)
        #expect(first[0] == first[1])
        showOffScreen()
        view.textView.placeMedia()
        await wait { ((try? mediaSizes(view)[0].width) ?? 0) > first[0].width + 50 }
        let sizes = try mediaSizes(view)
        #expect(sizes[0].width > first[0].width + 50)
        #expect(sizes[1] == CGSize(width: 240, height: 136))
    }

    /// Sizes that come later start one new measure of the tables after the
    /// change, never one inside it.
    @Test
    func lateSizesOfPicturesMeasureTheTablesOneTime() async throws {
        window.setContentSize(NSSize(width: 900, height: 500))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "pot.png"), size: CGSize(width: 200, height: 100))
        let view = try await view("| A | B | C |\n| --- | --- | --- |\n| ![a](pot.png) | ![b](pot.png) | ![c](pot.png) |")
        defer { close() }
        showOffScreen()
        let text = view.textView
        text.placeMedia()
        let table = try table(view), old = table.minimums
        var changes = 0
        let change = text.onGeometryChange
        text.onGeometryChange = { body in
            // The change of a size measures the tables in one outer change.
            let before = table.minimums
            change(body)
            if table.minimums != before { changes += 1 }
        }
        let storage = try #require(text.textStorage)
        var cells: [MarkdownMediaCell] = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownMediaCell { cells.append(cell) }
        }
        #expect(cells.count == 3)
        for cell in cells {
            cell.scale = 0.5
            cell.onSize()
        }
        #expect(changes == 0 && table.minimums == old)
        await wait { changes > 0 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(changes == 1 && table.minimums != old)
    }

    /// The space of a picture with a size in the file is there before the
    /// picture. When it does not load, its column is as narrow as its words.
    @Test
    func aPictureThatDoesNotLoadGivesItsSpaceBack() async throws {
        window.setContentSize(NSSize(width: 500, height: 500))
        let view = try await view("""
        <table><tr><td><img src="https://127.0.0.1:9/a.png" width="200" height="100" alt="a"></td>
        <td><img src="https://127.0.0.1:9/b.png" alt="b"></td><td>Some words</td></tr></table>
        """)
        defer { close() }
        let first = try mediaSizes(view)
        #expect(first[0] == CGSize(width: 200, height: 100) && first[1].width < 20)
        #expect(try table(view).minimums[0] > 200)
        showOffScreen()
        view.textView.placeMedia()
        await wait { ((try? table(view).minimums[0]) ?? 200) < 60 }
        #expect(try table(view).minimums[0] < 60)
        #expect(try mediaSizes(view)[0].width < 20)
    }

    /// A video of the usual shape moves no row when it loads. A small one gives
    /// its column a new width.
    @Test(arguments: [CGSize(width: 640, height: 360), CGSize(width: 64, height: 36)])
    func aVideoInATableHasItsSpace(size: CGSize) async throws {
        window.setContentSize(NSSize(width: 800, height: 500))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await MarkdownMediaTests.makeClip(at: folder.appending(path: "clip.mp4"), size: size)
        let view = try await view("""
        <table><tr><td><video src="clip.mp4"></video></td><td><video src="clip.webm"></video></td><td>x</td></tr></table>
        """)
        defer { close() }
        let first = try mediaSizes(view)
        let minimum = try table(view).minimums[0]
        #expect(first[0].width >= 240 && minimum > 240)
        showOffScreen()
        view.textView.placeMedia()
        let cells = view.textView.mediaCells
        await wait { cells.allSatisfy { $0.view != nil } && cells[0].measuredWidths == cells[0].widths }
        if size.width > 240 {
            #expect(try mediaSizes(view) == first)
            #expect(try table(view).minimums[0] == minimum)
        } else {
            #expect(try mediaSizes(view)[0] == size)
            #expect(try table(view).minimums[0] < 100)
        }
    }

    /// The rest of a gesture stays with the view that has its start.
    @Test
    func aGestureStaysWithTheTableOfItsStart() async throws {
        window.setContentSize(NSSize(width: 300, height: 400))
        let view = try await view(Self.wideTable + "\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        text.placeMedia()
        let scroller = try #require(text.tableScrollers.first)
        func event(_ point: NSPoint, phase: Int64) throws -> NSEvent {
            let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: -20, wheel3: 0))
            let place = text.convert(point, to: nil)
            event.location = try CGPoint(x: place.x, y: #require(NSScreen.screens.first).frame.maxY - place.y)
            event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            return try #require(NSEvent(cgEvent: event))
        }
        let over = NSPoint(x: scroller.frame.midX, y: scroller.frame.midY)
        let below = NSPoint(x: over.x, y: scroller.frame.maxY + 100)
        #expect(try event(over, phase: 1).phase == .began && event(below, phase: 2).phase == .changed)
        #expect(try text.tableScroller(for: event(over, phase: 1)) === scroller)
        #expect(try text.tableScroller(for: event(below, phase: 2)) === scroller)
        #expect(try text.tableScroller(for: event(below, phase: 1)) == nil)
        #expect(try text.tableScroller(for: event(over, phase: 2)) == nil)
    }

    /// An image is as wide as its room: the pane, not the wide table.
    @Test
    func anImageBesideAWideTableFitsThePane() async throws {
        window.setContentSize(NSSize(width: 300, height: 600))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try MarkdownMediaTests.writePNG(folder.appending(path: "wide.png"), size: CGSize(width: 900, height: 90))
        let word = String(repeating: "Internationalization", count: 2)
        let view = try await view("![Wide](wide.png)\n\n| a | b |\n| --- | --- |\n| \(word) | \(word) |")
        defer { close() }
        let text = view.textView
        text.placeMedia()
        let layoutManager = try #require(text.layoutManager)
        func width() -> CGFloat {
            layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: 1))
            return layoutManager.attachmentSize(forGlyphAt: 0).width
        }
        await wait { width() > 100 }
        #expect(try text.frame.width == columnEnd(view) + MarkdownTextView.margin)
        #expect(width() > 100 && width() <= 300 - 2 * MarkdownTextView.margin)
    }

    /// The rows above and below a section keep the same columns, also when the
    /// table fits before and after the change.
    @Test
    func aSectionInACellMovesAllTheRows() async throws {
        window.setContentSize(NSSize(width: 700, height: 600))
        let long = "Some words that share the width of the pane with the others in the table"
        // The mark is at the left edge of the second column.
        let row = { (first: String, mark: String) in
            "<tr><td>\(first)</td><td>\(mark)</td>" + String(repeating: "<td>\(long)</td>", count: 4) + "</tr>"
        }
        let section = "<details><summary>More</summary>Internationalization</details>"
        let view = try await view("<table>\(row("one", "First"))\(row(section, "Second"))\(row("three", "Third"))</table>")
        defer { close() }
        let text = view.textView
        func lefts() throws -> [CGFloat] {
            try #require(text.layoutManager).ensureLayout(for: #require(text.textContainer))
            return try ["First", "Second", "Third"].map { try rect(of: $0, in: text).minX.rounded() }
        }
        let closed = try lefts()
        #expect(Set(closed).count == 1)
        let place = (text.string as NSString).range(of: "More").location
        let link = try #require(text.textStorage?.attribute(.link, at: place, effectiveRange: nil))
        #expect(view.textView(text, clickedOnLink: link, at: place))
        let open = try lefts()
        #expect(Set(open).count == 1 && open != closed)
        #expect(view.textView(text, clickedOnLink: link, at: place))
        #expect(try lefts() == closed)
    }

    /// A section that opens in a cell can need a wider column.
    @Test
    func aSectionInACellKeepsItsWords() async throws {
        window.setContentSize(NSSize(width: 200, height: 600))
        let view = try await view(
            "<table><tr><td><details><summary>More</summary>Internationalization</details></td><td>b</td></tr></table>"
        )
        defer { close() }
        #expect(view.textView.tables.widest <= 200 - 2 * MarkdownTextView.margin)
        let link = try #require(view.textView.textStorage?.attribute(.link, at: 0, effectiveRange: nil))
        #expect(view.textView(view.textView, clickedOnLink: link, at: 0))
        #expect(view.textView.tables.widest > 200 - 2 * MarkdownTextView.margin)
        #expect(try rect(of: "Internationalization", in: view.textView).height < 30)
    }

    @Test
    func theTextIsOnTextKit1AndHasTheKeys() async throws {
        let view = try await view("# A")
        defer { close() }
        #expect(view.textView.textLayoutManager == nil)
        #expect(!view.textView.drawsBackground && view.textView.enclosingScrollView?.drawsBackground == false)
        #expect(window.firstResponder === view.textView)
    }

    /// Headings, a list and a table, then more lines than a pane shows.
    private static let garden = """
    # Garden Notes

    Plan for the **spring** beds.

    ## Seeds

    - Carrots
    - Beans
    - Peas

    ## Schedule

    | Week | Work |
    | --- | --- |
    | 1 | Dig |
    | 2 | Sow |


    """ + (1 ... 60).map { "Line \($0) of the notes." }.joined(separator: "\n\n")

    /// A new pane slides in: its width goes from 0 to the full one, a frame
    /// at a time, and the read of the file ends in one of the frames.
    @Test(arguments: [0, 1, 4, 8, 14, 20])
    func aFileOpensAtItsTopWhileItsPaneSlidesIn(_ loadedAt: Int) async throws {
        defer { close() }
        let content = try #require(window.contentView)
        let url = try write(Self.garden)
        for width in [478, 1700] as [CGFloat] {
            let view = MarkdownView(url: url)
            let host = MarkdownHostView(frame: NSRect(x: 0, y: 0, width: 0, height: 700))
            host.adopt(view)
            content.addSubview(host)
            view.focus()
            for step in 0 ... 20 {
                if step == loadedAt { await view.waitForLoad() }
                host.setFrameSize(NSSize(width: width * (1 - pow(1 - CGFloat(step) / 20, 3)), height: 700))
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(2))
            }
            let textView = view.textView
            #expect(textView.visibleRect.minY == 0, "width \(width)")
            // AppKit scrolls to the insertion point on its own, for example
            // for an arrow key.
            #expect(textView.selectedRange() == NSRange(location: 0, length: 0), "width \(width)")
            host.removeFromSuperview()
        }
    }

    /// AppKit moves the text when it changes the size of the view.
    @Test(arguments: [0, 1, 2, 3])
    func aSizeChangeKeepsTheTopOfTheFile(_ way: Int) async throws {
        defer { close() }
        let content = try #require(window.contentView)
        let line = "with some words in it so that a narrow view wraps it on many lines."
        let long = (1 ... 60).map { "Paragraph \($0) \(line)" }.joined(separator: "\n\n")
        let mixed = (1 ... 20).map { "## Part \($0)\n\nParagraph \($0) \(line) \(line)\n\n- One \(line)\n- Two" }.joined(separator: "\n\n")
        for (name, text) in [("long", long), ("mixed", mixed), ("garden", Self.garden)] {
            let view = try MarkdownView(url: write(text, "\(name).md"))
            await view.waitForLoad()
            let host = MarkdownHostView()
            host.adopt(view)
            content.addSubview(host)
            let sizes: [NSSize] = switch way {
            case 0: [NSSize(width: 480, height: 700)]
            case 1: [NSSize(width: 240, height: 100), NSSize(width: 480, height: 700)]
            case 2: [NSSize(width: 60, height: 700), NSSize(width: 480, height: 700)]
            default: (1 ... 20).map { NSSize(width: 1700 * (1 - pow(1 - CGFloat($0) / 20, 3)), height: 700) }
            }
            for size in sizes {
                host.setFrameSize(size)
                window.displayIfNeeded()
            }
            #expect(view.textView.visibleRect.minY == 0, "\(name)")
            host.removeFromSuperview()
        }
    }

    /// A tab switch gives the view a new host, which has no size when it
    /// goes into the window. The view keeps its size and its text width
    /// until the host has one (issue 1612).
    @Test
    func aNewHostKeepsTheSizeOfTheViewUntilItHasOne() async throws {
        defer { close() }
        let content = try #require(window.contentView)
        let view = try MarkdownView(url: write(long))
        let first = MarkdownHostView(frame: NSRect(x: 0, y: 0, width: 600, height: 700))
        first.adopt(view)
        content.addSubview(first)
        await view.waitForLoad()
        window.displayIfNeeded()
        let size = view.frame.size
        let textWidth = view.textView.frame.width
        first.removeFromSuperview()
        let second = MarkdownHostView()
        // SwiftUI asks the host for the view before the host is in the
        // window, and the host takes it when it goes in.
        second.adopt(view)
        content.addSubview(second)
        #expect(view.superview === second)
        #expect(view.frame.size == size)
        #expect(view.textView.frame.width == textWidth)
        second.setFrameSize(NSSize(width: 600, height: 700))
        #expect(view.frame == second.bounds)
        second.setFrameSize(NSSize(width: 500, height: 700))
        #expect(view.frame == second.bounds)
        second.setFrameSize(.zero)
        #expect(view.frame.size == NSSize(width: 500, height: 700))
    }

    @Test
    func theViewGoesAwayWithItsHost() async throws {
        defer { close() }
        weak var view: MarkdownView?
        do {
            let held = try await self.view("# A")
            view = held
            held.removeFromSuperview()
            window.makeFirstResponder(nil)
        }
        await wait { view == nil }
        #expect(view == nil)
    }

    @Test
    func theKeysActOnlyInTheDocument() async throws {
        let view = try await view("# A")
        defer { close() }
        window.makeFirstResponder(neighbor)
        #expect(try !window.performKeyEquivalent(with: key("=", code: 24, .command)))
        #expect(view.scale == 1)
    }

    @Test
    func reloadsAndKeepsThePlace() async throws {
        let view = try await view(long)
        defer { close() }
        scroll(view, to: "Paragraph 200.")
        #expect(screenText(view) == "Paragraph 200.\n")
        _ = try write("New text.\n\n" + long)
        await wait { view.textView.string.hasPrefix("New text.") }
        #expect(screenText(view) == "Paragraph 200.\n")
    }

    /// The stamp of the picture changes with what the view shows, and not
    /// with a picture.
    @Test
    func thePictureStampChangesOnlyWithWhatTheViewShows() async throws {
        let view = try await view(long)
        defer { close() }
        var stamp = view.pictureStamp
        func changed() -> Bool {
            defer { stamp = view.pictureStamp }
            return view.pictureStamp != stamp
        }
        _ = view.picture()
        _ = view.picture()
        #expect(!changed())
        scroll(view, to: "Paragraph 200.")
        #expect(changed())
        view.setFrameSize(NSSize(width: 700, height: 600))
        #expect(changed())
        view.setFrameSize(NSSize(width: 700, height: 600))
        #expect(!changed())
        view.textView.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(changed())
        // An image that arrived and the colors of code ask the text to draw
        // again.
        view.textView.needsDisplay = true
        #expect(changed())
        view.appearance = NSAppearance(named: view.effectiveAppearance.isDark ? .aqua : .darkAqua)
        #expect(changed())
        _ = try write("New text.\n\n" + long)
        await wait { view.textView.string.hasPrefix("New text.") }
        #expect(changed())
        _ = view.picture()
        #expect(!changed())
    }

    /// A video is a black box in a bitmap of its view. The picture draws
    /// the still of its frame there: the first frame of a video that did
    /// not play, then the frame where it stops (issue 1273).
    @Test
    func thePictureHasTheStillOfEachVideo() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await MarkdownMediaTests.makeClip(
            at: folder.appending(path: "clip.mp4"), size: CGSize(width: 320, height: 180), level: { Int32(120 + $0 * 10) }
        )
        let view = try await view("Text.\n\n<video src=\"clip.mp4\" controls></video>\n\nMore text.")
        defer { close() }
        let cell = try #require(view.textView.mediaCells.first)
        // A picture places the cells, as a sample of a card does.
        _ = view.picture()
        await wait { cell.player?.still != nil }
        let player = try #require(cell.player)
        _ = view.picture()
        let video = try #require(cell.view as? MarkdownPlayerView)
        #expect(!player.isPlaying)
        func level() throws -> CGFloat {
            let picture = try #require(view.picture())
            let scale = CGFloat(picture.pixelsWide) / view.bounds.width
            let center = view.convert(NSPoint(x: video.bounds.midX, y: video.bounds.midY), from: video)
            let color = try #require(picture.colorAt(x: Int(center.x * scale), y: Int((view.bounds.height - center.y) * scale)))
            let rgb = try #require(color.usingColorSpace(.deviceRGB))
            #expect(rgb.alphaComponent > 0.99)
            return rgb.greenComponent
        }
        let first = try level()
        // The color of the video goes through its color space, so the level
        // is not the byte of the frame. The box of the player is black.
        #expect(first > 0.3, "the first frame, not the black of the player: \(first)")

        // The scrubber of the controls moves a video that does not play.
        let stamp = view.pictureStamp
        await player.player.seek(to: CMTime(value: 5, timescale: 10), toleranceBefore: .zero, toleranceAfter: .zero)
        await wait { view.pictureStamp != stamp }
        #expect(view.pictureStamp != stamp, "a new still is a new picture")
        let stopped = try level()
        #expect(stopped > first + 0.1, "the frame where the video stopped: \(stopped), after \(first)")
    }

    /// The pane draws a video on the black box of the player, because
    /// AVPlayerView has no public setting for a clear background. The card
    /// draws the same black under the still: the bars of a video of another
    /// shape, and the clear part of a video with an alpha channel (UI review
    /// of PR 1291).
    @Test
    func theStillOfAVideoIsOnTheBlackBoxOfThePlayer() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await MarkdownMediaTests.makeClip(
            at: folder.appending(path: "wide.mp4"), size: CGSize(width: 320, height: 160), level: { _ in 160 }
        )
        let alpha = try await MarkdownMediaTests.makeAlphaClip(
            at: folder.appending(path: "alpha.mov"),
            size: CGSize(width: 320, height: 160)
        )
        // Each box is square, so a video of 2:1 has a bar above and below.
        var source = "<video src=\"wide.mp4\" width=\"200\" height=\"200\" controls></video>"
        if alpha != nil { source += "\n\n<video src=\"alpha.mov\" width=\"200\" height=\"200\" controls></video>" }
        let view = try await view(source)
        defer { close() }
        let cells = view.textView.mediaCells
        _ = view.picture()
        await wait { cells.allSatisfy { $0.player?.still != nil } }
        #expect(cells.allSatisfy { $0.player?.still != nil })
        _ = view.picture()
        let picture = try #require(view.picture())
        let scale = CGFloat(picture.pixelsWide) / view.bounds.width
        func color(_ video: NSView, _ x: CGFloat, _ y: CGFloat) throws -> NSColor {
            // x and y are fractions of the box, from its top left.
            let box = view.convert(video.bounds, from: video)
            let point = NSPoint(x: box.minX + box.width * x, y: box.maxY - box.height * y)
            let color = try #require(picture.colorAt(x: Int(point.x * scale), y: Int((view.bounds.height - point.y) * scale)))
            return try #require(color.usingColorSpace(.deviceRGB))
        }
        func isBlack(_ color: NSColor) -> Bool {
            color.alphaComponent > 0.99 && max(color.redComponent, color.greenComponent, color.blueComponent) < 0.05
        }
        let wide = try #require(cells.first?.view as? MarkdownPlayerView)
        #expect(try isBlack(color(wide, 0.5, 0.1)), "the bar above the video")
        #expect(try isBlack(color(wide, 0.5, 0.9)), "the bar below the video")
        #expect(try color(wide, 0.5, 0.5).greenComponent > 0.3, "the frame")
        if alpha != nil {
            let clear = try #require(cells.last?.view as? MarkdownPlayerView)
            #expect(try isBlack(color(clear, 0.25, 0.5)), "the clear half of the video")
            #expect(try color(clear, 0.75, 0.5).greenComponent > 0.3, "the opaque half")
        }
    }

    /// A video that plays keeps its still, so a card that stays up makes no
    /// new picture for each frame. A preview that starts and a pause each
    /// take a new still (issue 1273).
    @Test
    func aVideoThatPlaysKeepsItsStillUntilAPreviewStartsOrItStops() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await MarkdownMediaTests.makeClip(
            at: folder.appending(path: "clip.mp4"), size: CGSize(width: 320, height: 180), level: { Int32(100 + $0 * 15) }
        )
        let view = try await view("Text.\n\n<video src=\"clip.mp4\" autoplay loop></video>")
        defer { close() }
        view.textView.reduceMotion = { false }
        view.textView.isWindowVisible = { _ in true }
        let cell = try #require(view.textView.mediaCells.first)
        _ = view.picture()
        await wait { cell.player?.still != nil }
        _ = view.picture()
        let player = try #require(cell.player)
        await wait { player.isPlaying }
        #expect(player.isPlaying)
        let first = try #require(player.still)

        for _ in 0 ..< 5 {
            try await Task.sleep(for: .milliseconds(80))
            _ = view.picture()
        }
        #expect(player.isPlaying)
        #expect(player.still === first, "a sample of a video that plays makes no new still")

        view.takeVideoStills()
        await wait { player.still !== first }
        let started = try #require(player.still)
        #expect(started !== first, "a preview that starts takes a new still")

        try await Task.sleep(for: .milliseconds(150))
        player.player.pause()
        await wait { player.still !== started }
        #expect(player.still !== started, "a pause takes a new still")
    }

    /// A card plays the video that the pane plays, at the place of its still
    /// in the picture. A video that the pane does not show gives no video to
    /// the card: its still stays (issue 1309).
    @Test
    func aVideoOnTheScreenGoesToTheCardAtThePlaceOfItsStill() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await MarkdownMediaTests.makeClip(
            at: folder.appending(path: "clip.mp4"), size: CGSize(width: 320, height: 180), level: { _ in 160 }
        )
        let view = try await view("Text.\n\n<video src=\"clip.mp4\" width=\"320\" height=\"180\" autoplay loop></video>")
        defer { close() }
        view.textView.reduceMotion = { false }
        var visible = false
        view.textView.isWindowVisible = { _ in visible }
        let cell = try #require(view.textView.mediaCells.first)
        _ = view.picture()
        await wait { cell.player != nil }
        _ = view.picture()
        #expect(view.previewVideos().isEmpty, "a pane that no window shows plays nothing")

        visible = true
        _ = view.picture()
        let player = try #require(cell.player)
        let videos = view.previewVideos()
        try #require(videos.count == 1)
        let video = try #require(videos.first)
        #expect(video.video === player, "the card shows the pane's own player")
        let box = try view.convert(#require(cell.view).bounds, from: cell.view)
        let expected = CGRect(
            x: box.minX / view.bounds.width,
            y: (view.bounds.height - box.maxY) / view.bounds.height,
            width: box.width / view.bounds.width,
            height: box.height / view.bounds.height
        )
        #expect(abs(video.frame.minX - expected.minX) < 0.001 && abs(video.frame.minY - expected.minY) < 0.001)
        #expect(abs(video.frame.width - expected.width) < 0.001 && abs(video.frame.height - expected.height) < 0.001)
        #expect(video.clip.contains(video.frame))
        #expect(abs(video.cornerRadius * view.bounds.width - MarkdownPlayerView.cornerRadius) < 0.001)

        // The window goes away: the pane pauses the video. The card plays
        // the paused player until the still has the frame where it stopped,
        // so it does not go back to an older still.
        await wait { player.still != nil }
        try await Task.sleep(for: .milliseconds(150))
        visible = false
        _ = view.picture()
        #expect(!player.isPlaying)
        #expect(view.previewVideos().count == 1, "the card keeps the paused frame until the new still")
        await wait { view.previewVideos().isEmpty }
        #expect(view.previewVideos().isEmpty, "then the card shows the still")
    }

    /// The picture is the text and the outline's lines, one line for each
    /// heading. A bitmap of the whole view also draws the outline's hidden
    /// panel, over the lines and the start of the text.
    @Test
    func thePictureIsTheTextAndTheOutlineLines() async throws {
        let text = (0 ..< 40)
            .map { "\($0.isMultiple(of: 2) ? "#" : "##") Heading \($0)\n\nParagraph \($0), with words that reach past the outline's panel."
            }
            .joined(separator: "\n\n")
        let view = try await view(text)
        defer { close() }
        view.layoutSubtreeIfNeeded()
        #expect(!view.outlineView.isHidden)
        // A panel that opened and closed has its rows and its frame.
        view.outlineView.reduceMotion = { true }
        view.outlineView.setOpen(true)
        view.outlineView.setOpen(false)
        await wait { view.outlineView.panel.isHidden }
        #expect(view.outlineView.panel.frame.width > 0)
        let picture = try #require(view.picture())
        let whole = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: whole)
        #expect(picture.pixelsWide == whole.pixelsWide && picture.pixelsHigh == whole.pixelsHigh)
        let scale = CGFloat(picture.pixelsWide) / view.bounds.width
        func alpha(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> CGFloat {
            rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
        }
        // Down the middle of the lines: a gap between each two lines. From
        // the top, a line of a higher heading is longer, and the line of the
        // current heading (the first) is darker.
        let lines = view.convert(view.outlineView.linesView.bounds, from: view.outlineView.linesView)
        let column = Int(lines.midX * scale)
        var inked = false
        var drawn: [(width: Int, alpha: CGFloat)] = []
        for y in Int((view.bounds.height - lines.maxY) * scale) ..< Int((view.bounds.height - lines.minY) * scale) {
            let ink = alpha(picture, column, y) > 0.1
            if ink, !inked {
                let row = Int(lines.minX * scale) ..< Int(lines.maxX * scale)
                drawn.append((row.count { alpha(picture, $0, y + 1) > 0.1 }, alpha(picture, column, y + 1)))
            }
            inked = ink
        }
        #expect(drawn.count == view.outlineView.headings.count)
        #expect(drawn.indices.dropLast().allSatisfy { index in
            index.isMultiple(of: 2) ? drawn[index].width > drawn[index + 1].width : drawn[index].width < drawn[index + 1].width
        })
        #expect(view.outlineView.current == 0)
        #expect(drawn.count > 1 && drawn[0].alpha > drawn[2].alpha)
        // The text is the same as in the bitmap of the whole view, right of
        // the hidden panel, which that bitmap also draws.
        let panel = view.convert(view.outlineView.panel.frame, from: view.outlineView)
        var differ = 0
        var inkedText = 0
        for x in stride(from: Int(max(lines.maxX, panel.maxX) * scale) + 10, to: picture.pixelsWide - 40, by: 3) {
            for y in stride(from: 0, to: picture.pixelsHigh, by: 3) {
                let a = alpha(picture, x, y)
                if a > 0.2 { inkedText += 1 }
                if abs(a - alpha(whole, x, y)) > 0.1 { differ += 1 }
            }
        }
        #expect(inkedText > 100)
        #expect(differ == 0)
    }

    /// Edit → Copy is on with a selection, and Paste is off: the text is
    /// read-only. AppKit's own validation of the text view decides both.
    @Test
    func copyIsOnWithASelectionAndPasteIsOff() async throws {
        let view = try await view("Some text.")
        defer { close() }
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        let paste = NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        #expect(!view.textView.validateMenuItem(copy))
        view.textView.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(view.textView.validateMenuItem(copy))
        #expect(!view.textView.validateMenuItem(paste))
    }

    @Test
    func aFileThatIsGoneKeepsItsText() async throws {
        let view = try await view("# A")
        defer { close() }
        try FileManager.default.removeItem(at: view.url)
        view.reload()
        await view.waitForLoad()
        #expect(view.textView.string == "A\n")
        #expect(view.content == .text("# A"))
        try Data("# B".utf8).write(to: view.url)
        await wait { view.textView.string == "B\n" }
        #expect(view.textView.string == "B\n")
    }

    @Test
    func aSectionThatTheUserOpensDuringAReloadStaysOpen() async throws {
        let section = "<details><summary>More</summary>\n\ninside\n\n</details>"
        let view = try await view(section)
        defer { close() }
        _ = try write("first\n\n" + section)
        view.reload()
        view.follow(.section("0#More"))
        await view.waitForLoad()
        #expect(view.textView.string.hasPrefix("first"))
        #expect(view.textView.string.contains("inside"))
    }

    @Test
    func aChangeDuringTheFirstReadShows() async throws {
        // The parse of this file takes longer than the wait below.
        let url = try write(String(repeating: "Some *old* text.\n\n", count: 30000))
        let view = MarkdownView(url: url)
        defer { close() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(view.content == nil)
        _ = try write("# New")
        await wait { view.textView.string == "New\n" }
        #expect(view.textView.string == "New\n")
    }

    @Test
    func textSizeKeepsThePlace() async throws {
        let view = try await view(long)
        defer { close() }
        scroll(view, to: "Paragraph 200.")
        #expect(try window.performKeyEquivalent(with: key("=", code: 24, .command)))
        #expect(view.scale > 1)
        #expect(screenText(view) == "Paragraph 200.\n")
        #expect(try window.performKeyEquivalent(with: key("0", code: 29, .command)))
        #expect(view.scale == 1)
    }

    @Test
    func aSectionChangesOnlyItsOwnText() async throws {
        let view = try await view("before\n\n<details><summary>More</summary>\n\ninside\n\n</details>\n\nafter")
        defer { close() }
        let before = view.textView.string
        view.follow(.section("0#More"))
        #expect(view.textView.string == before.replacing("More\n", with: "More\ninside\n"))
        view.follow(.section("0#More"))
        #expect(view.textView.string == before)
    }

    @Test
    func aLinkIntoAClosedSectionOpensIt() async throws {
        let view = try await view("<details><summary>More</summary>\n\n\(long)\n\n## Deep\n\n\(long)</details>\n")
        defer { close() }
        // As a click on the link does it.
        #expect(view.textView(view.textView, clickedOnLink: "#deep", at: 0))
        #expect(view.textView.string.contains("Deep"))
        #expect(view.textView.visibleRect.contains(NSPoint(x: 10, y: view.textView.top(
            ofCharacterAt: (view.textView.string as NSString).range(of: "Deep").location
        ) + 1)))
    }

    @Test
    func backAndForwardGoToThePlaceInTheOtherFile() async throws {
        let other = try write(long, "b.md")
        let view = try await view(long)
        defer { close() }
        let first = view.url
        var visited: [URL] = []
        view.onNavigate = { visited.append(view.url) }
        #expect(!view.canGoBack)
        scroll(view, to: "Paragraph 200.")
        view.follow(.document(other, anchor: nil))
        await view.waitForLoad()
        #expect(screenText(view) == "Paragraph 0.\n")
        scroll(view, to: "Paragraph 100.")
        view.goBack()
        await view.waitForLoad()
        #expect(screenText(view) == "Paragraph 200.\n")
        #expect(!view.canGoBack)
        view.goForward()
        await view.waitForLoad()
        #expect(screenText(view) == "Paragraph 100.\n")
        #expect(visited == [other, first, other])
        view.goBack()
        view.follow(.document(other, anchor: nil))
        #expect(!view.canGoForward, "a new link ends the way forward")
    }

    @Test
    func commandLeftAndRightGoBackAndForward() async throws {
        let other = try write("# B", "b.md")
        let view = try await view("# A")
        defer { close() }
        let first = view.url
        let left = try key("\u{F702}", code: 123, [.command, .function, .numericPad])
        let right = try key("\u{F703}", code: 124, [.command, .function, .numericPad])
        #expect(!window.performKeyEquivalent(with: left), "with nothing to go back to, the key is free")
        view.follow(.document(other, anchor: nil))
        await view.waitForLoad()
        #expect(window.performKeyEquivalent(with: left))
        await view.waitForLoad()
        #expect(view.url == first)
        #expect(window.performKeyEquivalent(with: right))
        await view.waitForLoad()
        #expect(view.url == other)
        #expect(!window.performKeyEquivalent(with: right))
    }

    @Test
    func commandLeftInTheFindFieldIsNotBack() async throws {
        let other = try write("# B", "b.md")
        let view = try await view("# A")
        defer { close() }
        view.follow(.document(other, anchor: nil))
        await view.waitForLoad()
        #expect(try window.performKeyEquivalent(with: key("f", code: 3, .command)))
        await wait { window.firstResponder !== view.textView }
        #expect(window.firstResponder !== view.textView)
        _ = try window.performKeyEquivalent(with: key("\u{F702}", code: 123, [.command, .function, .numericPad]))
        #expect(view.url == other)
    }

    @Test
    func openShowsAnotherFileWithBackAndNoNavigateCall() async throws {
        let other = try write("# B", "b.md")
        let view = try await view("# A")
        defer { close() }
        var navigated = 0
        view.onNavigate = { navigated += 1 }
        view.open(other)
        await view.waitForLoad()
        #expect(view.url == other)
        #expect(view.canGoBack)
        #expect(navigated == 0, "a change that the model made goes back to no model")
        view.open(other)
        #expect(view.canGoBack)
    }

    @Test
    func theKeysOfTheTerminalStayFree() async throws {
        _ = try await view("# A")
        defer { close() }
        #expect(try !window.performKeyEquivalent(with: key("[", code: 33, .command)))
        #expect(try !window.performKeyEquivalent(with: key("r", code: 15, .command)))
    }

    @Test
    func spaceAndTheArrowsScroll() async throws {
        let view = try await view(long)
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        try view.textView.keyDown(with: key("\u{F701}", code: 125, [.function, .numericPad]))
        let line = clip.bounds.minY
        #expect(line > 0)
        try view.textView.keyDown(with: key(" ", code: 49, []))
        await wait { clip.bounds.minY > line + 300 }
        #expect(clip.bounds.minY > line + 300)
        try view.textView.keyDown(with: key(" ", code: 49, .shift))
        await wait { clip.bounds.minY < line + 100 }
        #expect(clip.bounds.minY < line + 100)
    }

    @Test
    func openInEditorUsesTheFile() async throws {
        let view = try await view("# A")
        defer { close() }
        var opened: URL?
        view.openInEditor = { opened = $0 }
        #expect(try window.performKeyEquivalent(with: key("e", code: 14, .command)))
        #expect(opened == view.url)
    }

    /// The Edit pill, the context menu and ⌘E are one function (issue 1039).
    @Test
    func editOpensTheFileThatTheViewShows() async throws {
        let view = try await view("# A")
        defer { close() }
        var opened: [URL] = []
        view.openInEditor = { opened.append($0) }
        view.edit()
        #expect(try window.performKeyEquivalent(with: key("e", code: 14, .command)))
        #expect(opened == [view.url, view.url])
    }

    @Test
    func escapeClosesTheFindBarThenAsksTheHost() async throws {
        let view = try await view("# A")
        defer { close() }
        var escapes = 0
        view.onEscape = { escapes += 1 }
        let scrollView = try #require(view.textView.enclosingScrollView)
        #expect(try window.performKeyEquivalent(with: key("f", code: 3, .command)))
        #expect(scrollView.isFindBarVisible)
        try view.textView.keyDown(with: key("\u{1B}", code: 53, []))
        #expect(!scrollView.isFindBarVisible)
        #expect(escapes == 0)
        try view.textView.keyDown(with: key("\u{1B}", code: 53, []))
        #expect(escapes == 1)
    }

    /// How the user closes the find bar while the keys are in its field.
    enum FindBarClose: CaseIterable {
        case escape
        case done
    }

    /// A second document of the tab never takes the keys, not even for a
    /// moment: a pane that takes them gets the focus, and that ends the zoom.
    @Test(arguments: FindBarClose.allCases)
    func closingTheFindBarGivesTheKeysToItsOwnText(_ close: FindBarClose) async throws {
        let other = try MarkdownView(url: write("# B", "b.md"))
        other.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
        window.contentView?.addSubview(other)
        await other.waitForLoad()
        let view = try await view("# A")
        defer { self.close() }
        var othersFocus = 0
        other.onFocus = { othersFocus += 1 }
        let scrollView = try #require(view.textView.enclosingScrollView)
        #expect(view.perform(.find))
        let bar = try #require(scrollView.findBarView)
        await wait { (window.firstResponder as? NSView)?.isDescendant(of: bar) == true }
        #expect((window.firstResponder as? NSView)?.isDescendant(of: bar) == true)
        func views(in view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(views)
        }
        switch close {
        case .escape:
            let editor = try #require(window.firstResponder as? NSTextView)
            try editor.keyDown(with: key("\u{1B}", code: 53, []))
        case .done:
            let done = try #require(views(in: bar).compactMap { $0 as? NSButton }.first { $0.title == "Done" })
            done.performClick(nil)
        }
        await wait { !scrollView.isFindBarVisible }
        #expect(!scrollView.isFindBarVisible)
        await wait { window.firstResponder === view.textView }
        #expect(window.firstResponder === view.textView)
        #expect(othersFocus == 0)
    }

    /// The text of an image's cell and its alt text, which follows it.
    private func imageRange(_ view: MarkdownView, label: String) -> NSRange {
        (view.textView.string as NSString).range(of: "\u{FFFC}\(label)")
    }

    /// The find bar finds the alt text of an image, and the match selects
    /// the image (issue 1043). The alt text draws nothing.
    @Test
    func findReachesTheAltTextOfAnImage() async throws {
        let view = try await view("before ![A grey cat](cat.png) after\n\n<video src=\"clip.webm\"></video>")
        defer { close() }
        let text = view.textView
        // `MarkdownTextFinder.h` declares these two methods of the text view.
        #expect(NSTextView.instancesRespond(to: NSSelectorFromString("rectsForCharacterRange:")))
        #expect(NSTextView.instancesRespond(to: NSSelectorFromString("drawCharactersInRange:forContentView:")))
        let image = imageRange(view, label: "A grey cat")
        #expect(image.location != NSNotFound)
        let video = imageRange(view, label: "clip.webm")
        #expect(video.location != NSNotFound)
        // The label has no glyph, so it takes no space.
        let layoutManager = try #require(text.layoutManager)
        for index in image.location + 1 ..< NSMaxRange(image) {
            #expect(layoutManager.propertyForGlyph(at: layoutManager.glyphIndexForCharacter(at: index)) == .null)
        }
        // A match in the label is at the place of the cell.
        let cellGlyph = layoutManager.glyphIndexForCharacter(at: image.location)
        let cellRect = try layoutManager.boundingRect(
            forGlyphRange: NSRange(location: cellGlyph, length: 1),
            in: #require(text.textContainer)
        )
        .offsetBy(dx: text.textContainerOrigin.x, dy: text.textContainerOrigin.y)
        let matchRects = try #require(text.rects(forCharacterRange: NSRange(location: image.location + 3, length: 3)))
        #expect(matchRects.map(\.rectValue) == [cellRect])

        let scrollView = try #require(text.enclosingScrollView)
        #expect(try window.performKeyEquivalent(with: key("f", code: 3, .command)))
        #expect(scrollView.isFindBarVisible)
        func field(in view: NSView?) -> NSSearchField? {
            guard let view else { return nil }
            return view as? NSSearchField ?? view.subviews.lazy.compactMap(field(in:)).first
        }
        let search = try #require(field(in: scrollView.findBarView))
        for (query, range) in [("grey cat", image), ("clip.web", video)] {
            text.setSelectedRange(NSRange(location: 0, length: 0))
            // Type the text in the field and press Return, as a user does.
            #expect(window.makeFirstResponder(search))
            let editor = try #require(search.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(query, replacementRange: editor.selectedRange())
            editor.insertNewline(nil)
            await wait { text.selectedRange() == range }
            #expect(text.selectedRange() == range, "\(query)")
        }
    }

    /// VoiceOver reads the alt text of an image and the label of a video as
    /// text of the document.
    @Test
    func voiceOverReadsTheAltTextOfAnImage() async throws {
        let view = try await view("before ![A grey cat](cat.png) after\n\n<video src=\"clip.webm\"></video>")
        defer { close() }
        let text = view.textView
        let value = try #require(text.accessibilityValue())
        #expect(value.contains("A grey cat"))
        #expect(value.contains("clip.webm"))
        let image = imageRange(view, label: "A grey cat")
        let label = NSRange(location: image.location + 1, length: image.length - 1)
        #expect(text.accessibilityString(for: label) == "A grey cat")
        // A copy has the label once.
        text.selectAll(nil)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(text.writeSelection(to: pasteboard, type: .string))
        #expect(pasteboard.string(forType: .string) == "before A grey cat after\nclip.webm\n")
    }

    /// A selection that touches an image takes its cell and its whole alt
    /// text, and a caret never stands in the alt text.
    @Test
    func aSelectionTakesTheWholeImage() async throws {
        let view = try await view("a ![Cat](cat.png) b")
        defer { close() }
        let text = view.textView
        let image = imageRange(view, label: "Cat")
        text.setSelectedRange(NSRange(location: image.location + 2, length: 1))
        #expect(text.selectedRange() == image)
        text.setSelectedRange(NSRange(location: 0, length: image.location + 1))
        #expect(text.selectedRange() == NSRange(location: 0, length: NSMaxRange(image)))
        text.setSelectedRange(NSRange(location: image.location + 2, length: 0))
        #expect(text.selectedRange() == NSRange(location: NSMaxRange(image), length: 0))
        text.setSelectedRange(NSRange(location: 0, length: 1))
        #expect(text.selectedRange() == NSRange(location: 0, length: 1))
        // Option-Left from after the image goes before it.
        text.setSelectedRange(NSRange(location: NSMaxRange(image), length: 0))
        text.moveWordLeft(nil)
        #expect(text.selectedRange().location <= image.location)
        text.setSelectedRange(NSRange(location: NSMaxRange(image), length: 0))
        text.moveLeft(nil)
        #expect(text.selectedRange().location <= image.location)
    }

    /// The label takes no height: a line with only an image is as high as
    /// the same line with no label.
    @Test
    func theLabelOfAnImageTakesNoSpace() throws {
        func lineHeight(keepsLabel: Bool) throws -> CGFloat {
            let text = NSMutableAttributedString(attributedString: MarkdownBuilder(
                outline: MarkdownOutline(MarkdownParser.parse("![A grey cat](cat.png)\n\nafter")), document: folder.appending(path: "a.md")
            ).build())
            if !keepsLabel {
                text
                    .enumerateAttribute(
                        .markdownMediaLabel,
                        in: NSRange(location: 0, length: text.length),
                        options: .reverse
                    ) { value, range, _ in
                        if value != nil { text.deleteCharacters(in: range) }
                    }
            }
            let view = MarkdownTextView.make()
            view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            view.textStorage?.setAttributedString(text)
            let layoutManager = try #require(view.layoutManager)
            let glyph = layoutManager.glyphIndexForCharacter(at: 0)
            return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).height
        }
        #expect(try lineHeight(keepsLabel: true) == lineHeight(keepsLabel: false))
    }

    /// A trailing space of the alt text does not take the space before the
    /// next word.
    @Test
    func aSpaceAfterTheAltTextStays() {
        let text = MarkdownBuilder(
            outline: MarkdownOutline(MarkdownParser.parse("![cat ](cat.png) after")), document: folder.appending(path: "a.md")
        ).build()
        #expect(text.string.hasPrefix("\u{FFFC}cat after"))
    }

    @Test
    func aFileThatIsNotTextShowsTheEmptyState() async throws {
        _ = try write("")
        let url = folder.appending(path: "b.md")
        try Data([0xFF, 0x00]).write(to: url)
        let view = try await view(url)
        defer { close() }
        #expect(view.content == .notText)
        #expect(view.textView.window == nil)
        #expect(window.firstResponder === view)
        try Data("# Text".utf8).write(to: url)
        await wait { view.textView.window != nil }
        #expect(view.textView.string == "Text\n")
        #expect(window.firstResponder === view.textView)
    }

    @Test
    func theRotorFindsTheHeadings() async throws {
        let view = try await view("# One\n\ntext\n\n## Two\n\n## Three")
        defer { close() }
        let text = view.textView
        func title(_ range: NSRange?) -> String? {
            range.map { (text.string as NSString).substring(with: $0) }
        }
        let first = text.heading(from: nil, forward: true)
        #expect(title(first) == "One")
        let second = text.heading(from: first, forward: true)
        #expect(title(second) == "Two")
        #expect(title(text.heading(from: second, forward: true)) == "Three")
        #expect(title(text.heading(from: second, forward: false)) == "One")
        #expect(title(text.heading(from: nil, forward: true, filter: "thr")) == "Three")
        #expect(text.accessibilityCustomRotors().contains { $0.type == .heading })
    }

    @Test
    func copyPutsTabsBetweenCellsAndLeavesOutSymbols() async throws {
        let view = try await view("| a | b |\n| --- | --- |\n| c | d |\n\n- [x] done\n\n> [!NOTE]\n> text")
        defer { close() }
        view.textView.selectAll(nil)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(view.textView.writeSelection(to: pasteboard, type: .string))
        #expect(pasteboard.string(forType: .string) == "a\tb\nc\td\n\ndone\nNote\ntext\n")
    }

    @Test
    func theParagraphsOfACellStayInItInACopy() {
        let source = "<table><tr><td><p>a</p><p>b</p></td><td>c</td></tr></table>"
        let text = MarkdownBuilder(outline: MarkdownOutline(MarkdownParser.parse(source)), document: MarkdownBuilderTests.document).build()
        #expect(MarkdownTextView.plainText(of: text).hasPrefix("a b\tc\n"))
    }

    @Test(arguments: [("abcd", "abXcd", 1, 1), ("abcd", "abXcd", 3, 4), ("abcd", "abcd", 2, 2), ("abcdef", "af", 3, 1), ("ab", "", 1, 0)])
    func anIndexFollowsTheText(_ old: String, _ new: String, _ index: Int, _ expected: Int) {
        #expect(MarkdownView.index(index, from: old, to: new) == expected)
    }

    // MARK: Code color

    /// The color that a text draws with, when it is not its own color.
    private func codeColor(of text: String, in view: MarkdownView) -> NSColor? {
        let range = (view.textView.string as NSString).range(of: text)
        guard let layoutManager = view.textView.layoutManager as? MarkdownLayoutManager else { return nil }
        var effective = NSRange(location: 0, length: (view.textView.string as NSString).length)
        let attributes = layoutManager.layoutManager(
            layoutManager, shouldUseTemporaryAttributes: [:], forDrawingToScreen: true, atCharacterIndex: range.location,
            effectiveRange: &effective
        )
        #expect(effective == range)
        return attributes?[.foregroundColor] as? NSColor
    }

    private let code = "```swift\nlet a = 1\n```\n\n```swift\nvar b = 2\n```\n\n```nu\nlet c = 3\n```"

    @Test
    func codeGetsItsColorsWithNoNewText() async throws {
        let view = try await view(code)
        defer { close() }
        let text = NSAttributedString(attributedString: view.textView.attributedString())
        await view.waitForColor()
        #expect(codeColor(of: "let", in: view) == .systemPurple)
        #expect(codeColor(of: "1", in: view) == .systemBlue)
        #expect(codeColor(of: "var", in: view) == .systemPurple)
        #expect(codeColor(of: "let c = 3", in: view) == nil)
        #expect(view.textView.attributedString() == text)
    }

    @Test
    func knownCodeHasItsColorsAtOnceInANewText() async throws {
        let view = try await view(code)
        defer { close() }
        await view.waitForColor()
        #expect(view.perform(.zoomIn))
        #expect(codeColor(of: "let", in: view) == .systemPurple)
        _ = try write("New.\n\n" + code.replacingOccurrences(of: "var b", with: "func b"))
        await wait { view.textView.string.hasPrefix("New.") }
        #expect(codeColor(of: "let", in: view) == .systemPurple)
        await view.waitForColor()
        #expect(codeColor(of: "func", in: view) == .systemPurple)
    }

    @Test
    func codeInASectionGetsItsColorsWhenItOpens() async throws {
        let view = try await view("<details><summary>S</summary>\n\n```swift\nlet a = 1\n```\n\n</details>\n\n```swift\nvar b = 2\n```")
        defer { close() }
        let key = try #require(view.textView.attributedString().attribute(.link, at: 0, effectiveRange: nil) as? String)
        view.follow(MarkdownLink(key, from: view.url))
        await view.waitForColor()
        #expect(codeColor(of: "let", in: view) == .systemPurple)
        #expect(codeColor(of: "var", in: view) == .systemPurple)
    }

    @Test
    func aSectionThatOpensDuringTheColoringKeepsTheColors() async throws {
        let view = try await view("<details><summary>S</summary>\n\n```swift\nlet a = 1\n```\n\n</details>\n\n```swift\nvar b = 2\n```")
        defer { close() }
        let key = try #require(view.textView.attributedString().attribute(.link, at: 0, effectiveRange: nil) as? String)
        for _ in 0 ..< 3 {
            view.follow(MarkdownLink(key, from: view.url))
        }
        await view.waitForColor()
        #expect(codeColor(of: "let", in: view) == .systemPurple)
        #expect(codeColor(of: "var", in: view) == .systemPurple)
    }

    @Test
    func theRestStaysPlainAfterASlowBlock() async throws {
        let view = try MarkdownView(url: write(code))
        defer { close() }
        view.highlighter = MarkdownHighlighter(longestTime: .zero)
        await view.waitForLoad()
        await view.waitForColor()
        #expect(codeColor(of: "let", in: view) == .systemPurple)
        #expect(codeColor(of: "var b = 2", in: view) == nil)
    }

    /// AppKit asks the layout manager for the colors while it draws.
    @Test
    func theScreenHasTheColorsOfCode() async throws {
        func hasColor(_ text: String) async throws -> Bool {
            let view = try await view(text)
            defer { view.removeFromSuperview() }
            await view.waitForColor()
            let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            for x in 0 ..< image.pixelsWide {
                for y in 0 ..< min(200, image.pixelsHigh) {
                    if let color = image.colorAt(x: x, y: y), color.alphaComponent > 0.5, color.saturationComponent > 0.3 { return true }
                }
            }
            return false
        }
        defer { close() }
        #expect(try await hasColor("```swift\nlet let let\n```"))
        #expect(try await !hasColor("```\nlet let let\n```"))
    }

    // MARK: The zoom (issue 1090)

    /// A pinch zooms the picture about the point, and the text keeps its
    /// layout: the text view and its column keep their width.
    @Test
    func aPinchZoomsAboutThePointWithNoNewLayout() async throws {
        let view = try await view("# Title\n\n" + long)
        defer { close() }
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        let width = text.frame.width
        let column = try #require(text.textContainer).size.width
        let glyphs = try #require(text.layoutManager).numberOfGlyphs
        // A text point, and its place in the view from the top left, as a
        // pinch gives it.
        let target = NSPoint(x: 300, y: 200)
        let inView = view.convert(target, from: text)
        let point = NSPoint(x: inView.x, y: view.isFlipped ? inView.y : view.bounds.height - inView.y)
        let flatOffset = view.zoomOffset
        #expect(!view.isZoomed)

        view.pinch(by: 1, at: point)
        #expect(view.zoom == 2)
        #expect(view.isZoomed)
        #expect(text.frame.width == width)
        #expect(try #require(text.textContainer).size.width == column)
        #expect(try #require(text.layoutManager).numberOfGlyphs == glyphs)
        // The text point draws where it drew at 1x.
        let offset = view.zoomOffset
        #expect(abs(target.x * 2 + offset.x - (target.x + flatOffset.x)) < 1)
        #expect(abs(target.y * 2 + offset.y - (target.y + flatOffset.y)) < 1)
        // The zoomed text is wider than the pane, so it scrolls to the side.
        #expect(clip.bounds.width < width)
        #expect(clip.bounds.minX > 0)
    }

    /// The sidebar animates, so a pane gets a row of widths. The text at the
    /// top left of the screen stays there at each width and comes back to
    /// the same place, at 1x and zoomed (UI review 1311). The scroll comes
    /// right after the load, so the text above the screen gets its layout
    /// after the scroll: a place read at the scroll is old.
    @Test(arguments: [false, true])
    func aRowOfWidthsKeepsTheTextAtTheTopLeft(zoomed: Bool) async throws {
        let words = (0 ..< 60).map { "word\($0)" }.joined(separator: " ")
        let view = try await view("# Title\n\n" + (0 ..< 200).map { "Paragraph \($0) \(words)" }.joined(separator: "\n\n"))
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        let full = view.frame
        if zoomed { view.pinch(by: 1, at: NSPoint(x: 400, y: 300)) }
        view.textView.scroll(toY: 6000, side: zoomed ? 150 : 0)
        // A draw gives the text on screen its layout, and the place is what
        // it shows.
        _ = view.picture()
        let start = view.textView.firstVisible
        let side = clip.bounds.minX
        let widths = (1 ... 12).map { full.width - 20 * CGFloat($0) }
        for width in widths + widths.reversed().dropFirst() + [full.width] {
            view.frame = NSRect(x: full.width - width, y: 0, width: width, height: full.height)
            try await Task.sleep(for: .milliseconds(16))
            // The top of the screen is the same height below the line of the
            // character, at each width.
            let top = view.textView.top(ofCharacterAt: start.index) + start.offset
            #expect(abs(view.textView.visibleRect.minY - top) < 1, "width \(width): \(view.textView.visibleRect.minY) for \(top)")
        }
        #expect(view.textView.firstVisible.index == start.index)
        #expect(abs(view.textView.firstVisible.offset - start.offset) < 1)
        #expect(abs(clip.bounds.minX - side) < 1, "\(clip.bounds) after \(side)")
    }

    /// A split down, the end of full screen and a tab switch make the parent
    /// of the view lower in one step. The parent gets its size first, so for
    /// a moment the view is higher than its parent, and a parent that clips
    /// hides the top of the text. The text at the top of the screen stays
    /// there.
    @Test(arguments: [400, 0] as [CGFloat])
    func aLowerParentKeepsTheTextAtTheTop(height: CGFloat) async throws {
        let view = try await view("# Title\n\n" + long)
        defer { close() }
        let content = try #require(window.contentView)
        let parent = NSView(frame: content.bounds)
        parent.clipsToBounds = true
        content.addSubview(parent)
        parent.addSubview(view)
        view.frame = parent.bounds
        view.autoresizingMask = [.width, .height]
        view.textView.scroll(toY: 3000, side: 0)
        _ = view.picture()
        let start = view.textView.firstVisible
        let full = parent.frame.size
        parent.setFrameSize(NSSize(width: full.width, height: height))
        #expect(height == 0 || view.textView.firstVisible.index == start.index)
        parent.setFrameSize(full)
        #expect(view.textView.firstVisible.index == start.index)
        #expect(abs(view.textView.firstVisible.offset - start.offset) < 1)
    }

    /// The find bar covers the top of the clip view. A size change with the
    /// find bar open keeps the text where it is.
    @Test
    func aSizeChangeWithTheFindBarKeepsThePlace() async throws {
        let view = try await view("# Title\n\n" + long)
        defer { close() }
        #expect(view.perform(.find))
        let scrollView = try #require(view.textView.enclosingScrollView)
        await wait { scrollView.isFindBarVisible }
        scrollView.tile()
        view.textView.scroll(toY: 3000, side: 0)
        _ = view.picture()
        let top = scrollView.contentView.bounds.minY
        let full = view.frame
        view.frame = NSRect(x: 100, y: 0, width: full.width - 100, height: full.height)
        view.frame = full
        #expect(abs(scrollView.contentView.bounds.minY - top) < 1)
    }

    /// A tab switch gives the view another size for a moment: no size, or
    /// the size of the incubator. Back at its size, the view shows the same
    /// place, zoomed or not (UI review of PR 1287). A split that changes the
    /// size keeps the text at the top left of the screen.
    @Test(arguments: [NSSize(width: 0, height: 0), NSSize(width: 300, height: 200), NSSize(width: 1024, height: 768)])
    func aSizeChangeKeepsThePlaceOfTheText(_ size: NSSize) async throws {
        let view = try await view("# Title\n\n" + long)
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        let frame = view.frame
        func place() -> (index: Int, offset: CGFloat) {
            view.textView.firstVisible
        }
        func resize(_ to: NSSize) {
            view.frame = NSRect(origin: .zero, size: to)
            view.layoutSubtreeIfNeeded()
        }

        // At 1x.
        view.textView.scroll(toY: 3000, side: 0)
        let flat = place()
        resize(size)
        resize(frame.size)
        #expect(view.textView.firstVisible.index == flat.index)
        #expect(abs(view.textView.firstVisible.offset - flat.offset) < 1)

        // Zoomed and panned.
        view.pinch(by: 1, at: NSPoint(x: 500, y: 300))
        view.textView.scroll(toY: 2000, side: clip.bounds.minX)
        let zoomed = place()
        let bounds = clip.bounds
        #expect(bounds.minX > 0)
        resize(size)
        resize(frame.size)
        #expect(view.zoom == 2)
        #expect(view.textView.firstVisible.index == zoomed.index)
        #expect(abs(clip.bounds.minY - bounds.minY) < 1, "\(clip.bounds) after \(bounds)")
        #expect(abs(clip.bounds.minX - bounds.minX) < 1, "\(clip.bounds) after \(bounds)")

        // A split: the text at the top left stays there.
        resize(NSSize(width: frame.width / 2, height: frame.height))
        #expect(view.textView.firstVisible.index == zoomed.index)
    }

    /// A zoomed document keeps its pan to the side when its text moves to a
    /// place: a reload, the outline or a link.
    @Test
    func aZoomedDocumentKeepsItsPanAtAJump() async throws {
        let view = try await view("# Title\n\n" + long)
        defer { close() }
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        view.pinch(by: 1, at: NSPoint(x: 500, y: 200))
        let side = clip.bounds.minX
        #expect(side > 0)
        text.scroll(toCharacter: (text.string as NSString).range(of: "Paragraph 200.").location)
        #expect(clip.bounds.minY > 1000)
        #expect(clip.bounds.minX == side)
    }

    /// A link at a zoom opens the other page at the left edge of its text
    /// column and its top, at the same zoom. Back gives the first page its
    /// place and its pan again (UI review 1289: a kept pan showed a blank
    /// page).
    @Test
    func aLinkAtAZoomOpensThePageAtItsColumnEdgeAndBackKeepsThePan() async throws {
        let other = try write("# Other\n\n" + long, "b.md")
        let view = try await view("# Title\n\n" + long)
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        view.pinch(by: 1, at: NSPoint(x: 600, y: 200))
        scroll(view, to: "Paragraph 200.")
        let side = clip.bounds.minX
        #expect(side > 0)

        view.follow(.document(other, anchor: nil))
        await view.waitForLoad()
        #expect(view.zoom == 2)
        #expect(abs(clip.bounds.minX - view.textView.columnEdge) < 1)
        #expect(screenText(view).hasPrefix("Other"))

        view.goBack()
        await view.waitForLoad()
        #expect(screenText(view) == "Paragraph 200.\n")
        #expect(abs(clip.bounds.minX - side) < 1)
    }

    /// A link to a heading in a wide pane at 1.7x shows the left edge of the
    /// text column, not the margin of the pane (UI review 1347: the margin
    /// took the screen, and the ends of the lines were cut off).
    @Test
    func aHeadingLinkAtAZoomShowsTheTextColumn() async throws {
        window.setContentSize(NSSize(width: 1400, height: 800))
        let view = try await view("[Go to day 30](#day-30)\n\n" + long + "\n\n## Day 30\n\n" + long)
        defer { close() }
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        view.pinch(by: 0.7, at: NSPoint(x: 100, y: 100))
        text.scroll(toY: clip.bounds.minY, side: 0)
        #expect(text.columnEdge > 100)

        let link = (text.string as NSString).range(of: "Go to day 30")
        _ = view.textView(text, clickedOnLink: "#day-30", at: link.location)
        await view.waitForLoad()
        let heading = (text.string as NSString).range(of: "Day 30").location
        let below = text.top(ofCharacterAt: heading) - clip.bounds.minY
        #expect(below > 0 && below < 50, "the heading is \(below) pt below the top")
        // The column starts on screen, a margin in from its left edge.
        #expect(abs(text.textContainerInset.width - clip.bounds.minX - MarkdownTextView.margin) < 1)
    }

    /// A new text size at a zoom moves the edge of the text column, and the
    /// pan stays at the same place of the column (review of PR 1287).
    @Test
    func aTextSizeAtAZoomKeepsThePanInTheColumn() async throws {
        window.setContentSize(NSSize(width: 1400, height: 800))
        let view = try await view(long)
        defer { close() }
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        view.pinch(by: 0.5, at: NSPoint(x: 100, y: 100))
        scroll(view, to: "Paragraph 200.")
        text.scroll(toY: clip.bounds.minY, side: text.columnEdge + 10)
        let side = clip.bounds.minX - text.textContainerInset.width
        let inset = text.textContainerInset.width

        #expect(view.perform(.zoomIn))
        #expect(text.textContainerInset.width < inset - 10)
        #expect(abs(clip.bounds.minX - text.textContainerInset.width - side) < 1)
        #expect(screenText(view) == "Paragraph 200.\n")
    }

    /// Back after a size change at a zoom gives the page its pan in its text
    /// column, not the old x, which a narrower pane puts inside the lines
    /// (review of PR 1287).
    @Test
    func backAfterASizeChangeAtAZoomKeepsThePanInTheColumn() async throws {
        window.setContentSize(NSSize(width: 1400, height: 800))
        let other = try write("# Other\n\n" + long, "b.md")
        let view = try await view("# Title\n\n" + long)
        defer { close() }
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        view.pinch(by: 1, at: NSPoint(x: 100, y: 100))
        scroll(view, to: "Paragraph 200.")
        text.scroll(toY: clip.bounds.minY, side: text.columnEdge)
        #expect(clip.bounds.minX > 100)

        view.follow(.document(other, anchor: nil))
        await view.waitForLoad()
        view.setFrameSize(NSSize(width: 700, height: view.frame.height))
        view.goBack()
        await view.waitForLoad()
        #expect(screenText(view) == "Paragraph 200.\n")
        #expect(abs(clip.bounds.minX - text.columnEdge) < 1)
    }

    /// A window with a sidebar and a toolbar, as a main window has, with the
    /// view in its content. The window is off the screen and transparent,
    /// so a wheel event scrolls the view as it does in the app.
    private func sidebarWindow(_ url: URL) async throws -> (MarkdownView, NSSplitViewItem, NSWindow) {
        let frame = NSRect(x: -10000, y: -10000, width: 1200, height: 800)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .fullSizeContentView, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.toolbar = NSToolbar(identifier: "MarkdownViewTests")
        window.alphaValue = 0
        window.keepOffTiling()
        let split = NSSplitViewController()
        let sidebar = NSViewController()
        sidebar.view = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 800))
        let content = NSViewController()
        content.view = NSView(frame: NSRect(x: 0, y: 0, width: 950, height: 800))
        let view = MarkdownView(url: url)
        view.frame = content.view.bounds
        view.autoresizingMask = [.width, .height]
        content.view.addSubview(view)
        let item = NSSplitViewItem(sidebarWithViewController: sidebar)
        split.addSplitViewItem(item)
        split.addSplitViewItem(NSSplitViewItem(viewController: content))
        window.contentViewController = split
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
        await view.waitForLoad()
        try? await Task.sleep(for: .milliseconds(100))
        return (view, item, window)
    }

    /// Hides or shows the sidebar with its animation, and waits for its end:
    /// the animation is complete, and the window's layout gave the text view
    /// the width of the clip view (issue 1415). In a full suite, other tests
    /// hold the main thread: after a fixed wait of 450 ms the pane was 1137
    /// of 1200 points wide. The last 200 ms let a late scroll of AppKit
    /// show.
    private func toggle(_ sidebar: NSSplitViewItem, collapsed: Bool, _ view: MarkdownView) async throws {
        await withCheckedContinuation { done in
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                sidebar.animator().isCollapsed = collapsed
            } completionHandler: {
                done.resume()
            }
        }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        await wait { view.textView.frame.width == clip.frame.width }
        try? await Task.sleep(for: .milliseconds(200))
    }

    /// A wheel event over the scroll view, in points: a negative `dy`
    /// scrolls down, and a negative `dx` scrolls to the right.
    private func wheel(_ view: MarkdownView, dx: Int32 = 0, dy: Int32 = 0) async throws {
        let scrollView = try #require(view.textView.enclosingScrollView)
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        event.location = scrollView.convert(NSPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: nil)
        try scrollView.scrollWheel(with: #require(NSEvent(cgEvent: event)))
        try? await Task.sleep(for: .milliseconds(10))
    }

    /// The text at the top left of the visible text, below the find bar,
    /// and the pan.
    /// The text at the top left of the visible text: a zoomed pan is from
    /// the left edge of the text column, which moves with the width.
    private func readingPlace(_ view: MarkdownView) throws -> String {
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        let place = view.textView.place(atY: clip.bounds.minY + clip.contentInsets.top)
        let side = view.isZoomed ? clip.bounds.minX - view.textView.textContainerInset.width : clip.bounds.minX
        return "\(place.index) +\(Int(place.offset.rounded())) x \(Int(side.rounded()))"
    }

    /// The sidebar hides and shows with its animation after a scroll of the
    /// wheel, and the text at the top left stays: at 1x and zoomed with a
    /// pan to the side, with and without the find bar (UI review 1347). The
    /// text view gets its new width late, in the window's layout, and
    /// NSTextView then keeps its own place roughly: the text moved up a
    /// little at each toggle.
    @Test(arguments: [false, true], [false, true])
    func aSidebarToggleAfterAScrollKeepsThePlace(zoomed: Bool, findBar: Bool) async throws {
        let words = (0 ..< 60).map { "word\($0)" }.joined(separator: " ")
        let (view, sidebar, window) = try await sidebarWindow(write(
            "# Title\n\n" + (0 ..< 200).map { "Paragraph \($0) \(words)" }.joined(separator: "\n\n")
        ))
        defer {
            window.close()
            close()
        }
        if findBar {
            #expect(view.perform(.find))
            let scrollView = try #require(view.textView.enclosingScrollView)
            await wait { scrollView.isFindBarVisible }
        }
        if zoomed { view.pinch(by: 1, at: NSPoint(x: 400, y: 300)) }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        for _ in 0 ..< 10 {
            try await wheel(view, dy: -300)
        }
        #expect(clip.bounds.minY > 1000)
        if zoomed {
            let pan = clip.bounds.minX
            for _ in 0 ..< 4 {
                try await wheel(view, dx: -60)
            }
            #expect(clip.bounds.minX > pan + 50)
        }
        try? await Task.sleep(for: .milliseconds(200))
        let start = try readingPlace(view)
        let width = view.bounds.width
        for step in 0 ..< 4 {
            try await toggle(sidebar, collapsed: step.isMultiple(of: 2), view)
            #expect(step.isMultiple(of: 2) ? view.bounds.width > width + 100 : view.bounds.width == width)
            #expect(try readingPlace(view) == start, "toggle \(step)")
        }
    }

    /// A sidebar toggle keeps the place and the scroll of a table, also with
    /// the top of the pane in the middle of the table (issue 1239).
    @Test(arguments: [false, true])
    func aSidebarToggleKeepsThePlaceInAScrolledTable(zoomed: Bool) async throws {
        let words = (0 ..< 40).map { "word\($0)" }.joined(separator: " ")
        let names = (1 ... 6).map { "Internationalization\($0)" }
        let rows = [names, names.map { _ in "---" }] + (0 ..< 40).map { row in names.map { "\($0) row\(row) \(words)" } }
        let table = rows.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
        let (view, sidebar, window) = try await sidebarWindow(write("# Title\n\n" + table + "\n\n" + long))
        defer {
            window.close()
            close()
        }
        window.setContentSize(NSSize(width: 850, height: 800))
        if zoomed { view.pinch(by: 1, at: NSPoint(x: 100, y: 300)) }
        let text = view.textView
        let shown = try self.table(view)
        for _ in 0 ..< 10 {
            try await wheel(view, dy: -300)
        }
        text.placeMedia()
        text.scroll(shown, to: 150)
        // A selected word does not bring the table back to it.
        text.setSelectedRange((text.string as NSString).range(of: "Internationalization1 row0"))
        try? await Task.sleep(for: .milliseconds(200))
        let start = try readingPlace(view)
        let index = try #require(view.readingPlace).index
        #expect(try NSLocationInRange(index, #require(text.tables.tables.first).range))
        let width = view.bounds.width
        for step in 0 ..< 4 {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                sidebar.animator().isCollapsed = step.isMultiple(of: 2)
            }, completionHandler: nil)
            await wait { step.isMultiple(of: 2) ? view.bounds.width > width + 100 : view.bounds.width == width }
            try? await Task.sleep(for: .milliseconds(200))
            #expect(step.isMultiple(of: 2) ? view.bounds.width > width + 100 : view.bounds.width == width)
            #expect(shown.offset == 150, "toggle \(step)")
            #expect(view.readingPlace?.index == index, "toggle \(step)")
            if !step.isMultiple(of: 2) { #expect(try readingPlace(view) == start, "toggle \(step)") }
        }
    }

    /// At the end of the text, a wider pane makes the text shorter, so the
    /// place cannot stay at the top. Back at the first width, the text shows
    /// the place again (UI review 1347: 40 pt).
    @Test(arguments: [false, true])
    func aSidebarToggleAtTheEndKeepsThePlace(zoomed: Bool) async throws {
        let words = (0 ..< 60).map { "word\($0)" }.joined(separator: " ")
        let (view, sidebar, window) = try await sidebarWindow(write(
            "# Title\n\n" + (0 ..< 40).map { "Paragraph \($0) \(words)" }.joined(separator: "\n\n")
        ))
        defer {
            window.close()
            close()
        }
        if zoomed { view.pinch(by: 1, at: NSPoint(x: 400, y: 300)) }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        for _ in 0 ..< 40 {
            try await wheel(view, dy: -400)
        }
        #expect(clip.bounds.maxY >= view.textView.frame.height - 1)
        try? await Task.sleep(for: .milliseconds(200))
        let start = try readingPlace(view)
        for collapsed in [true, false, true, false] {
            try await toggle(sidebar, collapsed: collapsed, view)
        }
        #expect(try readingPlace(view) == start)
    }

    /// A zoomed document has no outline, because the zoomed words go under
    /// its lines (UI review of PR 1287). The hidden lines take no pointer
    /// and are not in the picture. At 1x they come back.
    @Test
    func aZoomedDocumentHidesTheOutlineUntilItIsBackAt1x() async throws {
        let text = (0 ..< 20).map { "# Heading \($0)\n\nParagraph \($0)." }.joined(separator: "\n\n")
        let view = try await view(text)
        defer { close() }
        view.layoutSubtreeIfNeeded()
        #expect(!view.outlineView.isHidden)
        let lines = view.convert(view.outlineView.linesView.bounds, from: view.outlineView.linesView)
        let onLines = NSPoint(x: lines.midX, y: lines.midY)
        #expect(view.hitTest(view.convert(onLines, to: view.superview)).map { $0.isDescendant(of: view.outlineView) } == true)

        view.pinch(by: 0.5, at: NSPoint(x: 400, y: 200))
        #expect(view.isZoomed)
        #expect(view.outlineView.isHidden)
        let hit = view.hitTest(view.convert(onLines, to: view.superview))
        #expect(hit.map { !$0.isDescendant(of: view.outlineView) } ?? true, "the hidden lines take no pointer")

        view.resetZoom()
        #expect(!view.outlineView.isHidden)
    }

    /// The zoom stays from 1x to the largest zoom of a terminal pane, and
    /// Reset Zoom sets it back to 1x.
    @Test
    func theZoomStaysInItsLimitsAndResets() async throws {
        let view = try await view(long)
        defer { close() }
        view.pinch(by: 5, at: NSPoint(x: 100, y: 100))
        #expect(view.zoom == MarkdownView.maxZoom)
        view.pinch(by: -0.9, at: NSPoint(x: 100, y: 100))
        #expect(view.zoom == 1)
        view.pinch(by: 0.5, at: NSPoint(x: 100, y: 100))
        #expect(view.zoom == 1.5)
        view.resetZoom()
        #expect(view.zoom == 1)
        #expect(!view.isZoomed)
        #expect(view.zoomOffset.x == 0)
    }

    /// A new zoom is a new picture of the view, and the picture is the zoomed
    /// view, as the pane shows it.
    @Test
    func aZoomIsANewPicture() async throws {
        let view = try await view("# Title\n\n" + long)
        defer { close() }
        let flat = try #require(view.picture())
        let stamp = view.pictureStamp
        view.pinch(by: 1, at: .zero)
        #expect(view.pictureStamp != stamp)
        let zoomed = try #require(view.picture())
        #expect(zoomed.pixelsWide == flat.pixelsWide)
        /// The title is twice as tall: the first run of rows with ink, from
        /// the top.
        func titleHeight(_ rep: NSBitmapImageRep) -> Int {
            var run = 0
            for y in 0 ..< rep.pixelsHigh {
                let inked = stride(from: 0, to: rep.pixelsWide, by: 2).contains { (rep.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.5 }
                if inked { run += 1 } else if run > 0 { break }
            }
            return run
        }
        let flatHeight = titleHeight(flat)
        #expect(flatHeight > 0)
        #expect(abs(Double(titleHeight(zoomed)) / Double(flatHeight) - 2) < 0.25)
    }

    /// A drag selects the words under the pointer at 2x too.
    @Test
    func aDragSelectsTheWordsUnderThePointerWhenZoomed() async throws {
        let view = try await view("Alpha one two three four.")
        defer { close() }
        showOffScreen()
        let text = view.textView
        let word = try rect(of: "two", in: text)
        let inView = view.convert(NSPoint(x: word.midX, y: word.midY), from: text)
        view.pinch(by: 1, at: NSPoint(x: inView.x, y: view.isFlipped ? inView.y : view.bounds.height - inView.y))
        #expect(view.zoom == 2)
        for target in ["one", "two", "three"] {
            let rect = try rect(of: target, in: text)
            text.setSelectedRange(NSRange(location: 0, length: 0))
            try drag(text, from: NSPoint(x: rect.minX + 1, y: rect.midY), to: NSPoint(x: rect.maxX - 1, y: rect.midY))
            #expect(selected(text) == target)
        }
    }

    /// Reset Zoom is in the menu of a zoomed document only.
    @Test
    func theMenuHasResetZoomOnlyWhenZoomed() async throws {
        let view = try await view(long)
        defer { close() }
        func titles() -> [String] {
            MarkdownPaneMenu.make(for: view, isZoomed: false, onSplit: { _, _ in }, onZoom: {}).items.map(\.title)
        }
        #expect(!titles().contains("Reset Zoom"))
        view.pinch(by: 1, at: .zero)
        #expect(titles().contains("Reset Zoom"))
        let item = try #require(MarkdownPaneMenu.make(for: view, isZoomed: false, onSplit: { _, _ in }, onZoom: {})
            .items.first { $0.title == "Reset Zoom" } as? ActionMenuItem)
        _ = item.target?.perform(item.action, with: item)
        #expect(!view.isZoomed)
    }

    // MARK: Selection of headings (issue 1250)

    /// Presses at a place of the text, drags to another, and lets go. The
    /// events go through the queue of the app, as those of a mouse: a gesture
    /// recognizer gets only these.
    private func drag(
        _ text: MarkdownTextView, from: NSPoint, to: NSPoint? = nil, clicks: Int = 1, keys: NSEvent.ModifierFlags = []
    ) throws {
        _ = Self.textTakesTheFirstPress
        let restoreKeyboard = try holdKeys(keys)
        defer { restoreKeyboard() }
        let window = try #require(text.window)
        func post(_ type: NSEvent.EventType, _ point: NSPoint, _ clicks: Int) throws {
            try NSApp.postEvent(#require(NSEvent.mouseEvent(
                with: type, location: text.convert(point, to: nil), modifierFlags: keys,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: clicks, pressure: 1
            )), atStart: false)
        }
        for click in 1 ... clicks {
            try post(.leftMouseDown, from, click)
            if let to {
                try post(.leftMouseDragged, NSPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), click)
                try post(.leftMouseDragged, to, click)
            }
            try post(.leftMouseUp, to ?? from, click)
        }
        // A gesture can select a moment after the last event.
        let limit = Date(timeIntervalSinceNow: 1)
        repeat {
            while let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.05), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        } while text.selectedRange().length == 0 && Date() < limit
    }

    /// Gives AppKit these modifier keys in place of those of the keyboard, until
    /// the result is called. The gestures read the keyboard, not the event, so
    /// a key that a person holds on this Mac would change the selection.
    private func holdKeys(_ keys: NSEvent.ModifierFlags) throws -> () -> Void {
        let method = try #require(class_getClassMethod(NSEvent.self, #selector(getter: NSEvent.modifierFlags)))
        let answer: @convention(block) (AnyObject) -> UInt = { _ in keys.rawValue }
        let block = imp_implementationWithBlock(answer)
        let keyboard = method_setImplementation(method, block)
        return {
            method_setImplementation(method, keyboard)
            imp_removeBlock(block)
        }
    }

    /// The app of the tests is not active, and AppKit drops the first press in
    /// a window of such an app. This makes the text take it.
    private static let textTakesTheFirstPress: Void = takeFirstPresses(MarkdownTextView.self)

    private static func takeFirstPresses(_ view: AnyClass) {
        let answer: @convention(block) (NSView, NSEvent?) -> Bool = { _, _ in true }
        class_addMethod(view, #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(answer), "c@:@")
    }

    /// The same for one view. It gets a class of its own, so no other view of
    /// AppKit changes.
    private func takeTheFirstPress(_ view: NSView) throws {
        let name = "MactermTests_\(UUID().uuidString)"
        let own: AnyClass = try #require(objc_allocateClassPair(object_getClass(view), name, 0))
        let answer: @convention(block) (NSView, NSEvent?) -> Bool = { _, _ in true }
        class_addMethod(own, #selector(NSView.acceptsFirstMouse(for:)), imp_implementationWithBlock(answer), "c@:@")
        objc_registerClassPair(own)
        object_setClass(view, own)
    }

    private func selected(_ text: MarkdownTextView) -> String {
        (text.string as NSString).substring(with: text.selectedRange())
    }

    private func checkHeadings(in text: MarkdownTextView) throws {
        for word in ["Alpha one", "Bravo two", "Charlie three", "Delta four", "Echo five", "Foxtrot six", "Golf seven", "Hotel eight"] {
            let rect = try rect(of: word, in: text)
            let start = NSPoint(x: rect.minX + 1, y: rect.midY)
            text.setSelectedRange(NSRange(location: 0, length: 0))
            try drag(text, from: start, to: NSPoint(x: rect.maxX - 1, y: rect.midY))
            #expect(selected(text) == word, "a drag on \(word)")
            text.setSelectedRange(NSRange(location: 0, length: 0))
            try drag(text, from: NSPoint(x: rect.minX + 8, y: rect.midY), clicks: 2)
            #expect(selected(text) == word.split(separator: " ").first.map(String.init), "a double-click on \(word)")
            text.setSelectedRange(NSRange(location: 0, length: 0))
            try drag(text, from: NSPoint(x: rect.minX + 8, y: rect.midY), clicks: 3)
            #expect(selected(text).contains(word), "a triple-click on \(word)")
        }
        let from = try rect(of: "Before.", in: text)
        let to = try rect(of: "After.", in: text)
        try drag(text, from: NSPoint(x: from.minX + 1, y: from.midY), to: NSPoint(x: to.maxX - 1, y: to.midY))
        #expect(selected(text) == "Before.\nHotel eight\nAfter.")
        // A drag from the margin, where the pointer is the arrow, selects too.
        text.setSelectedRange(NSRange(location: 0, length: 0))
        try drag(text, from: NSPoint(x: 5, y: from.midY), to: NSPoint(x: to.maxX - 1, y: to.midY))
        #expect(selected(text) == "Before.\nHotel eight\nAfter.")
        let pasteboard = NSPasteboard.withUniqueName()
        #expect(text.writeSelection(to: pasteboard, type: .string))
        #expect(pasteboard.string(forType: .string) == "Before.\nHotel eight\nAfter.")
    }

    private static let allHeadings = """
    # Alpha one

    ## Bravo two

    ### Charlie three

    #### Delta four

    ##### Echo five

    ###### Foxtrot six

    <details open><summary>More</summary>

    ## Golf seven

    </details>

    Before.

    ## Hotel eight

    After.
    """

    @Test
    func headingsCanBeSelected() async throws {
        let view = try await view(Self.allHeadings)
        defer { close() }
        showOffScreen()
        try checkHeadings(in: view.textView)
    }

    @Test
    func aShiftClickExtendsTheSelection() async throws {
        let view = try await view("Alpha one two three.")
        defer { close() }
        showOffScreen()
        let text = view.textView
        let one = try rect(of: "one", in: text)
        let three = try rect(of: "three", in: text)
        try drag(text, from: NSPoint(x: one.minX + 1, y: one.midY), to: NSPoint(x: one.maxX - 1, y: one.midY))
        try drag(text, from: NSPoint(x: three.maxX - 1, y: three.midY), keys: .shift)
        #expect(selected(text) == "one two three")
    }

    /// The right margin acts as the left one (issue 1288).
    @Test(arguments: [700, 1200, 1700])
    func eachMarginTakesAClickAndADrag(width: CGFloat) async throws {
        window.setContentSize(NSSize(width: width, height: 800))
        let view = try await view("First line.\n\nMiddle line.\n\nLast line.")
        defer { close() }
        showOffScreen()
        let text = view.textView
        let first = try rect(of: "First line.", in: text)
        let last = try rect(of: "Last line.", in: text)
        for x in [5, text.bounds.maxX - 20] {
            text.setSelectedRange(NSRange(location: 0, length: 5))
            try drag(text, from: NSPoint(x: x, y: last.midY))
            await wait { text.selectedRange().length == 0 }
            #expect(text.selectedRange().length == 0, "a click at \(x)")
        }
        try drag(text, from: NSPoint(x: text.bounds.maxX - 20, y: last.midY), to: NSPoint(x: first.minX + 1, y: first.midY))
        #expect(selected(text) == "First line.\nMiddle line.\nLast line.")
        text.setSelectedRange(NSRange(location: 0, length: 0))
        try drag(text, from: NSPoint(x: 5, y: first.midY), to: NSPoint(x: text.bounds.maxX - 20, y: last.midY))
        #expect(selected(text) == "First line.\nMiddle line.\nLast line.")
    }

    /// The player keeps a press on its picture (issue 1288).
    @Test
    func aDragFromAVideoWithControlsSelectsNothing() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await MarkdownMediaTests.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 320, height: 180))
        let view = try await view("First line.\n\n<video src=\"clip.mp4\" controls></video>\n\nLast line.")
        defer { close() }
        showOffScreen()
        let text = view.textView
        text.isWindowVisible = { _ in true }
        let cell = try #require(text.mediaCells.first)
        await wait {
            text.placeMedia()
            return cell.view is MarkdownPlayerView && cell.view?.frame.width == 320
        }
        let video = try #require(cell.view as? MarkdownPlayerView)
        #expect(video.video.showsControls)
        let first = try rect(of: "First line.", in: text)
        let last = try rect(of: "Last line.", in: text)
        let picture = NSPoint(x: video.frame.midX, y: video.frame.minY + 40)
        for end in [NSPoint(x: video.frame.midX + 60, y: picture.y), center(first), center(last)] {
            try drag(text, from: picture, to: end)
            #expect(text.selectedRange().length == 0, "a drag to \(end)")
        }
        // A drag from the text goes over the video.
        try drag(text, from: NSPoint(x: first.minX + 1, y: first.midY), to: NSPoint(x: last.maxX - 1, y: last.midY))
        #expect(selected(text).hasPrefix("First line.\n") && selected(text).hasSuffix("Last line."))
    }

    /// A click on the picture of a video focuses the pane, as a click on the
    /// text does (issue 1494).
    @Test(arguments: ["controls", "autoplay loop"])
    func aClickOnAVideoGivesTheKeysToTheText(attributes: String) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await MarkdownMediaTests.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 320, height: 180))
        let view = try await view("<video src=\"clip.mp4\" \(attributes)></video>")
        defer { close() }
        showOffScreen()
        let text = view.textView
        let cell = try #require(text.mediaCells.first)
        await wait {
            text.placeMedia()
            return cell.view is MarkdownPlayerView && cell.view?.superview === text
        }
        let video = try #require(cell.view as? MarkdownPlayerView)
        #expect(video.video.showsControls == (attributes == "controls"))
        var focused = 0
        view.onFocus = { focused += 1 }
        let picture = video.convert(NSPoint(x: video.bounds.midX, y: video.bounds.midY), to: nil)
        // AVKit puts its views in the video after a moment, and they get the
        // press first.
        await wait { window.contentView?.hitTest(picture) !== video || !video.video.showsControls }
        let pressed = try #require(window.contentView?.hitTest(picture))
        #expect((pressed === video) == !video.video.showsControls)
        // For the whole class: a view of AVKit crashes with a class of its own.
        Self.takeFirstPresses(type(of: pressed))
        for click in 1 ... 2 {
            #expect(window.makeFirstResponder(neighbor))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                try window.sendEvent(#require(NSEvent.mouseEvent(
                    with: type, location: picture, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )))
            }
            await wait { focused == click }
            #expect(focused == click)
            #expect(window.firstResponder === text)
            #expect(text.selectedRange().length == 0)
        }
    }

    /// The box of a video that does not play in the pane keeps a press, and
    /// gives the keys to the text (issue 1292).
    @Test
    func aDragFromTheBoxOfAVideoSelectsNothing() async throws {
        let view = try await view("First line.\n\n<video src=\"clip.webm\" controls></video>\n\nLast line.")
        defer { close() }
        showOffScreen()
        let text = view.textView
        let cell = try #require(text.mediaCells.first)
        await wait {
            text.placeMedia()
            return cell.view?.superview === text
        }
        let box = try #require(cell.view as? MarkdownVideoBox)
        // The edge, the icon and the name.
        for x in [5, 20, 60] as [CGFloat] {
            let start = NSPoint(x: box.frame.minX + x, y: box.frame.midY)
            let pressed = try #require(text.hitTest(text.convert(start, to: #require(text.superview))))
            #expect(pressed.isDescendant(of: box))
            try takeTheFirstPress(pressed)
            for word in ["First line.", "Last line."] {
                #expect(window.makeFirstResponder(neighbor))
                try drag(text, from: start, to: center(rect(of: word, in: text)))
                #expect(text.selectedRange().length == 0, "a drag from \(x) to \(word)")
                #expect(window.firstResponder === text)
            }
        }
    }

    /// The views of the player's controls keep a wheel event, so the video
    /// takes it before them (issue 1292).
    @Test(arguments: [false, true])
    func aWheelOverAVideoWithControlsScrollsTheDocument(inWideTable: Bool) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try await MarkdownMediaTests.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 320, height: 180))
        let video = "<video src=\"clip.mp4\" controls></video>"
        let columns = (0 ..< 9).map { "Longcolumnname\($0)" }.joined(separator: " | ")
        let table = "| Video | \(columns) |\n|\(String(repeating: "--|", count: 10))\n| \(video) |\(String(repeating: " x |", count: 9))"
        let view = try await view((inWideTable ? table : video) + "\n\n" + long)
        defer { close() }
        showOffScreen()
        let text = view.textView
        let clip = try #require(text.enclosingScrollView?.contentView)
        let cell = try #require(text.mediaCells.first)
        await wait {
            text.placeMedia()
            return cell.view is MarkdownPlayerView && cell.view?.superview != nil
        }
        let player = try #require(cell.view as? MarkdownPlayerView)
        #expect((player.enclosingScrollView is MarkdownTableScroller) == inWideTable)
        // The picture, and the controls at the bottom.
        for height in [player.bounds.midY, 24] {
            text.scroll(toY: 0)
            #expect(clip.bounds.minY == 0)
            let place = player.convert(NSPoint(x: 40, y: player.isFlipped ? player.bounds.maxY - height : height), to: nil)
            // For a moment after a scroll, AppKit can take an event for a part
            // of it.
            for _ in 0 ..< 60 where clip.bounds.minY == 0 {
                try sendWheel(at: place, dy: -40)
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(clip.bounds.minY > 0, "a wheel \(height) points above the bottom")
        }
        text.scroll(toY: 0)
        if inWideTable {
            let table = try #require(text.tableScrollers.first).table
            let place = player.convert(NSPoint(x: 40, y: player.bounds.midY), to: nil)
            for _ in 0 ..< 60 where table.offset == 0 {
                try sendWheel(at: place, dx: -40)
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(table.offset > 0)
        }
        // A press still goes to the controls.
        let press = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ))
        NSApp.postEvent(press, atStart: true)
        _ = NSApp.nextEvent(matching: .leftMouseDown, until: nil, inMode: .default, dequeue: true)
        let center = NSPoint(x: player.frame.midX, y: player.frame.midY)
        #expect(player.hitTest(center) != nil && player.hitTest(center) !== player)
    }

    /// A wheel event at a place of the window, through the queue of the app and
    /// the hit test of the window.
    private func sendWheel(at place: NSPoint, dx: Int32 = 0, dy: Int32 = 0) throws {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
        // With no window, the event gives its place on the screen, with y up,
        // as its place in the window.
        event.location = try CGPoint(x: place.x, y: #require(NSScreen.screens.first).frame.maxY - place.y)
        try NSApp.postEvent(#require(NSEvent(cgEvent: event)), atStart: true)
        let sent = try #require(NSApp.nextEvent(
            matching: .scrollWheel,
            until: Date(timeIntervalSinceNow: 1),
            inMode: .default,
            dequeue: true
        ))
        window.sendEvent(sent)
    }

    /// A press and a cursor need a window that shows. This one is off the
    /// screen and transparent.
    private func showOffScreen() {
        window.styleMask = .borderless
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.alphaValue = 0
        window.saysKey = true
        window.orderFrontRegardless()
        window.displayIfNeeded()
    }

    /// The same through the split tree and the pane.
    @Test(arguments: [500, 1200], [false, true])
    func headingsCanBeSelectedInAPane(width: Int, isSplit: Bool) async throws {
        let file = try write(Self.allHeadings)
        defer { close() }
        let state = TestModel.appState()
        let path = folder.path(percentEncoded: false)
        let project = TestModel.project(state, name: "p", path: path)
        let tab = try #require(state.model.tabs(of: project.id).first)
        let terminal = try #require(tab.splitRoot.allPanes().first)
        #expect(state.writer.paneReplace(
            terminal.id, with: Pane(projectPath: path, projectID: project.id, markdown: file.path(percentEncoded: false))
        ))
        let document = try #require(state.model.tab(tab.id)?.splitRoot.allPanes().first)
        let windowID = UUID()
        let window = KeyWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: width, height: 800),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.saysKey = true
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: SplitTreeView(
            node: .pane(document),
            focusedPaneID: document.id,
            isActiveProject: true,
            projectID: project.id,
            isSplit: isSplit,
            onFocusPane: { _ in },
            onSplit: { _, _, _ in },
            onClosePane: { _ in },
            onAdaptiveBackgroundChange: { _, _ in }
        ).environment(state).environment(\.paneHost, .window(windowID)))
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.contentView = nil }
        let surface = try #require(SurfaceRegistry.shared.existingSurface(for: document, in: .window(windowID)))
        await wait { surface.document?.markdownView?.window === window && surface.document?.markdownView?.textView.string.isEmpty == false }
        let text = try #require(surface.document?.markdownView?.textView)
        window.contentView?.layoutSubtreeIfNeeded()
        try checkHeadings(in: text)
    }

    // MARK: Pointer (issue 1250)

    /// The place of the glyphs of a text in the view.
    private func rect(of text: String, in view: MarkdownTextView) throws -> NSRect {
        let layoutManager = try #require(view.layoutManager)
        let container = try #require(view.textContainer)
        let range = (view.string as NSString).range(of: text)
        try #require(range.location != NSNotFound)
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: view.textContainerOrigin.x, dy: view.textContainerOrigin.y)
    }

    private func center(_ rect: NSRect) -> NSPoint {
        NSPoint(x: rect.midX, y: rect.midY)
    }

    @Test(arguments: [false, true])
    func onlyTextHasTheIBeam(zoomed: Bool) async throws {
        let view = try await view("""
        # Title

        First line.

        ## Second title

        - An item

        ---

        | Cell | Other |
        | --- | --- |
        | one | two |

        ```
        code line
        ```

        [A link](https://example.com)

        ![Alt text](missing.png)

        Last line.
        """)
        defer { close() }
        if zoomed { #expect(view.perform(.zoomIn)) }
        let text = view.textView
        for word in ["Title", "First", "Second title", "An item", "Cell", "two", "code line", "A link", "Last line."] {
            let rect = try rect(of: word, in: text)
            #expect(text.cursor(at: center(rect)) == (word == "A link" ? .pointingHand : .iBeam), "on \(word)")
        }
        for word in ["Title", "First line.", "An item", "two", "code line", "A link", "Last line."] {
            let rect = try rect(of: word, in: text)
            #expect(text.cursor(at: NSPoint(x: rect.maxX + 20, y: rect.midY)) == .arrow, "after \(word)")
        }
        let first = try rect(of: "First line.", in: text)
        #expect(text.cursor(at: NSPoint(x: 5, y: first.midY)) == .arrow)
        #expect(text.cursor(at: NSPoint(x: first.midX, y: 5)) == .arrow)
        // The space of the paragraphs above and under it.
        let second = try rect(of: "Second title", in: text)
        let item = try rect(of: "An item", in: text)
        #expect(text.cursor(at: NSPoint(x: second.minX + 5, y: second.maxY + 2)) == .arrow)
        #expect(text.cursor(at: NSPoint(x: second.minX + 5, y: (first.midY + second.midY) / 2)) == .arrow)
        #expect(text.cursor(at: NSPoint(x: item.minX - 4, y: item.midY)) == .arrow)
        // The line between the blocks, and the place of the image.
        #expect(try text.cursor(at: NSPoint(x: item.minX, y: rect(of: "\u{A0}\n", in: text).midY)) == .arrow)
        #expect(try text.cursor(at: center(rect(of: "\u{FFFC}", in: text))) == .arrow)
        let last = try rect(of: "Last line.", in: text)
        #expect(text.cursor(at: NSPoint(x: last.midX, y: last.maxY + 10)) == .arrow)
    }

    @Test
    func theCursorFollowsTheTextUnderAPointerThatDoesNotMove() async throws {
        let view = try await view("First line.\n\n[A link](https://example.com)\n\n" + long)
        defer {
            NSCursor.arrow.set()
            close()
        }
        showOffScreen()
        let text = view.textView
        var place = NSPoint.zero
        text.pointerLocation = { _ in text.convert(place, to: nil) }
        func cursor(at point: NSPoint) -> NSCursor {
            place = point
            text.updatePointer()
            return NSCursor.current
        }
        let first = try rect(of: "First line.", in: text)
        let link = try rect(of: "A link", in: text)
        #expect(cursor(at: center(first)) == .iBeam)
        #expect(cursor(at: NSPoint(x: first.maxX + 40, y: first.midY)) == .arrow)
        // A jump from text into the margin on each side of the text column,
        // then a move in the margin.
        let column = try text.textContainerOrigin.x + #require(text.textContainer).size.width
        #expect(cursor(at: center(first)) == .iBeam)
        #expect(cursor(at: NSPoint(x: column + 10, y: first.midY)) == .arrow)
        #expect(cursor(at: NSPoint(x: column + 20, y: first.midY + 5)) == .arrow)
        #expect(cursor(at: center(first)) == .iBeam)
        #expect(cursor(at: NSPoint(x: 5, y: first.midY)) == .arrow)
        #expect(cursor(at: center(link)) == .pointingHand)
        #expect(cursor(at: NSPoint(x: link.maxX + 40, y: link.midY)) == .arrow)
        // A pointer that enters an area during a drag keeps the I-beam.
        #expect(cursor(at: center(first)) == .iBeam)
        text.isButtonDown = { true }
        let margin = NSPoint(x: 5, y: first.midY)
        try text.mouseEntered(with: #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: text.convert(margin, to: nil), modifierFlags: [], timestamp: 0,
            windowNumber: self.window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        )))
        #expect(NSCursor.current == .iBeam)
        // The end of the drag in the margin gives the arrow.
        text.isButtonDown = { false }
        place = margin
        try drag(text, from: center(first), to: margin)
        await wait { NSCursor.current == .arrow }
        #expect(NSCursor.current == .arrow)
        // A scroll puts text under the pointer.
        let paragraph = try rect(of: "Paragraph 40.", in: text)
        let window = text.convert(NSPoint(x: paragraph.midX, y: 5), to: nil)
        text.pointerLocation = { _ in window }
        text.updatePointer()
        #expect(NSCursor.current == .arrow)
        text.scroll(toY: paragraph.midY - 5, side: 0)
        #expect(NSCursor.current == .iBeam)
    }

    // MARK: Outline (issue 1101)

    private var sections: String {
        (0 ..< 3).map { "## Part \($0)\n\n" + (0 ..< 60).map { "Text \($0)." }.joined(separator: "\n\n") }.joined(separator: "\n\n")
    }

    @Test
    func theOutlineShowsWithTwoHeadingsAtTheTopLeft() async throws {
        let view = try await view(sections)
        defer { close() }
        let outline = view.outlineView
        #expect(!outline.isHidden)
        #expect(outline.headings.map(\.title) == ["Part 0", "Part 1", "Part 2"])
        #expect(outline.frame.minX < 20)
        #expect(abs(outline.frame.maxY - (view.bounds.maxY - 12)) < 1)
        #expect(outline.frame.width == MarkdownOutlineView.lineColumnWidth)
        #expect(outline.current == 0)
    }

    @Test
    func aFileWithOneHeadingHasNoOutline() async throws {
        let view = try await view("# Only\n\ntext")
        defer { close() }
        #expect(view.outlineView.isHidden)
    }

    /// A click on the outline glides to the heading (issue 1611), and ends
    /// where a jump ends.
    @Test
    func aClickOnTheOutlineGlidesToTheHeading() async throws {
        let view = try await view(sections)
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        view.reduceMotion = { true }
        view.goToHeading(2)
        let end = clip.bounds.minY
        #expect(!view.isGliding && end > 0)
        view.textView.scroll(toCharacter: 0)
        view.reduceMotion = { false }
        view.goToHeading(2)
        #expect(view.isGliding)
        #expect(clip.bounds.minY == 0, "the glide starts at the next frame")
        #expect(view.outlineView.current == 2, "the heading is marked while the text moves")
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration / 2)
        #expect(clip.bounds.minY > end * 0.3 && clip.bounds.minY < end * 0.9)
        #expect(view.outlineView.current == 2)
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration)
        #expect(!view.isGliding)
        #expect(clip.bounds.minY == end)
        #expect(view.outlineView.current == 2)
    }

    /// A second click goes on from the place of the first, and a link to a
    /// heading glides too.
    @Test
    func aSecondClickGoesOnFromThePlaceOfTheFirst() async throws {
        let view = try await view(sections + "\n\n[Back to the start](#part-0)")
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        view.reduceMotion = { false }
        view.goToHeading(2)
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration / 2)
        let middle = clip.bounds.minY
        #expect(middle > 0)
        view.goToHeading(0)
        #expect(view.isGliding && clip.bounds.minY == middle)
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration / 2)
        #expect(clip.bounds.minY > 0 && clip.bounds.minY < middle)
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration)
        #expect(clip.bounds.minY <= 0)
        #expect(view.outlineView.current == 0)
        view.textView.scroll(toY: 2000)
        view.follow(MarkdownLink("#part-0", from: view.url))
        #expect(view.isGliding)
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration)
        #expect(clip.bounds.minY <= 0)
    }

    /// The glide reads the place of the heading at each step, so a new
    /// width during the glide moves its end with the text.
    @Test
    func theGlideEndsAtTheHeadingAfterANewWidth() async throws {
        let view = try await view(sections)
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        view.reduceMotion = { false }
        view.goToHeading(2)
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration / 2)
        view.setFrameSize(NSSize(width: 420, height: view.frame.height))
        view.layoutSubtreeIfNeeded()
        #expect(view.isGliding, "a size change does not stop the glide")
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration)
        let end = clip.bounds.minY
        view.textView.scroll(toCharacter: 0)
        view.reduceMotion = { true }
        view.goToHeading(2)
        #expect(abs(clip.bounds.minY - end) < 1)
    }

    /// A view that leaves its window gets no frames, so its glide ends at
    /// the heading.
    @Test
    func aGlideEndsAtItsHeadingWhenTheViewLeavesItsWindow() async throws {
        let view = try await view(sections)
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        view.goToHeading(2)
        let end = clip.bounds.minY
        view.textView.scroll(toCharacter: 0)
        view.reduceMotion = { false }
        view.goToHeading(2)
        let content = try #require(view.superview)
        view.removeFromSuperview()
        #expect(!view.isGliding)
        #expect(clip.bounds.minY == end)
        #expect(view.outlineView.current == 2)
        content.addSubview(view)
    }

    /// Near the end of a file the clip view cannot scroll the heading to the
    /// top. The glide eases to the place where it can, and does not stop at
    /// the bottom in the middle of its curve.
    @Test
    func aGlideToAHeadingNearTheEndEasesOut() async throws {
        let view = try await view(sections + "\n\n## End\n\nLast.")
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        view.goToHeading(3)
        let end = clip.bounds.minY
        view.textView.scroll(toCharacter: 0)
        view.reduceMotion = { false }
        view.goToHeading(3)
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration * 0.75)
        #expect(clip.bounds.minY < end - 10)
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration)
        #expect(clip.bounds.minY == end)
    }

    /// The clock of the glide starts at its first frame, so a late first
    /// frame does not skip a part of the glide.
    @Test
    func theGlideStartsAtItsFirstFrame() async throws {
        let view = try await view(sections)
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        view.reduceMotion = { false }
        view.goToHeading(2)
        let first = CACurrentMediaTime() + 0.2
        view.glideFrame(at: first)
        #expect(view.isGliding && clip.bounds.minY == 0)
        view.glideFrame(at: first + MarkdownView.glideDuration / 4)
        let quarter = clip.bounds.minY
        #expect(quarter > 0)
        view.glideFrame(at: first + MarkdownView.glideDuration / 2)
        #expect(clip.bounds.minY > quarter && view.isGliding)
        view.glideFrame(at: first + MarkdownView.glideDuration + 0.01)
        #expect(!view.isGliding)
    }

    /// A wheel during the glide stops it where it is.
    @Test
    func aWheelStopsTheGlide() async throws {
        let view = try await view(sections)
        defer { close() }
        let clip = try #require(view.textView.enclosingScrollView?.contentView)
        view.reduceMotion = { false }
        view.goToHeading(2)
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration / 2)
        try wheel(view.textView, at: NSPoint(x: 200, y: clip.bounds.midY), dy: -30, to: view.textView.enclosingScrollView)
        #expect(!view.isGliding)
        let stopped = clip.bounds.minY
        view.stepGlide(at: CACurrentMediaTime() + MarkdownView.glideDuration)
        #expect(clip.bounds.minY == stopped)
    }

    /// With Reduce Motion on, and for a file that opens at a heading, the
    /// text jumps.
    @Test
    func reduceMotionAndAnOpenAtAHeadingJump() async throws {
        let view = try await view(sections)
        defer { close() }
        view.reduceMotion = { true }
        view.goToHeading(1)
        #expect(!view.isGliding && view.textView.visibleRect.minY > 0)
        view.reduceMotion = { false }
        let other = try write(sections, "b.md")
        view.follow(.document(other, anchor: "part-2"))
        await view.waitForLoad()
        #expect(!view.isGliding)
        #expect(view.textView.visibleRect.minY > 0)
    }

    @Test
    func theCurrentHeadingFollowsTheScroll() async throws {
        let view = try await view(sections)
        defer { close() }
        scroll(view, to: "Part 1")
        #expect(view.outlineView.current == 1)
        scroll(view, to: "Part 2")
        #expect(view.outlineView.current == 2)
        view.textView.scroll(toCharacter: 0)
        #expect(view.outlineView.current == 0)
    }

    @Test
    func theOutlineOpensOnHoverAndAClickScrollsToTheHeading() async throws {
        let view = try await view(sections)
        defer { close() }
        let outline = view.outlineView
        let event = try #require(NSEvent.enterExitEvent(
            with: .mouseEntered, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil
        ))
        // A pointer that only crosses the lines opens nothing.
        let onLines = outline.convert(NSPoint(x: 4, y: 4), to: nil)
        outline.pointerLocation = { _ in onLines }
        outline.mouseEntered(with: event)
        #expect(!outline.isOpen)
        outline.pointerLocation = { _ in NSPoint(x: 600, y: 100) }
        outline.mouseExited(with: event)
        try await Task.sleep(for: MarkdownOutlineView.restTime * 2)
        #expect(!outline.isOpen)
        // A pointer that rests on them opens the panel.
        outline.pointerLocation = { _ in onLines }
        outline.mouseEntered(with: event)
        await wait { outline.isOpen }
        #expect(outline.isOpen)
        #expect(outline.frame.width > MarkdownOutlineView.lineColumnWidth)
        let rows = outline.subviews.flatMap(\.descendants).compactMap { $0 as? NSButton }
        #expect(rows.map(\.title) == ["Part 0", "Part 1", "Part 2"])
        rows[2].performClick(nil)
        #expect(outline.current == 2)
        // An exit that AppKit reports while the pointer is still on the panel
        // keeps it open.
        let inside = outline.convert(NSPoint(x: 4, y: 4), to: nil)
        outline.pointerLocation = { _ in inside }
        outline.mouseExited(with: event)
        #expect(outline.isOpen)
        outline.pointerLocation = { _ in NSPoint(x: 600, y: 100) }
        outline.mouseExited(with: event)
        #expect(!outline.isOpen)
        #expect(outline.frame.width == MarkdownOutlineView.lineColumnWidth)
    }

    @Test
    func theOutlinePanelAnimatesAndTheHoverTargetChangesAtOnce() async throws {
        let view = try await view(sections)
        defer { close() }
        let outline = view.outlineView
        outline.reduceMotion = { false }
        let text = view.textView.frame
        outline.setOpen(true)
        let open = outline.frame
        #expect(open.width == outline.panelWidth)
        #expect(outline.panel.layer?.animation(forKey: "opacity") != nil)
        #expect(outline.panel.layer?.animation(forKey: "transform.translation.x") != nil)
        #expect(outline.panel.alphaValue == 1)
        outline.setOpen(false)
        // The panel still shows with its size, and takes no click.
        #expect(outline.frame.width == MarkdownOutlineView.lineColumnWidth)
        #expect(!outline.panel.isHidden)
        #expect(outline.panel.frame.width == open.width)
        #expect(view.hitTest(NSPoint(x: outline.frame.midX, y: outline.frame.midY)) === outline)
        #expect(view.hitTest(NSPoint(x: open.maxX - 10, y: open.midY)) === view.textView)
        // The end of the first close does not hide a panel that opened again.
        outline.setOpen(true)
        try await Task.sleep(for: .milliseconds(400))
        #expect(!outline.panel.isHidden)
        outline.setOpen(false)
        await wait { outline.panel.isHidden }
        #expect(outline.panel.isHidden)
        #expect(outline.panel.alphaValue == 0)
        #expect(view.textView.frame == text)
    }

    /// A size change (a tab switch gives several) lays out the lines only. The
    /// panel and its rows get a layout when the panel opens (issue 1612).
    @Test
    func aClosedOutlinePanelGetsNoLayout() async throws {
        let many = (0 ..< 60).map { "## Heading \($0)\n\ntext" }.joined(separator: "\n\n")
        let view = try await view(many)
        defer { close() }
        let outline = view.outlineView
        for width in [700, 0, 820, 760] as [CGFloat] {
            view.setFrameSize(NSSize(width: width, height: 800))
            view.layoutSubtreeIfNeeded()
        }
        #expect(!outline.isHidden)
        #expect(outline.panelLayouts == 0)
        #expect(!outline.panel.descendants.contains { $0 is NSButton })
        outline.reduceMotion = { true }
        outline.setOpen(true)
        #expect(outline.panelLayouts == 1)
        #expect(outline.panel.descendants.count { $0 is NSButton } == 60)
        outline.setOpen(false)
        await wait { outline.panel.isHidden }
        let layouts = outline.panelLayouts
        view.setFrameSize(NSSize(width: 700, height: 800))
        #expect(outline.panelLayouts == layouts)
    }

    @Test
    func theOutlinePanelDoesNotMoveWithReduceMotion() async throws {
        let view = try await view(sections)
        defer { close() }
        let outline = view.outlineView
        outline.reduceMotion = { true }
        outline.setOpen(true)
        #expect(outline.panel.layer?.animation(forKey: "opacity") == nil)
        #expect(outline.panel.layer?.animation(forKey: "transform.translation.x") == nil)
        #expect(outline.panel.alphaValue == 1)
        outline.setOpen(false)
        #expect(outline.panel.alphaValue == 0)
        await wait { outline.panel.isHidden }
        #expect(outline.panel.isHidden)
    }

    @Test
    func voiceOverHasAButtonForEachHeading() async throws {
        let view = try await view(sections)
        defer { close() }
        let outline = view.outlineView
        #expect(outline.isAccessibilityElement())
        #expect(outline.accessibilityRole() == .group)
        let closed = try #require(outline.accessibilityChildren() as? [NSAccessibilityElement])
        #expect(closed.map { $0.accessibilityRole() } == [.button, .button, .button])
        #expect(closed.map { $0.accessibilityLabel() } == ["Part 0", "Part 1", "Part 2"])
        #expect(closed[2].accessibilityPerformPress())
        #expect(outline.current == 2)
        outline.setOpen(true)
        let open = try #require(outline.accessibilityChildren() as? [NSButton])
        #expect(open.map(\.title) == ["Part 0", "Part 1", "Part 2"])
    }

    @Test
    func aLongOutlineShowsTheLinesAroundTheCurrentHeading() async throws {
        let many = (0 ..< 400).map { "## Heading \($0)\n\ntext" }.joined(separator: "\n\n")
        let view = try await view(many)
        defer { close() }
        let outline = view.outlineView
        #expect(outline.headings.count == 400)
        #expect(outline.frame.height <= outline.area.height)
        view.goToHeading(300)
        #expect(outline.current == 300)
        let line = outline.lineRect(300)
        #expect(line.minY >= 0 && line.maxY <= outline.bounds.maxY)
    }

    @Test
    func theCurrentHeadingCountsTheFindBar() async throws {
        let view = try await view("# A\n\ntext\n\n# B\n\n" + long)
        defer { close() }
        #expect(view.outlineView.current == 0)
        #expect(view.perform(.find))
        let scrollView = try #require(view.textView.enclosingScrollView)
        await wait { scrollView.isFindBarVisible }
        scrollView.tile()
        view.textView.scroll(toCharacter: 0)
        #expect(view.outlineView.current == 0)
    }

    @Test
    func aClickOnAHeadingInAClosedSectionOpensIt() async throws {
        let view = try await view("# Top\n\n\(long)\n\n<details><summary>More</summary>\n\n## Deep\n\n\(long)</details>\n")
        defer { close() }
        #expect(view.outlineView.headings.map(\.title) == ["Top", "Deep"])
        #expect(!view.textView.string.contains("Deep"))
        view.goToHeading(1)
        #expect(view.textView.string.contains("Deep"))
        #expect(view.outlineView.current == 1)
    }

    @Test
    func theOutlineTakesNoClickOutsideItsLines() async throws {
        let view = try await view(sections)
        defer { close() }
        let outline = view.outlineView
        let inside = NSPoint(x: outline.frame.midX, y: outline.frame.midY)
        let below = NSPoint(x: outline.frame.midX, y: outline.frame.minY - 20)
        let beside = NSPoint(x: outline.frame.maxX + 40, y: outline.frame.midY)
        #expect(view.hitTest(inside)?.isDescendant(of: outline) == true)
        #expect(view.hitTest(below)?.isDescendant(of: outline) == false)
        #expect(view.hitTest(beside) === view.textView)
    }

    @Test
    func theOutlineIsUnderTheFindBar() async throws {
        let view = try await view(sections)
        defer { close() }
        let top = view.outlineView.frame.maxY
        #expect(view.perform(.find))
        let scrollView = try #require(view.textView.enclosingScrollView)
        await wait { scrollView.isFindBarVisible }
        scrollView.tile()
        let clip = view.convert(scrollView.contentView.frame, from: scrollView)
        #expect(view.outlineView.frame.maxY <= clip.maxY - scrollView.contentView.contentInsets.top)
        #expect(view.outlineView.frame.maxY < top)
    }

    @Test
    func theOutlineFollowsAReloadAndBack() async throws {
        let other = try write("# One\n\ntext", "b.md")
        let view = try await view(sections)
        defer { close() }
        view.follow(.document(other, anchor: nil))
        await view.waitForLoad()
        #expect(view.outlineView.isHidden)
        view.goBack()
        await view.waitForLoad()
        #expect(!view.outlineView.isHidden)
        _ = try write("# A\n\n## B\n\n## C")
        await wait { view.outlineView.headings.count == 3 && view.outlineView.headings[0].title == "A" }
        #expect(view.outlineView.headings.map(\.title) == ["A", "B", "C"])
    }

    @Test
    func aNarrowPaneHasNoOutline() async throws {
        let view = try await view(sections)
        defer { close() }
        let minimum = view.outlineMinimumWidth
        // The open panel and a readable column of text fit side by side.
        #expect(minimum >= view.outlineView.panelWidth + MarkdownView.readableTextWidth + 28)
        view.outlineView.setOpen(true)
        view.frame.size.width = minimum - 20
        view.layoutSubtreeIfNeeded()
        #expect(view.outlineView.isHidden)
        #expect(!view.outlineView.isOpen)
        view.frame.size.width = minimum + 20
        view.layoutSubtreeIfNeeded()
        #expect(!view.outlineView.isHidden)
    }

    @Test
    func aClickNearTheEndMarksTheClickedHeadingUntilTheTextScrolls() async throws {
        let view = try await view(sections + "\n\n## Last\n\nShort.")
        defer { close() }
        view.goToHeading(3)
        #expect(view.outlineView.current == 3)
        // The text could not scroll "Last" to the top.
        let clip = view.textView.enclosingScrollView?.contentView
        let lastTop = view.textView.top(ofCharacterAt: (view.textView.string as NSString).range(of: "Last").location)
        #expect(lastTop > (clip?.bounds.minY ?? 0) + MarkdownView.currentSectionDepth)
        scroll(view, to: "Text 10")
        #expect(view.outlineView.current == 0)
    }

    @Test
    func theNamesReadInDarkAndLightAndTheRowUnderThePointerIsHighlighted() async throws {
        let view = try await view(sections)
        defer { close() }
        let outline = view.outlineView
        outline.setOpen(true)
        let rows = outline.subviews.flatMap(\.descendants).compactMap { $0 as? NSButton }
        let colors = rows.compactMap { $0.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor }
        #expect(colors.count == 3)
        /// Every name, current or not, is near white in dark and near black
        /// in light.
        func brightness(_ color: NSColor, _ name: NSAppearance.Name) throws -> CGFloat {
            var value: CGFloat = 0
            try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                value = color.usingColorSpace(.sRGB)?.brightnessComponent ?? 0
            }
            return value
        }
        for color in colors {
            #expect(try brightness(color, .darkAqua) > 0.8)
            #expect(try brightness(color, .aqua) < 0.2)
        }
        // AppKit draws the bezel of a row only while the pointer is on it.
        #expect(rows.allSatisfy { $0.isBordered && $0.showsBorderOnlyWhileMouseInside })
        outline.setOpen(false)
        #expect(!outline.isOpen)
    }

    @Test
    func aLongOpenOutlineKeepsItsLeftInsetAfterAScroll() async throws {
        let many = (0 ..< 400).map { "## Heading \($0)\n\ntext" }.joined(separator: "\n\n")
        let view = try await view(many)
        defer { close() }
        let outline = view.outlineView
        let list = try #require(outline.subviews.flatMap(\.descendants).compactMap { $0 as? NSScrollView }.first)
        // A scroller that takes space, as with a mouse.
        list.scrollerStyle = .legacy
        outline.setOpen(true)
        #expect(list.hasVerticalScroller && list.verticalScroller?.isHidden == false)
        let names = try #require(list.documentView)
        #expect(names.frame.width <= list.contentSize.width)
        names.scroll(NSPoint(x: 40, y: 2000))
        #expect(list.contentView.bounds.minX == 0)
        let row = try #require(names.subviews.compactMap { $0 as? NSButton }.first)
        #expect(row.frame.minX >= 6)
        // The names have the width of the panel, not of the closed column.
        #expect(row.frame.width > 100)
    }
}

private extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

private extension NSView {
    var descendants: [NSView] {
        [self] + subviews.flatMap(\.descendants)
    }
}
