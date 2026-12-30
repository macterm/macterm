import Foundation

/// A hand-authored declaration of a project's pane layout and the processes
/// each pane should run. Distinct from `V1ProjectTabs` (the machine-written
/// restore state): a layout is an *input* the user writes, applied on demand to
/// produce the live tabs of a project.
///
/// Never a file of its own — it is the `tabs:` of a central project file
/// (`ProjectFile`, `~/.config/macterm/projects/*.yaml`), reached through
/// `ProjectFile.layoutFile`. Each tab is itself a node (no `layout:` wrapper)
/// with an optional `name:`: a leaf carries the pane fields
/// (`cwd`/`run`/`shell`, or `markdown`) directly, and a split carries
/// `{ split: { direction: <dir>, ratio: <0..1>, first: <node>, second: <node> } }`.
/// See `LayoutNode` for the node wire form and an example.
struct LayoutFile: Codable, Equatable {
    /// Mirrors the owning `ProjectFile.name` when bridged through
    /// `ProjectFile.layoutFile`. Display only — and in practice vestigial:
    /// nothing reads it. `apply` never compares it against the active project
    /// (tab matching keys on `LayoutTab.name`), and Save Layout writes the
    /// project file's `name:` straight from the live project rather than from
    /// here. Drift after a project rename is expected and harmless.
    var name: String?
    var tabs: [LayoutTab]

    /// The first `markdown` of the tabs with no absolute path on the host of
    /// `projectRoot`, or nil. The server refuses such a pane.
    @MainActor
    static func unresolvedMarkdown(in tabs: [LayoutTab], projectRoot: String) -> String? {
        tabs.lazy.flatMap(\.layout.markdownFiles).first { file in
            !LayoutBuilder.isFullMarkdownPath(LayoutBuilder.resolveMarkdown(file, projectRoot: projectRoot).file)
        }
    }
}

/// A tab: a layout node plus an optional `name:` (the tab's title, matched
/// against live tabs on `apply`). The node fields live at the same level as
/// `name` — there's no `layout:` wrapper. `name` is tab-level only; inner split
/// children are plain nodes.
struct LayoutTab: Equatable {
    var name: String?
    var layout: LayoutNode

    init(name: String? = nil, layout: LayoutNode) {
        self.name = name
        self.layout = layout
    }
}

extension LayoutTab: Codable {
    init(from decoder: Decoder) throws {
        let dto = try LayoutNodeDTO(from: decoder)
        name = dto.name
        layout = try LayoutNode(fromDTO: dto, codingPath: decoder.codingPath)
    }

    func encode(to encoder: Encoder) throws {
        try layout.dto(name: name).encode(to: encoder)
    }
}

/// A node in the split tree, exposed as an enum to the rest of the app. Its
/// `Codable` conformance routes through a fully *synthesized* DTO struct
/// (`LayoutNodeDTO`) decoded via a single-value container, rather than a custom
/// keyed-container `init(from:)`. This is deliberate: Yams' decoder surfaces a
/// raw `Node` where a `Mapping` is expected when a custom `init(from:)` opens a
/// keyed container nested inside another custom-decoded value (the recursive
/// split case). Letting Yams drive synthesized decoding of the DTO sidesteps it.
///
/// Wire form: a node is a *split* when it has a `split:` mapping (`direction`,
/// optional `ratio`, and `first`/`second` children); otherwise it's a *leaf*,
/// and the pane fields (`cwd`/`run`/`shell`) apply directly — no `pane:`
/// wrapper. A bare `{}` is a plain-shell leaf.
///
///     split:
///       direction: horizontal
///       ratio: 0.6
///       first:  { run: "npm run dev" }
///       second: { }
indirect enum LayoutNode: Equatable {
    case pane(LayoutPane)
    case split(LayoutBranch)

    /// The `markdown` of each leaf, in tree order.
    var markdownFiles: [String] {
        switch self {
        case let .pane(pane): pane.markdown.map { [$0] } ?? []
        case let .split(branch): branch.first.markdownFiles + branch.second.markdownFiles
        }
    }
}

/// The nested `split:` mapping of a split node.
struct LayoutSplitDTO: Codable, Equatable {
    var direction: SplitDirection
    var ratio: Double?
    var first: LayoutNodeBox?
    var second: LayoutNodeBox?
}

