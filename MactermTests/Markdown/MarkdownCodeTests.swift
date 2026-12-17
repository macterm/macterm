import AppKit
@testable import Macterm
import Testing

struct MarkdownCodeTests {
    /// The kind of each part with a color, as `text=kind`.
    private func tokens(_ text: String, _ language: String) async -> [String] {
        await MarkdownHighlighter.shared.tokens(in: MarkdownCode(language: language, text: text)).map {
            "\((text as NSString).substring(with: $0.range))=\($0.kind)"
        }
    }

    @Test
    func findsTheTokensOfCode() async {
        #expect(await tokens("let a = 1 // one", "swift") == ["let=keyword", "1=number", "// one=comment"])
        #expect(await tokens("{\"a\": true}", "json") == ["\"a\"=name", "true=keyword"])
        #expect(await tokens("$ git status\nclean", "shell-session") == ["$=comment", "git=name"])
        #expect(await tokens("-old\n+new", "diff") == ["-=deleted", "old\n=deleted", "+=added", "new=added"])
    }

    @Test
    func countsRangesInUTF16() async {
        let code = MarkdownCode(language: "swift", text: "\"👩‍💻\"; let")
        let last = await MarkdownHighlighter.shared.tokens(in: code).last
        #expect(last == .init(range: NSRange(location: 9, length: 3), kind: .keyword))
    }

    @Test
    func codeInAStringHasItsOwnKinds() async {
        #expect(await tokens("`a${b + 1}`", "js") == ["`=string", "a=string", "1=number", "`=string"])
    }

    /// These languages find their tokens in hooks.
    @Test
    func theHooksOfALanguageRun() async {
        #expect(await tokens("<b><?php echo 1; ?></b>", "php").contains("echo=keyword"))
    }

    @Test(arguments: [
        ("jsonc", "// a"),
        ("zsh", "# a"),
        ("c++", "// a"),
        ("c#", "// a"),
        ("golang", "// a"),
        ("rs", "// a"),
        ("objective-c", "// a"),
        ("make", "# a"),
        ("html", "<!-- a -->"),
        ("yml", "# a"),
        ("ts", "// a"),
        ("sh", "# a"),
        ("tsx", "// a"),
        ("pwsh", "# a"),
        ("tf", "# a"),
        ("vue", "<!-- a -->"),
    ])
    func knowsTheOtherNamesOfALanguage(_ language: String, _ comment: String) async {
        #expect(await tokens(comment, language) == ["\(comment)=comment"])
    }

    /// The last three are properties of the table of languages, not languages.
    @Test(arguments: ["nu", "text", "nothing", "", "extend", "constructor", "__proto__"])
    func anUnknownLanguageStaysPlain(_ language: String) async {
        #expect(await tokens("let a = \"b\" # c", language).isEmpty)
    }

    /// The time of Prism for an odd text grows with the square of its length.
    @Test
    func aBlockOverALimitStaysPlain() async {
        let line = "let a = 1\n"
        let count = MarkdownHighlighter.longestCode / line.count
        #expect(await tokens(String(repeating: line, count: count), "swift").count == count * 2)
        #expect(await tokens(String(repeating: line, count: count + 1), "swift").isEmpty)
        let name = String(repeating: "a", count: MarkdownHighlighter.longestLine - 4)
        #expect(await tokens("let \(name)\nlet b", "swift").count == 2)
        #expect(await tokens("let \(name)a\nlet b", "swift").isEmpty)
    }

    /// Each place in the block is in the range that comes with its color.
    @Test
    func findsTheColorOfEachPlace() {
        let block = MarkdownCodeBlock(MarkdownCode(language: "swift", text: "ab12 c\"\""))
        #expect(block.color(at: 3) == (nil, NSRange(location: 0, length: 8)))
        block.tokens = [
            .init(range: NSRange(location: 2, length: 1), kind: .keyword),
            .init(range: NSRange(location: 3, length: 1), kind: .number),
            .init(range: NSRange(location: 6, length: 1), kind: .string),
        ]
        #expect(block.color(at: 0) == (nil, NSRange(location: 0, length: 2)))
        #expect(block.color(at: 2) == (.systemPurple, NSRange(location: 2, length: 1)))
        #expect(block.color(at: 3) == (.systemBlue, NSRange(location: 3, length: 1)))
        #expect(block.color(at: 4) == (nil, NSRange(location: 4, length: 2)))
        #expect(block.color(at: 6) == (.systemRed, NSRange(location: 6, length: 1)))
        #expect(block.color(at: 7) == (nil, NSRange(location: 7, length: 1)))
    }

    @Test(arguments: [
        ("```swift\na\n```", "swift"), ("```Rust,ignore\na\n```", "rust"), ("```js title=a\na\n```", "js"), ("```js{1,3}\na\n```", "js"), (
            "```ts:line-numbers\na\n```",
            "ts"
        ),
        ("---\na: 1\n---\n", "yaml"), ("<pre lang=\"sh\">a</pre>", "sh"), ("```\na\n```", nil), ("    a", nil),
    ])
    func findsTheLanguageOfABlock(_ markdown: String, _ language: String?) throws {
        let pre = try #require(MarkdownParser.parse(markdown).first("pre"))
        #expect(MarkdownCode.language(of: pre) == language)
    }
}
