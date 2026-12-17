import Foundation

/// What a click on a link in a Markdown document does. A file can name any
/// target, so only these are possible, and none of them runs a file.
enum MarkdownLink: Equatable {
    /// A `<details>` section, by its key.
    case section(String)
    /// A place in the same document. An empty name is the top.
    case anchor(String)
    /// A page or an address, in the default app for it.
    case web(URL)
    /// Another Markdown file, in the same window.
    case document(URL, anchor: String?)
    /// Any other local file or folder, shown in Finder.
    case file(URL)
    case none

    init(_ link: String, from document: URL) {
        if link.hasPrefix(MarkdownBuilder.sectionScheme) {
            self = .section(String(link.dropFirst(MarkdownBuilder.sectionScheme.count)))
            return
        }
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if link.hasPrefix("#") {
            self = .anchor(Self.decoded(link.dropFirst()))
            return
        }
        if link.hasPrefix("//") {
            self = URL(string: "https:" + link).map(Self.web) ?? .none
            return
        }
        if let url = URL(string: link), let scheme = url.scheme?.lowercased() {
            switch scheme {
            case "http",
                 "https",
                 "mailto": self = .web(url)
            case "file" where url.host(percentEncoded: false)?.isEmpty ?? true: self = Self.local(
                    url.standardizedFileURL,
                    anchor: url.fragment
                )
            default: self = .none
            }
            return
        }
        let parts = link.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        // GitHub links can have a query (`?raw=true`), which is not in a path.
        let path = Self.decoded(parts[0].prefix { $0 != "?" })
        guard !path.isEmpty else {
            self = .none
            return
        }
        let url = URL(filePath: path, relativeTo: document.deletingLastPathComponent()).standardizedFileURL
        self = Self.local(url, anchor: parts.count > 1 ? Self.decoded(parts[1]) : nil)
    }

    private static func local(_ url: URL, anchor: String?) -> MarkdownLink {
        MarkdownFile.isMarkdown(url) ? .document(url, anchor: anchor) : .file(url)
    }

    private static func decoded(_ text: some StringProtocol) -> String {
        text.removingPercentEncoding ?? String(text)
    }
}
