import AppKit
@testable import Macterm
import Testing

/// The viewer in a window that the test does not show.
@MainActor
struct MarkdownViewerTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let viewers = MarkdownViewers()

    private func write(_ text: String, _ name: String = "a.md") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func viewer(_ text: String) async throws -> MarkdownViewer {
        let viewer = try viewers.add(write(text))
        await viewer.waitForLoad()
        return viewer
    }

    private func close(_ viewer: MarkdownViewer) {
        viewer.window.close()
        try? FileManager.default.removeItem(at: folder)
    }

    private func wait(until condition: () -> Bool) async {
        for _ in 0 ..< 100 where !condition() {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func key(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        ))
    }

    private var long: String { (0 ..< 300).map { "Paragraph \($0)." }.joined(separator: "\n\n") }

    private func screenText(_ viewer: MarkdownViewer) -> String {
        let string = viewer.textView.string as NSString
        return string.substring(with: string.paragraphRange(for: NSRange(location: viewer.textView.firstVisible.index, length: 0)))
    }

    private func scroll(_ viewer: MarkdownViewer, to text: String) {
        viewer.textView.scroll(toCharacter: (viewer.textView.string as NSString).range(of: text).location, offset: 0)
    }

    @Test
    func theWindowIsNotATerminalWindow() async throws {
        let viewer = try await viewer("# A")
        defer { close(viewer) }
        #expect(!AppDelegate.isTerminalWindowCandidate(viewer.window))
        #expect(viewer.window.title == "a.md")
        #expect(viewer.window.representedURL == viewer.url)
        #expect(viewer.textView.textLayoutManager == nil, "the viewer needs TextKit 1")
    }

    @Test
    func aClosedViewerIsForgotten() async throws {
        let viewer = try await viewer("# A")
        #expect(viewers.viewers.count == 1)
        close(viewer)
        #expect(viewers.viewers.isEmpty)
    }

    @Test
    func reloadsAndKeepsThePlace() async throws {
        let viewer = try await viewer(long)
        defer { close(viewer) }
        scroll(viewer, to: "Paragraph 200.")
        #expect(screenText(viewer) == "Paragraph 200.\n")
        _ = try write("New text.\n\n" + long)
        await wait { viewer.textView.string.hasPrefix("New text.") }
        #expect(screenText(viewer) == "Paragraph 200.\n")
    }

    @Test
    func textSizeKeepsThePlace() async throws {
        let viewer = try await viewer(long)
        defer { close(viewer) }
        scroll(viewer, to: "Paragraph 200.")
        #expect(try viewer.window.performKeyEquivalent(with: key("=", code: 24, .command, in: viewer.window)))
        #expect(viewer.scale > 1)
        #expect(screenText(viewer) == "Paragraph 200.\n")
        #expect(try viewer.window.performKeyEquivalent(with: key("0", code: 29, .command, in: viewer.window)))
        #expect(viewer.scale == 1)
    }

    @Test
    func aSectionChangesOnlyItsOwnText() async throws {
        let viewer = try await viewer("before\n\n<details><summary>More</summary>\n\ninside\n\n</details>\n\nafter")
        defer { close(viewer) }
        let before = viewer.textView.string
        viewer.follow(.section("0#More"))
        #expect(viewer.textView.string == before.replacing("More\n", with: "More\ninside\n"))
        viewer.follow(.section("0#More"))
        #expect(viewer.textView.string == before)
    }

    @Test
    func aLinkIntoAClosedSectionOpensIt() async throws {
        let viewer = try await viewer("<details><summary>More</summary>\n\n## Deep\n\n</details>\n")
        defer { close(viewer) }
        viewer.follow(.anchor("deep"))
        #expect(viewer.textView.string.contains("Deep"))
    }

    @Test
    func backGoesToThePlaceInTheFileBefore() async throws {
        let other = try write("# Other", "b.md")
        let viewer = try await viewer(long)
        defer { close(viewer) }
        scroll(viewer, to: "Paragraph 200.")
        viewer.follow(.document(other, anchor: nil))
        await viewer.waitForLoad()
        #expect(viewer.window.title == "b.md")
        #expect(viewer.textView.string == "Other\n")
        #expect(try viewer.window.performKeyEquivalent(with: key("[", code: 33, .command, in: viewer.window)))
        await viewer.waitForLoad()
        #expect(viewer.window.title == "a.md")
        #expect(screenText(viewer) == "Paragraph 200.\n")
    }

    @Test
    func openInEditorUsesTheFile() async throws {
        let viewer = try await viewer("# A")
        defer { close(viewer) }
        var opened: URL?
        viewers.openInEditor = { opened = $0 }
        #expect(try viewer.window.performKeyEquivalent(with: key("e", code: 14, .command, in: viewer.window)))
        #expect(opened == viewer.url)
    }

    @Test
    func escapeClosesTheFindBarThenTheWindow() async throws {
        let viewer = try await viewer("# A")
        defer { close(viewer) }
        let scrollView = try #require(viewer.textView.enclosingScrollView)
        #expect(try viewer.window.performKeyEquivalent(with: key("f", code: 3, .command, in: viewer.window)))
        #expect(scrollView.isFindBarVisible)
        try viewer.textView.keyDown(with: key("\u{1B}", code: 53, [], in: viewer.window))
        #expect(!scrollView.isFindBarVisible)
        #expect(viewers.viewers.count == 1)
        try viewer.textView.keyDown(with: key("\u{1B}", code: 53, [], in: viewer.window))
        #expect(viewers.viewers.isEmpty)
    }

    @Test
    func aFileThatIsNotTextShowsTheEmptyState() async throws {
        _ = try write("")
        let url = folder.appending(path: "b.md")
        try Data([0xFF, 0x00]).write(to: url)
        let viewer = viewers.add(url)
        defer { close(viewer) }
        await viewer.waitForLoad()
        #expect(viewer.content == .notText)
        #expect(viewer.textView.window == nil)
        try Data("# Text".utf8).write(to: url)
        await wait { viewer.textView.window != nil }
        #expect(viewer.textView.string == "Text\n")
    }

    @Test
    func theRotorFindsTheHeadings() async throws {
        let viewer = try await viewer("# One\n\ntext\n\n## Two\n\n## Three")
        defer { close(viewer) }
        let view = viewer.textView
        func title(_ range: NSRange?) -> String? {
            range.map { (view.string as NSString).substring(with: $0) }
        }
        let first = view.heading(from: nil, forward: true)
        #expect(title(first) == "One")
        let second = view.heading(from: first, forward: true)
        #expect(title(second) == "Two")
        #expect(title(view.heading(from: second, forward: true)) == "Three")
        #expect(title(view.heading(from: second, forward: false)) == "One")
        #expect(title(view.heading(from: nil, forward: true, filter: "thr")) == "Three")
        #expect(view.accessibilityCustomRotors().contains { $0.type == .heading })
    }

    @Test
    func copyPutsTabsBetweenCellsAndLeavesOutSymbols() async throws {
        let viewer = try await viewer("| a | b |\n| --- | --- |\n| c | d |\n\n- [x] done\n\n> [!NOTE]\n> text")
        defer { close(viewer) }
        viewer.textView.selectAll(nil)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        #expect(viewer.textView.writeSelection(to: pasteboard, type: .string))
        #expect(pasteboard.string(forType: .string) == "a\tb\nc\td\n\ndone\nNote\ntext\n")
    }

    @Test(arguments: [("abcd", "abXcd", 1, 1), ("abcd", "abXcd", 3, 4), ("abcd", "abcd", 2, 2), ("abcdef", "af", 3, 1), ("ab", "", 1, 0)])
    func anIndexFollowsTheText(_ old: String, _ new: String, _ index: Int, _ expected: Int) {
        #expect(MarkdownViewer.index(index, from: old, to: new) == expected)
    }
}
