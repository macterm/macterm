import AppKit
import JavaScriptCore
import os

private let logger = Logger(subsystem: appBundleID, category: "MarkdownCode")

/// The text of one code block and the name of its language.
struct MarkdownCode: Hashable {
    let language: String
    let text: String

    /// A part of the text that has a color.
    struct Token: Equatable {
        let range: NSRange
        let kind: Kind
    }

    /// What a token is. Prism has some hundred names of tokens, and each
    /// language has its own.
    enum Kind: Int, CaseIterable {
        /// The normal text color. It is also the kind of code in a string.
        case plain
        case keyword
        case string
        case number
        case comment
        /// A type, a property or a function.
        case name
        case added
        case deleted

        /// System colors only, not the terminal theme. They follow light and
        /// dark with no new text.
        var color: NSColor {
            switch self {
            case .plain: .labelColor
            case .keyword: .systemPurple
            case .string,
                 .deleted: .systemRed
            case .number: .systemBlue
            case .comment: .secondaryLabelColor
            case .name: .systemIndigo
            case .added: .systemGreen
            }
        }

        /// The names of Prism. A token with another name has the kind of the
        /// token around it.
        var names: String {
            switch self {
            case .plain: "interpolation expression script style spread"
            case .keyword: "keyword boolean literal null nil tag important doctype-tag directive-hash rule"
            case .string: "string char regex attr-value template-string triple-quoted-string string-literal url"
            case .number: "number constant symbol atom entity"
            case .comment: "comment prolog cdata hashbang shebang coord shell-symbol"
            case .name: "class-name property attr-name key variable selector annotation decorator attribute macro function builtin"
            case .added: "inserted"
            case .deleted: "deleted"
            }
        }
    }

    /// The language of a code block from the first word after its fence, or
    /// from `lang` of a `<pre>`. Nil for a block with none.
    static func language(of pre: MarkdownNode) -> String? {
        let name = pre.first("code")?.attributes["class"]?
            .split(separator: " ").first { $0.hasPrefix("language-") }?.dropFirst("language-".count)
        // rustdoc writes its options after a comma: `rust,ignore`.
        let language = (name ?? pre.attributes["lang"]?[...])?.prefix { $0 != "," }.lowercased()
        return language?.isEmpty == false ? language : nil
    }
}

/// A code block in the text, as the value of an attribute on all its text.
final class MarkdownCodeBlock: NSObject {
    let code: MarkdownCode
    /// The tokens, in the order of the text. Nil until the highlighter ends.
    var tokens: [MarkdownCode.Token]?

    init(_ code: MarkdownCode) {
        self.code = code
    }

    /// The color at a place in the block, and the range that has it. Nil is
    /// the color of the text itself.
    func color(at index: Int) -> (color: NSColor?, range: NSRange) {
        let tokens = tokens ?? []
        var low = 0
        var high = tokens.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(tokens[middle].range) <= index { low = middle + 1 } else { high = middle }
        }
        if low < tokens.count, tokens[low].range.contains(index) { return (tokens[low].kind.color, tokens[low].range) }
        let start = low > 0 ? NSMaxRange(tokens[low - 1].range) : 0
        let end = low < tokens.count ? tokens[low].range.location : code.text.utf16.count
        return (nil, NSRange(location: start, length: end - start))
    }
}

/// Finds the tokens of code with Prism (MIT) in JavaScriptCore. Prism gets the
/// code as text and gives back ranges. The code of a document does not run.
actor MarkdownHighlighter {
    static let shared = MarkdownHighlighter()

    /// A longer block stays plain. The time of some patterns of Prism grows
    /// faster than the text, and nothing can stop a pattern that runs.
    static let longestCode = 100_000

    /// Names in use for languages that Prism has under another name.
    private static let aliases = [
        "c#": "csharp",
        "c++": "cpp",
        "console": "shell-session",
        "golang": "go",
        "jsonc": "json5",
        "make": "makefile",
        "objective-c": "objectivec",
        "patch": "diff",
        "rs": "rust",
        "zsh": "bash",
    ]

    /// The tokens as one flat list: the start, the length and the kind of
    /// each. The hooks are a part of some languages (php, jsx).
    private static let script = """
    function tokens(code, language) {
        if (!Object.prototype.hasOwnProperty.call(Prism.languages, language)) return [];
        const grammar = Prism.languages[language];
        if (typeof grammar !== "object") return [];
        const env = { code, grammar, language };
        Prism.hooks.run("before-tokenize", env);
        env.tokens = Prism.tokenize(env.code, env.grammar);
        Prism.hooks.run("after-tokenize", env);
        const result = [];
        let start = 0;
        const add = (item, kind) => {
            if (typeof item === "string") {
                if (kind && item) result.push(start, item.length, kind);
                start += item.length;
            } else if (Array.isArray(item)) {
                for (const part of item) add(part, kind);
            } else {
                const name = [item.type].concat(item.alias || []).find((name) => kinds.has(name));
                add(item.content, name === undefined ? kind : kinds.get(name));
            }
        };
        add(env.tokens, 0);
        return result;
    }
    """

    private lazy var function: JSValue? = {
        guard let url = Bundle.main.url(forResource: "prism", withExtension: "js"),
              let prism = try? String(contentsOf: url, encoding: .utf8),
              let context = JSContext()
        else {
            logger.error("cannot load Prism")
            return nil
        }
        context.exceptionHandler = { _, error in
            logger.error("Prism: \(error?.toString() ?? "", privacy: .public)")
        }
        // With no page, Prism must not look for code to color by itself.
        context.evaluateScript("var Prism = { manual: true, disableWorkerMessageHandler: true };")
        context.evaluateScript(prism)
        let kinds = MarkdownCode.Kind.allCases.flatMap { kind in
            kind.names.split(separator: " ").map { [String($0), kind.rawValue] as [Any] }
        }
        context.setObject(kinds, forKeyedSubscript: "kindList" as NSString)
        context.evaluateScript("const kinds = new Map(kindList);")
        context.evaluateScript(Self.script)
        return context.objectForKeyedSubscript("tokens")
    }()

    /// The tokens that have a color, in the order of the text. Empty for a
    /// language that Prism does not know.
    func tokens(in code: MarkdownCode) -> [MarkdownCode.Token] {
        guard code.text.utf16.count <= Self.longestCode else { return [] }
        let language = Self.aliases[code.language] ?? code.language
        let numbers = function?.call(withArguments: [code.text, language])?.toArray() as? [Int] ?? []
        return stride(from: 0, to: numbers.count - 2, by: 3).compactMap { index in
            MarkdownCode.Kind(rawValue: numbers[index + 2]).map {
                .init(range: NSRange(location: numbers[index], length: numbers[index + 1]), kind: $0)
            }
        }
    }

    /// The tokens of each block. It stops between two blocks when the task is
    /// cancelled.
    func tokens(in blocks: Set<MarkdownCode>) -> [MarkdownCode: [MarkdownCode.Token]] {
        var result: [MarkdownCode: [MarkdownCode.Token]] = [:]
        for block in blocks {
            if Task.isCancelled { break }
            result[block] = tokens(in: block)
        }
        return result
    }
}