/// Synthesized-Codable wire form of a tab/node. A node is a *split* when it has
/// a `split:` mapping; otherwise it's a *leaf*, and the pane fields
/// (`cwd`/`run`/`shell`) apply directly at this level — no `pane:` wrapper. A
/// bare `{}` is a plain-shell leaf. `name` is only meaningful at the tab level.
struct LayoutNodeDTO: Codable, Equatable {
    /// Tab-level only.
    var name: String?
    // Leaf fields (flattened — see LayoutPane).
    var cwd: String?
    var run: String?
    var shell: String?
    var markdown: String?
    /// Split field (nested mapping).
    var split: LayoutSplitDTO?
}

/// Indirection box so the synthesized `Codable` DTO can hold child nodes
/// (structs can't directly contain themselves).
final class LayoutNodeBox: Codable, Equatable {
    let node: LayoutNode
    init(_ node: LayoutNode) {
        self.node = node
    }

    init(from decoder: Decoder) throws {
        node = try LayoutNode(from: decoder)
    }

    func encode(to encoder: Encoder) throws {
        try node.encode(to: encoder)
    }

    static func == (lhs: LayoutNodeBox, rhs: LayoutNodeBox) -> Bool {
        lhs.node == rhs.node
    }
}

extension LayoutNode: Codable {
    init(from decoder: Decoder) throws {
        let dto = try decoder.singleValueContainer().decode(LayoutNodeDTO.self)
        try self.init(fromDTO: dto, codingPath: decoder.codingPath)
    }

    /// Build a node from an already-decoded DTO. Shared by `LayoutNode` and
    /// `LayoutTab` (a tab is a node with a `name`).
    init(fromDTO dto: LayoutNodeDTO, codingPath: [CodingKey]) throws {
        if let split = dto.split {
            // Split node: requires both children.
            guard let first = split.first?.node, let second = split.second?.node else {
                throw DecodingError.dataCorrupted(.init(
                    codingPath: codingPath,
                    debugDescription: "A `split` node requires both `first` and `second`."
                ))
            }
            self = .split(LayoutBranch(direction: split.direction, ratio: split.ratio, first: first, second: second))
        } else {
            // Leaf node: the pane fields apply directly (a bare `{}` is a plain
            // shell).
            let pane = LayoutPane(cwd: dto.cwd, run: dto.run, shell: dto.shell, markdown: dto.markdown)
            if let problem = pane.markdownProblem {
                throw DecodingError.dataCorrupted(.init(codingPath: codingPath, debugDescription: problem))
            }
            self = .pane(pane)
        }
    }

    func encode(to encoder: Encoder) throws {
        try dto(name: nil).encode(to: encoder)
    }

    /// The DTO wire form, optionally carrying a tab-level `name`.
    func dto(name: String?) -> LayoutNodeDTO {
        switch self {
        case let .pane(p):
            LayoutNodeDTO(name: name, cwd: p.cwd, run: p.run, shell: p.shell, markdown: p.markdown)
        case let .split(b):
            LayoutNodeDTO(name: name, split: LayoutSplitDTO(
                direction: b.direction,
                ratio: b.ratio,
                first: LayoutNodeBox(b.first),
                second: LayoutNodeBox(b.second)
            ))
        }
    }
}

struct LayoutPane: Codable, Equatable {
    /// Working directory, project-relative (resolved against the project root).
    /// nil → the project root itself.
    var cwd: String?
    /// Command typed into the pane's shell on launch. nil → plain shell.
    var run: String?
    /// Per-pane shell override. nil → file default, else ghostty-config shell.
    var shell: String?
    /// A Markdown file that the pane shows in place of a shell, relative to
    /// the project as `cwd` is, or `Pane.whatsNewFile` (design 019 §2). Such
    /// a pane has no `cwd`, `run` or `shell`.
    var markdown: String?

    /// Why a leaf with `markdown` is not valid, or nil.
    var markdownProblem: String? {
        guard let markdown else { return nil }
        if cwd != nil || run != nil || shell != nil {
            return "A pane with `markdown` cannot have `cwd`, `run` or `shell`."
        }
        if markdown == Pane.whatsNewFile { return nil }
        guard !markdown.hasSuffix("/"), AppState.isMarkdown(URL(fileURLWithPath: markdown)) else {
            return "`markdown` must name a .md or .markdown file."
        }
        return nil
    }
}

