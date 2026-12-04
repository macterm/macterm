import Foundation

/// One row of the sidebar's own outline view (design 016) and the rows
/// under it. A project row holds its tabs, then the projects inside it. A
/// tab row, a pinned row and a scratch row have no children.
struct SidebarOutlineNode: Equatable {
    let item: SidebarItem
    var children: [SidebarOutlineNode] = []

    /// The top-level rows in the order of the `List`: the pinned rows, the
    /// project tree, then the scratch rows. `tabs` gives the tabs of a
    /// project in their order.
    static func roots(
        pinned: [SidebarItem],
        projects: [SidebarNode],
        tabs: (UUID) -> [UUID],
        scratch: [SidebarItem]
    ) -> [SidebarOutlineNode] {
        func project(_ node: SidebarNode) -> SidebarOutlineNode {
            let id = node.project.id
            return SidebarOutlineNode(
                item: .project(id),
                children: tabs(id).map { SidebarOutlineNode(item: .tab(projectID: id, tabID: $0)) }
                    + node.children.map(project)
            )
        }
        return pinned.map { SidebarOutlineNode(item: $0) }
            + projects.map(project)
            + scratch.map { SidebarOutlineNode(item: $0) }
    }
}

/// One update of the outline view, as `NSOutlineView` takes it inside
/// `beginUpdates` and `endUpdates`. A nil parent is the top level. Each index
/// is in the rows as they are after the changes before it. A move takes the
/// row out first, so `toIndex` is its index after the move.
enum SidebarOutlineChange: Equatable {
    case remove(parent: SidebarItem?, index: Int)
    case insert(parent: SidebarItem?, index: Int)
    case move(fromParent: SidebarItem?, fromIndex: Int, toParent: SidebarItem?, toIndex: Int)
}

/// The changes that turn the rows of the outline view into the rows of the
/// model. The outline view raises when the changes and its data source do
/// not agree. Thus the function applies its changes to a copy of the old
/// rows. It returns nil when the copy is not the same as the new rows, and
/// the outline view then reloads (fail closed).
enum SidebarOutlineDiff {
    static func changes(from old: [SidebarOutlineNode], to new: [SidebarOutlineNode]) -> [SidebarOutlineChange]? {
        var rows = Rows(old)
        guard rows.isValid else { return nil }
        var changes: [SidebarOutlineChange] = []

        // 1. Remove each row that the new rows do not have. A removed
        // project takes the rows under it.
        let kept = Rows(new)
        guard kept.isValid else { return nil }
        for item in rows.preorder() where kept.parent[item] == nil {
            // Already gone with a removed project above it.
            guard let parent = rows.parent[item], let index = rows.children[parent]?.firstIndex(of: item) else { continue }
            changes.append(.remove(parent: parent, index: index))
            rows.remove(item, from: parent, at: index)
        }

        /// 2. Put each new row in its place, from the top down. A row that is
        /// in the rows moves there; a row that is not comes in with the rows
        /// under it.
        func place(_ nodes: [SidebarOutlineNode], in parent: SidebarItem?) -> Bool {
            for (index, node) in nodes.enumerated() {
                let siblings = rows.children[parent] ?? []
                if index < siblings.count, siblings[index] == node.item {
                    // In place.
                } else if let from = rows.parent[node.item] {
                    // A project never moves into itself or into a project
                    // inside it: AppKit has no such move.
                    if let parent, parent == node.item || rows.isAncestor(node.item, of: parent) { return false }
                    guard let fromIndex = rows.children[from]?.firstIndex(of: node.item) else { return false }
                    changes.append(.move(fromParent: from, fromIndex: fromIndex, toParent: parent, toIndex: index))
                    rows.children[from]?.remove(at: fromIndex)
                    rows.insert(node.item, into: parent, at: index)
                } else {
                    // A new row brings the rows under it. None of them may
                    // be in the rows already: that is a move into a new row.
                    let subtree = Rows([node])
                    guard subtree.isValid, subtree.parent.keys.allSatisfy({ rows.parent[$0] == nil }) else { return false }
                    changes.append(.insert(parent: parent, index: index))
                    rows.insert(node, into: parent, at: index)
                    continue
                }
                guard place(node.children, in: node.item) else { return false }
            }
            return true
        }
        guard place(new, in: nil), rows == kept else { return nil }
        return changes
    }

    /// The rows as a table: the children of each parent (nil is the top
    /// level) and the parent of each row.
    private struct Rows: Equatable {
        var children: [SidebarItem?: [SidebarItem]] = [:]
        var parent: [SidebarItem: SidebarItem?] = [:]
        /// False when a row is in the tree twice.
        private(set) var isValid = true

        init(_ nodes: [SidebarOutlineNode]) {
            add(nodes, under: nil)
        }

        static func == (lhs: Rows, rhs: Rows) -> Bool {
            lhs.children.filter { !$0.value.isEmpty } == rhs.children.filter { !$0.value.isEmpty } && lhs.parent == rhs.parent
        }

        private mutating func add(_ nodes: [SidebarOutlineNode], under item: SidebarItem?) {
            for node in nodes {
                if parent[node.item] != nil { isValid = false }
                parent[node.item] = .some(item)
                children[item, default: []].append(node.item)
                add(node.children, under: node.item)
            }
        }

        /// Every row, each parent before its children.
        func preorder() -> [SidebarItem] {
            func walk(_ item: SidebarItem?) -> [SidebarItem] {
                (children[item] ?? []).flatMap { [$0] + walk($0) }
            }
            return walk(nil)
        }

        func isAncestor(_ item: SidebarItem, of other: SidebarItem) -> Bool {
            var current = parent[other].flatMap(\.self)
            while let row = current {
                if row == item { return true }
                current = parent[row].flatMap(\.self)
            }
            return false
        }

        mutating func remove(_ item: SidebarItem, from parentItem: SidebarItem?, at index: Int) {
            children[parentItem]?.remove(at: index)
            parent[item] = nil
            for child in children[item] ?? [] {
                remove(child, from: item, at: 0)
            }
            children[item] = nil
        }

        /// Puts a row that left its parent in its new place, with the rows
        /// under it.
        mutating func insert(_ item: SidebarItem, into parentItem: SidebarItem?, at index: Int) {
            children[parentItem, default: []].insert(item, at: index)
            parent[item] = .some(parentItem)
        }

        /// Adds a new row with the rows under it.
        mutating func insert(_ node: SidebarOutlineNode, into parentItem: SidebarItem?, at index: Int) {
            insert(node.item, into: parentItem, at: index)
            add(node.children, under: node.item)
        }
    }
}
