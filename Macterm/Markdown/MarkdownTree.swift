import cmark_gfm
import cmark_gfm_extensions
import Foundation
import libxml2

/// One element or one text of a Markdown document. Markdown and the HTML in
/// it give the same tree, so the builder has one path for both.
final class MarkdownNode: Sendable {
    static let textTag = "#text"

    let tag: String
    let text: String
    let attributes: [String: String]
    let children: [MarkdownNode]

    init(tag: String, text: String = "", attributes: [String: String] = [:], children: [MarkdownNode] = []) {
        self.tag = tag
        self.text = text
        self.attributes = attributes
        self.children = children
    }

    /// The text of the node and of all in it.
    var plain: String { tag == Self.textTag ? text : children.map(\.plain).joined() }

    /// Whether the node is text with only spaces and line ends.
    fileprivate var isBlank: Bool { tag == Self.textTag && text.allSatisfy(\.isWhitespace) }

    /// The first element with the tag, in document order.
    func first(_ tag: String) -> MarkdownNode? {
        children.lazy.compactMap { $0.tag == tag ? $0 : $0.first(tag) }.first
    }
}

/// Markdown to HTML (swift-cmark), then HTML to a tree (the HTML parser of
/// libxml2, which is in macOS). `<details>` around Markdown is then one
/// element, with no special case. Nothing in the file can run: there is no
/// page and no script.
enum MarkdownParser {
    static func parse(_ markdown: String) -> MarkdownNode {
        let source = frontMatterAsCode(markdown)
        guard let html = html(source) else { return MarkdownNode(tag: "body") }
        return tree(html)
    }

    private static func html(_ markdown: String) -> String? {
        cmark_gfm_core_extensions_ensure_registered()
        // "Unsafe" keeps the HTML in the Markdown. The builder decides what
        // each tag and each link does.
        let options = CMARK_OPT_UNSAFE | CMARK_OPT_FOOTNOTES
        guard let parser = cmark_parser_new(options) else { return nil }
        defer { cmark_parser_free(parser) }
        for name in ["table", "strikethrough", "autolink", "tasklist"] {
            guard let syntax = cmark_find_syntax_extension(name) else { continue }
            cmark_parser_attach_syntax_extension(parser, syntax)
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let document = cmark_parser_finish(parser) else { return nil }
        defer { cmark_node_free(document) }
        guard let rendered = cmark_render_html(document, options, cmark_parser_get_syntax_extensions(parser)) else { return nil }
        defer { free(rendered) }
        return "<html><body>" + markParagraphsInHeadings(String(cString: rendered)) + "</body></html>"
    }

    /// libxml2 ends a heading at a `<p>` in it, but browsers do not, and some
    /// READMEs have their title there (`<h1><p align="center">`). The mark
    /// tells such a paragraph from one that comes after an empty heading.
    private static func markParagraphsInHeadings(_ html: String) -> String {
        html.replacing(/(<[hH][1-6](?:\s[^>]*)?>\s*<[pP])(?=[\s>])/) { "\($0.1) \(headingMark)=\"\"" }
    }

    private static let headingMark = "data-macterm-in-heading"

    private static func tree(_ html: String) -> MarkdownNode {
        let options = HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue
            | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NONET.rawValue
        guard let document = htmlReadMemory(html, Int32(html.utf8.count), nil, "UTF-8", Int32(options)) else {
            return MarkdownNode(tag: "body")
        }
        defer { xmlFreeDoc(document) }
        let root = MarkdownNode(tag: "root", children: nodes(from: xmlDocGetRootElement(document)))
        return root.first("body") ?? root
    }

    /// The node and its next siblings. Comments and processing instructions
    /// give no node. libxml2 limits the depth of the elements, so the
    /// recursion has a limit too.
    private static func nodes(from first: xmlNodePtr?) -> [MarkdownNode] {
        var result: [MarkdownNode] = []
        var next = first
        while let pointer = next {
            let node = pointer.pointee
            next = node.next
            if node.type == XML_TEXT_NODE || node.type == XML_CDATA_SECTION_NODE {
                if let content = node.content {
                    result.append(MarkdownNode(tag: MarkdownNode.textTag, text: String(cString: content)))
                }
            } else if node.type == XML_ELEMENT_NODE, let name = node.name {
                let element = MarkdownNode(
                    tag: String(cString: name).lowercased(),
                    attributes: attributes(of: node),
                    children: nodes(from: node.children)
                )
                if element.attributes[headingMark] != nil, let index = result.lastIndex(where: { $0.tag != MarkdownNode.textTag }),
                   result[index].tag.wholeMatch(of: /h[1-6]/) != nil
                {
                    let heading = result[index]
                    result.removeSubrange(index...)
                    result.append(MarkdownNode(
                        tag: heading.tag,
                        attributes: element.attributes.merging(heading.attributes) { $1 },
                        children: element.children
                    ))
                } else {
                    result.append(element)
                }
            }
        }
        return result
    }

    private static func attributes(of node: xmlNode) -> [String: String] {
        var result: [String: String] = [:]
        var next = node.properties
        while let pointer = next {
            let attribute = pointer.pointee
            next = attribute.next
            guard let name = attribute.name else { continue }
            let value = attribute.children?.pointee.content.map { String(cString: $0) }
            result[String(cString: name).lowercased()] = value ?? ""
        }
        return result
    }

    /// Front matter (a YAML block between two `---` lines at the top) as a
    /// code block. Without this, it shows as a line and a large heading. The
    /// first line in it must be a key or a comment, because a document can
    /// also start with a line (`---`).
    static func frontMatterAsCode(_ markdown: String) -> String {
        let text = markdown.hasPrefix("\u{FEFF}") ? String(markdown.dropFirst()) : markdown
        guard text.hasPrefix("---") else { return text }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
        guard lines[0].trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }),
              let key = lines[1 ..< end].first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              key.contains(/^(#|[\w.\-"' ]+:(\s|$))/)
        else { return text }
        let fence = "~~~~~~~~"
        return ([fence + "yaml"] + lines[1 ..< end].map(String.init) + [fence] + lines[(end + 1)...].map(String.init))
            .joined(separator: "\n")
    }
}
