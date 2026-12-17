import Foundation
@testable import Macterm
import Testing

struct MarkdownFileTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    private func write(_ data: Data) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "a.md")
        try data.write(to: url)
        return url
    }

    @Test
    func onlyTwoExtensionsAreMarkdown() {
        #expect(MarkdownFile.isMarkdown(URL(filePath: "/a/README.md")))
        #expect(MarkdownFile.isMarkdown(URL(filePath: "/a/b.MARKDOWN")))
        #expect(!MarkdownFile.isMarkdown(URL(filePath: "/a/b.mdx")))
        #expect(!MarkdownFile.isMarkdown(URL(filePath: "/a/md")))
    }

    @Test
    func readsTextAndRefusesTheRest() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(try MarkdownFile.read(write(Data("한글".utf8))) == .text("한글"))
        #expect(try MarkdownFile.read(write(Data())) == .text(""))
        #expect(try MarkdownFile.read(write(Data([0xFF, 0xFE, 0x41]))) == .notText)
        #expect(try MarkdownFile.read(write(Data([0x41, 0x00]))) == .notText)
        #expect(try MarkdownFile.read(write(Data("abcd".utf8)), sizeLimit: 3) == .tooLarge)
        #expect(try MarkdownFile.read(write(Data("abc".utf8)), sizeLimit: 3) == .text("abc"))
        #expect(MarkdownFile.read(folder.appending(path: "none.md")) == .missing)
    }
}

struct MarkdownLinkTests {
    private let document = URL(filePath: "/docs/guide/a.md")

    private func link(_ text: String) -> MarkdownLink {
        MarkdownLink(text, from: document)
    }

    @Test
    func linksGoToTheirTargets() throws {
        #expect(try link("https://macterm.app/x#y") == .web(#require(URL(string: "https://macterm.app/x#y"))))
        #expect(try link("//macterm.app") == .web(#require(URL(string: "https://macterm.app"))))
        #expect(try link("mailto:a@example.com") == .web(#require(URL(string: "mailto:a@example.com"))))
        #expect(link("#it%27s") == .anchor("it's"))
        #expect(link("#") == .anchor(""))
        #expect(link("macterm-details:0#More") == .section("0#More"))
        #expect(link("../b%20c.md#part") == .document(URL(filePath: "/docs/b c.md"), anchor: "part"))
        #expect(link("b.md?raw=true") == .document(URL(filePath: "/docs/guide/b.md"), anchor: nil))
        #expect(link("file:///docs/b.md") == .document(URL(filePath: "/docs/b.md"), anchor: nil))
        #expect(link("../run.command") == .file(URL(filePath: "/docs/run.command")))
        #expect(link("file:///Applications/Calculator.app") == .file(URL(filePath: "/Applications/Calculator.app")))
    }

    @Test(arguments: ["javascript:alert(1)", "macterm:x", "ssh://host", "file://server/a.md", "data:text/html,a", ""])
    func otherLinksDoNothing(_ text: String) {
        #expect(link(text) == .none)
    }
}