/// In-memory split branch. Not directly Codable — `LayoutNode` encodes/decodes
/// the flat wire form (see `LayoutNodeDTO`).
struct LayoutBranch: Equatable {
    var direction: SplitDirection
    /// Split position of the divider, 0...1. Optional in the file; a missing
    /// value means an even split. Use `resolvedRatio` to read with the default.
    var ratio: Double?
    var first: LayoutNode
    var second: LayoutNode

    /// The divider position with the even-split default applied.
    var resolvedRatio: Double { ratio ?? 0.5 }
}

// MARK: - Parsing

enum LayoutFileError: Error, LocalizedError, EnglishDescribedError {
    case parse(underlying: Error)
    /// No central project file declares this project's path.
    case noProjectFile(projectPath: String)
    /// A central project file matches but has no/empty `tabs:` — a bare
    /// declaration with nothing to apply.
    case noTabs
    /// The project has no folder (`Project.hasFolder`). A layout file
    /// matches a project by its folder.
    case noFolder
    /// A `markdown` file with no absolute path on the host: a relative path
    /// in a remote project whose folder starts with `~`.
    case markdownPath(String)
    /// A delete was asked for a file outside the projects directory — a guard
    /// against a stale URL ever reaching `removeItem`.
    case outsideProjectsDirectory(filename: String)
    /// A save cannot read what runs in a pane, and the file has `run` or
    /// `shell` lines that it would remove. `host` is the host of the pane,
    /// nil for a pane of this Mac.
    case unreadPanes(host: String?)
    /// As `unreadPanes`, for a command of this Mac whose arguments do not read.
    case unreadCommand(String)
    /// As `unreadPanes`, for commands that no `run:` line writes so that it
    /// runs the same again (`RunLine`).
    case unwritableCommands([LeftOutCommand])
    /// As `unreadPanes`, for a host whose panes are plain ssh shells, which
    /// Macterm cannot read at all.
    case plainHost(String)

    /// Each message, one time. `detail` is the text of the underlying error,
    /// in the language that the message resolves to.
    private func message(detail: String, list: String = "") -> LocalizedStringResource {
        switch self {
        case .parse: "The layout file is invalid and was not applied.\n\n\(detail)"
        case let .noProjectFile(projectPath): "No layout file declares \(projectPath). Use “Save Layout” to create one."
        case .noTabs: "The layout file declares no tabs, so there is no layout to apply."
        case .noFolder: "This project has no folder, so it has no layout file."
        case let .markdownPath(file): "“\(file)” has no absolute path on the host. Write an absolute path."
        case let .outsideProjectsDirectory(filename): "“\(filename)” is not in the projects directory."
        case .unreadPanes(nil):
            """
            Macterm cannot read what runs in some panes, so it did not change the layout file. \
            Show the project in a window, then save again.
            """
        case let .unreadPanes(host?):
            """
            Macterm cannot read what runs in some panes on \(host), so it did not change the layout file. \
            Connect to \(host), then save again. If \(host) runs plain shells, edit the file instead.
            """
        case let .unreadCommand(command):
            """
            Macterm cannot read what \(command) runs, so it did not change the layout file. \
            Quit \(command), then save again.
            """
        case .unwritableCommands:
            """
            Macterm did not change the layout file, because it cannot write these commands so that they \
            run the same again: \(list). Quit each one, then save again, or edit the file.
            """
        case let .plainHost(host):
            """
            \(host) runs plain shells, so Macterm cannot read what runs in its panes and did not \
            change the layout file. Edit the file to change it.
            """
        }
    }

    private var underlying: Error? {
        if case let .parse(underlying) = self { return underlying }
        return nil
    }

    /// The message of the alert in the GUI, in the user's language.
    var errorDescription: String? {
        var list = ""
        if case let .unwritableCommands(left) = self {
            list = left.map { String(localized: $0.resource) }.formatted(.list(type: .and))
        }
        return String(localized: message(detail: underlying?.localizedDescription ?? "", list: list))
    }

    /// The message in English, which `layout apply` and `layout save` return
    /// to the CLI.
    var englishDescription: String {
        var list = ""
        if case let .unwritableCommands(left) = self {
            list = left.map { String(english: $0.resource) }.joined(separator: ", ")
        }
        return String(english: message(detail: underlying.map(EnglishErrorText.describe) ?? "", list: list))
    }
}
