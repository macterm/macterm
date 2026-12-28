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
        #expect(MarkdownFile.read(folder.appending(path: "none.md")) == .unreadable)
        #expect(MarkdownFile.read(folder) == .unreadable)
    }
}

@MainActor
struct MarkdownFileWatcherTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    @Test
    func tellsOfEachChangeOfTheFileOnly() async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "a.md")
        try Data("1".utf8).write(to: url)
        var changes = 0
        let watcher = MarkdownFileWatcher(url: url) { changes += 1 }
        func wait(for count: Int) async {
            for _ in 0 ..< 100 where changes < count {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        // A folder that changes more often than the wait of the watcher.
        let noise = Task { @MainActor in
            for number in 0 ..< 1000 where !Task.isCancelled {
                try? Data().write(to: folder.appending(path: "\(number).log"))
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(changes == 0)
        // An editor that writes a second file and renames it, two times.
        try Data("22".utf8).write(to: url, options: .atomic)
        await wait(for: 1)
        #expect(changes == 1)
        try Data("333".utf8).write(to: url, options: .atomic)
        await wait(for: 2)
        #expect(changes == 2)
        noise.cancel()
        // A write in the new file.
        try Data("4444".utf8).write(to: url)
        await wait(for: 3)
        #expect(changes == 3)
        // The same size, number and date, as on a disk with a coarse clock.
        let path = url.path(percentEncoded: false)
        let date = try #require(FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)
        try Data("5555".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path)
        await wait(for: 4)
        #expect(changes == 4)
        withExtendedLifetime(watcher) {}
    }

    /// A file whose folder is gone too, as after a change of the git branch.
    @Test
    func tellsOfAFileThatComesBackWithItsFolder() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let inner = folder.appending(path: "a/b")
        let url = inner.appending(path: "c.md")
        var changes = 0
        let watcher = MarkdownFileWatcher(url: url) { changes += 1 }
        defer { withExtendedLifetime(watcher) {} }
        for count in 1 ... 2 {
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            // The file comes after the watcher found its folder.
            try await Task.sleep(for: .milliseconds(400))
            changes = 0
            try Data("\(count)".utf8).write(to: url)
            await wait { changes > 0 }
            #expect(changes > 0, "round \(count)")
            changes = 0
            try FileManager.default.removeItem(at: folder)
            await wait { changes > 0 }
        }
    }

    private func wait(until done: () -> Bool) async {
        for _ in 0 ..< 100 where !done() {
            try? await Task.sleep(for: .milliseconds(50))
        }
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
