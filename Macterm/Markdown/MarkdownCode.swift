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
        // Options can follow the name: `rust,ignore`, `js{1,3}`, `js:line-numbers`.
        let language = (name ?? pre.attributes["lang"]?[...])?.prefix { !",{:".contains($0) }.lowercased()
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

    /// A block over one of these limits stays plain. Nothing can stop a
    /// pattern of Prism that runs, and the time of some grows with the square
    /// of the text: an odd block of 100,000 characters took minutes. At these
    /// limits, all but two of 4664 odd blocks took less than 3 seconds, and the
    /// slowest (Zig) took 19.
    static let longestCode = 10000
    static let longestLine = 500
    /// Code in a README takes some milliseconds. After a block that takes
    /// longer than this, the rest of the document stays plain.
    private let longestTime: Duration

    init(longestTime: Duration = .seconds(1)) {
        self.longestTime = longestTime
    }

    /// Names in use for languages that Prism has under another name.
    private static let aliases = [
        "c#": "csharp",
        "c++": "cpp",
        "cc": "cpp",
        "console": "shell-session",
        "golang": "go",
        "h": "c",
        "hpp": "cpp",
        "jsonc": "json5",
        "make": "makefile",
        "objective-c": "objectivec",
        "patch": "diff",
        "pwsh": "powershell",
        "rs": "rust",
        "terraform": "hcl",
        "tf": "hcl",
        "vue": "html",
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
    /// block that stays plain.
    func tokens(in code: MarkdownCode) -> [MarkdownCode.Token] {
        guard code.text.utf16.count <= Self.longestCode,
              code.text.split(whereSeparator: \.isNewline).allSatisfy({ $0.utf16.count <= Self.longestLine })
        else { return [] }
        let language = Self.aliases[code.language] ?? code.language
        let numbers = function?.call(withArguments: [code.text, language])?.toArray() as? [Int] ?? []
        return stride(from: 0, to: numbers.count - 2, by: 3).compactMap { index in
            MarkdownCode.Kind(rawValue: numbers[index + 2]).map {
                .init(range: NSRange(location: numbers[index], length: numbers[index + 1]), kind: $0)
            }
        }
    }

    /// The tokens of a block, and whether Prism took too long for it.
    func timedTokens(in code: MarkdownCode) -> (tokens: [MarkdownCode.Token], isSlow: Bool) {
        // The first block also loads Prism. That is not its time.
        _ = function
        let start = ContinuousClock.now
        let tokens = tokens(in: code)
        return (tokens, ContinuousClock.now - start > longestTime)
    }
}
