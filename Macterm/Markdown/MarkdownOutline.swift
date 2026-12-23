import Foundation

/// The parts of a document that have a name: the headings (their link
/// anchors) and the `<details>` sections. One pass over the tree finds them
/// before the text exists, because the text of a closed section is not built,
/// and a link can go into it.
struct MarkdownOutline {
    /// A heading of the document, for the outline of the view
    /// (`MarkdownOutlineView`).
    struct Heading: Equatable {
        /// 1 for `h1` to 6 for `h6`.
        let level: Int
        /// The text of the heading, in one line.
        let title: String
        let anchor: String
    }

    let root: MarkdownNode
    /// The headings in the order of the document, also those in a closed
    /// section.
    private(set) var headings: [Heading] = []
    /// The anchor of each heading, as GitHub makes it: lowercase, with
    /// hyphens for spaces, and a number when the name is there already.
    private(set) var headingAnchors: [ObjectIdentifier: String] = [:]
    /// The key of each section, and the section of each key. The key has the
    /// title in it, so an open section stays open after a change of the file
    /// above it.
    private(set) var keys: [ObjectIdentifier: String] = [:]
    private(set) var sections: [String: MarkdownNode] = [:]
    /// The keys of the sections around each anchor that is in a section, the
    /// outer one first.
    private(set) var sectionsOfAnchor: [String: [String]] = [:]

    init(_ root: MarkdownNode) {
        self.root = root
        var slugs: [String: Int] = [:]
        var titles: [String: Int] = [:]
        visit(root, inside: [], slugs: &slugs, titles: &titles)
    }

    private mutating func visit(
        _ node: MarkdownNode,
        inside parents: [String],
        slugs: inout [String: Int],
        titles: inout [String: Int]
    ) {
        var parents = parents
        if node.tag == "details" {
            let title = node.children.first { $0.tag == "summary" }?.plain.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let key = "\(Self.next(title, in: &titles))#\(title)"
            keys[ObjectIdentifier(node)] = key
            sections[key] = node
            parents.append(key)
        }
        var anchors = [node.attributes["id"], node.attributes["name"]].compactMap(\.self)
        if ["h1", "h2", "h3", "h4", "h5", "h6"].contains(node.tag) {
            let slug = Self.slug(node.plain)
            let number = Self.next(slug, in: &slugs)
            let anchor = number == 0 ? slug : "\(slug)-\(number)"
            headingAnchors[ObjectIdentifier(node)] = anchor
            anchors.append(anchor)
            let title = node.plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            // A heading with no text (only an image) has no name to show.
            if !title.isEmpty {
                headings.append(Heading(level: Int(node.tag.dropFirst()) ?? 1, title: title, anchor: anchor))
            }
        }
        if !parents.isEmpty {
            for anchor in anchors where sectionsOfAnchor[anchor] == nil {
                sectionsOfAnchor[anchor] = parents
            }
        }
        for child in node.children {
            visit(child, inside: parents, slugs: &slugs, titles: &titles)
        }
    }

    /// The heading whose section is at a character of the text: the last
    /// heading at or before it. `places` has the character of each heading,
    /// or nil for a heading that is not in the text (in a closed section).
    /// Nil above the first heading.
    static func current(at index: Int, places: [Int?]) -> Int? {
        places.indices.last { places[$0].map { $0 <= index } == true }
    }

    private static func next(_ name: String, in counts: inout [String: Int]) -> Int {
        defer { counts[name, default: 0] += 1 }
        return counts[name, default: 0]
    }

    static func slug(_ heading: String) -> String {
        String(heading.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().compactMap { character in
            if character == " " || character == "\n" { return "-" }
            return character.isLetter || character.isNumber || character == "-" || character == "_" ? character : nil
        })
    }
}

/// The cells of an HTML or a Markdown table, each at its place in the grid.
/// `rowspan` and `colspan` move the cells after them, as HTML does.
struct MarkdownTableGrid {
    struct Cell {
        let node: MarkdownNode
        let row: Int
        let column: Int
        let rowSpan: Int
        let columnSpan: Int
    }

    /// More columns than a page can show. A span in a file can be any number.
    private static let columnLimit = 100

    private(set) var cells: [Cell] = []
    private(set) var rows = 0
    private(set) var columns = 0

    init(_ table: MarkdownNode) {
        let rowNodes = Self.rowNodes(in: table)
        rows = rowNodes.count
        // For each column, the first row that is free again.
        var freeFrom: [Int] = []
        for (row, node) in rowNodes.enumerated() {
            var column = 0
            for cell in node.children where cell.tag == "td" || cell.tag == "th" {
                while column < freeFrom.count, freeFrom[column] > row {
                    column += 1
                }
                guard column < Self.columnLimit else { break }
                let columnSpan = min(max(Int(cell.attributes["colspan"] ?? "") ?? 1, 1), Self.columnLimit - column)
                let rowSpan = min(max(Int(cell.attributes["rowspan"] ?? "") ?? 1, 1), rows - row)
                cells.append(Cell(node: cell, row: row, column: column, rowSpan: rowSpan, columnSpan: columnSpan))
                while freeFrom.count < column + columnSpan {
                    freeFrom.append(0)
                }
                for index in column ..< column + columnSpan {
                    freeFrom[index] = row + rowSpan
                }
                column += columnSpan
            }
        }
        columns = freeFrom.count
    }

    /// The part of the width of each column, by its longest cell.
    var columnShares: [CGFloat] {
        var shares = [CGFloat](repeating: 1, count: columns)
        for cell in cells where cell.columnSpan == 1 {
            shares[cell.column] = max(shares[cell.column], CGFloat(min(max(cell.node.plain.count, 4), 60)) + 3)
        }
        return shares
    }

    /// The rows of this table, not those of a table in a cell.
    private static func rowNodes(in node: MarkdownNode) -> [MarkdownNode] {
        node.children.flatMap { child -> [MarkdownNode] in
            switch child.tag {
            case "tr": [child]
            case "thead",
                 "tbody",
                 "tfoot": rowNodes(in: child)
            default: []
            }
        }
    }
}
