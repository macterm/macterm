import Foundation

/// Emoji names, as `:rocket:`. The table is `emoji.txt`, from gemoji (MIT):
/// one name and its emoji on each line.
enum MarkdownEmoji {
    private static let table: [Substring: Substring] = {
        guard let url = Bundle.main.url(forResource: "emoji", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [:] }
        let pairs = text.split(separator: "\n").compactMap { line -> (Substring, Substring)? in
            let parts = line.split(separator: " ", maxSplits: 1)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        return Dictionary(pairs, uniquingKeysWith: { first, _ in first })
    }()

    /// The text with each known name replaced. An unknown name stays.
    static func replaceNames(in text: String) -> String {
        guard text.contains(":") else { return text }
        return text.replacing(/:([a-z0-9_+\-]+):/) { match in
            table[match.1].map(String.init) ?? String(match.0)
        }
    }
}
