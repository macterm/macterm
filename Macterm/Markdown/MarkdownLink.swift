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
    /// Another Markdown file, in the same view.
    case document(URL, anchor: String?)
    /// Any other file or folder. One of this Mac shows in Finder.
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
                    Self.url(url.path(percentEncoded: false), in: document),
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
        self = Self.local(Self.url(path, in: document), anchor: parts.count > 1 ? Self.decoded(parts[1]) : nil)
    }

    /// The file that `path` names in `document`, on the document's own
    /// machine.
    private static func url(_ path: String, in document: URL) -> URL {
        guard let file = RemoteFile(document) else {
            return URL(filePath: path, relativeTo: document.deletingLastPathComponent()).standardizedFileURL
        }
        let folder = (file.path as NSString).deletingLastPathComponent
        return RemoteFile(destination: file.destination, path: RemoteFile.path(path, in: folder)).url
    }

    private static func local(_ url: URL, anchor: String?) -> MarkdownLink {
        MarkdownFile.isMarkdown(url) ? .document(url, anchor: anchor) : .file(url)
    }

    private static func decoded(_ text: some StringProtocol) -> String {
        text.removingPercentEncoding ?? String(text)
    }
}
