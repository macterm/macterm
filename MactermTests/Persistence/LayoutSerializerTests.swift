import Foundation
@testable import Macterm
import Testing

@MainActor
struct LayoutSerializerTests {
    /// The tabs of a project with one tab of `root`.
    private func tabs(_ root: SplitNode) -> [TerminalTab] {
        [TerminalTab(id: UUID(), splitRoot: root, focusedPaneID: root.allPanes().first?.id)]
    }

    @Test
    func emits_tab_topology_with_direction_and_ratio() {
        let (tree, _) = build(H(pane("a", projectPath: "/proj"), pane("b", projectPath: "/proj/sub"), ratio: 0.7))
        let ws = tabs(tree)

        let file = LayoutSerializer.layout(tabs: ws, projectName: "proj", projectRoot: "/proj")
        #expect(file.tabs.count == 1)
        guard case let .split(b) = file.tabs[0].layout else {
            Issue.record("expected split")
            return
        }
        #expect(b.direction == .horizontal)
        #expect(b.ratio == 0.7)
    }

    @Test
    func cwd_is_emitted_project_relative() {
        // Inside the root → relative; the root itself → nil; outside → absolute.
        #expect(LayoutSerializer.relativePath("/proj/api", to: "/proj") == "./api")
        #expect(LayoutSerializer.relativePath("/proj", to: "/proj") == nil)
        #expect(LayoutSerializer.relativePath("/elsewhere", to: "/proj") == "/elsewhere")
    }

    @Test
    func remote_cwd_round_trips_as_pure_strings() {
        // Remote specs (#104) never touch local filesystem semantics: the root
        // itself → nil, a spec extending the root → the bare relative suffix
        // (LayoutBuilder.resolveCwd joins it back to the identical spec), and
        // anything else passes through verbatim.
        let root = "devbox:~/dev/api"
        #expect(LayoutSerializer.relativePath(root, to: root) == nil)
        #expect(LayoutSerializer.relativePath("devbox:~/dev/api/sub", to: root) == "sub")
        #expect(LayoutBuilder.resolveCwd("sub", projectRoot: root) == "devbox:~/dev/api/sub")
        #expect(LayoutSerializer.relativePath("devbox:/srv/other", to: root) == "devbox:/srv/other")
    }

    @Test
    func records_remote_foreground_command_through_the_default_seam() {
        // Remote pane (#104): the default liveCommand seam answers from the
        // probe-cached remote foreground, so Save Layout captures a running
        // command with no local pid (the bug: it used to save an empty leaf).
        let root = "devbox:~/dev/api"
        let projectID = UUID()
        let pane = Pane(projectPath: root, projectID: projectID)
        pane.applyForeground(SessionForeground(comm: "btop", command: "btop --utf-force"))
        let ws = tabs(.pane(pane))

        let file = LayoutSerializer.layout(tabs: ws, projectName: "api", projectRoot: root)
        guard case let .pane(p) = file.tabs[0].layout else {
            Issue.record("expected leaf")
            return
        }
        #expect(p.run == "btop --utf-force")
        #expect(p.cwd == nil)
        #expect(p.shell == nil)
    }

    @Test
    func omits_run_for_remote_pane_idle_at_its_prompt() {
        // The probe reporting the session's shell means an idle prompt —
        // nothing to record, same as a local idle pane.
        let root = "devbox:~/dev/api"
        let projectID = UUID()
        let pane = Pane(projectPath: root, projectID: projectID)
        pane.applyForeground(SessionForeground(comm: "-zsh", command: "-zsh"))
        let ws = tabs(.pane(pane))

        let file = LayoutSerializer.layout(tabs: ws, projectName: "api", projectRoot: root)
        guard case let .pane(p) = file.tabs[0].layout else {
            Issue.record("expected leaf")
            return
        }
        #expect(p.run == nil)
    }

    @Test
    func records_live_running_command_per_pane() {
        // Save records what the pane is *currently* running (its live foreground
        // command), not what it was spawned with.
        let projectID = UUID()
        let ws = tabs(.pane(Pane(projectPath: "/proj", projectID: projectID)))

        let file = LayoutSerializer.layout(tabs: ws, projectName: "proj", projectRoot: "/proj", liveCommand: { _ in "btop" })
        guard case let .pane(p) = file.tabs[0].layout else {
            Issue.record("expected leaf")
            return
        }
        #expect(p.run == "btop")
    }

    @Test
    func omits_run_for_idle_pane() {
        // Pane idle at a prompt (no live command) → no run, even if it was
        // spawned with one.
        let projectID = UUID()
        let ws = tabs(.pane(Pane(projectPath: "/proj", projectID: projectID, start: .typed("btop"))))

        let file = LayoutSerializer.layout(tabs: ws, projectName: "proj", projectRoot: "/proj", liveCommand: { _ in nil })
        guard case let .pane(p) = file.tabs[0].layout else {
            Issue.record("expected leaf")
            return
        }
        #expect(p.run == nil)
    }

    @Test
    func records_live_shell_when_pane_sits_in_one() {
        // A pane the user dropped into a non-default shell (e.g. `zsh` from `nu`)
        // saves that shell as `shell:`.
        let projectID = UUID()
        let ws = tabs(.pane(Pane(projectPath: "/proj", projectID: projectID)))

        let file = LayoutSerializer.layout(
            tabs: ws,
            projectName: "proj",
            projectRoot: "/proj",
            liveCommand: { _ in nil },
            liveShell: { _ in "/bin/zsh" }
        )
        guard case let .pane(p) = file.tabs[0].layout else {
            Issue.record("expected leaf")
            return
        }
        #expect(p.shell == "/bin/zsh")
        #expect(p.run == nil)
    }

    @Test
    func omits_shell_when_pane_is_in_default_shell() {
        // Idle in the default login shell → no shell recorded (liveShell returns
        // nil for the default), so the layout stays portable.
        let projectID = UUID()
        let ws = tabs(.pane(Pane(projectPath: "/proj", projectID: projectID)))

        let file = LayoutSerializer.layout(
            tabs: ws,
            projectName: "proj",
            projectRoot: "/proj",
            liveCommand: { _ in nil },
            liveShell: { _ in nil }
        )
        guard case let .pane(p) = file.tabs[0].layout else {
            Issue.record("expected leaf")
            return
        }
        #expect(p.shell == nil)
    }

    @Test
    func save_then_load_round_trips_topology_through_the_central_store() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("layout-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.path
        let store = ProjectFileStore(directoryURL: dir.appendingPathComponent("projects"))

        let projectID = UUID()
        let tree = SplitNode.split(SplitBranch(
            direction: .vertical,
            ratio: 0.4,
            first: .pane(Pane(projectPath: root, projectID: projectID, start: .typed("npm run dev"))),
            second: .pane(Pane(projectPath: root, projectID: projectID))
        ))
        let ws = tabs(tree)

        let layout = LayoutSerializer.layout(tabs: ws, projectName: "proj", projectRoot: root, liveCommand: { $0.start?.text })
        try store.write(ProjectFile(name: "proj", path: root, tabs: layout.tabs), projectName: "proj")
        let loaded = try #require(try store.loadFull(forProjectPath: root))

        #expect(loaded.path == root)
        guard case let .split(b) = loaded.tabs?[0].layout else {
            Issue.record("expected split")
            return
        }
        #expect(b.direction == .vertical)
        #expect(b.ratio == 0.4)
        guard case let .pane(first) = b.first else { Issue.record("expected leaf")
            return
        }
        #expect(first.run == "npm run dev")
    }

    // MARK: - A pane that shows a Markdown file

    private func leaf(_ node: LayoutNode) -> LayoutPane? {
        if case let .pane(pane) = node { pane } else { nil }
    }

    @Test
    func a_markdown_pane_saves_its_file_relative_to_the_project_and_nothing_else() {
        let projectID = UUID()
        let inside = Pane(projectPath: "/proj", projectID: projectID, markdown: "/proj/docs/plan.md")
        let outside = Pane(projectPath: "/proj", projectID: projectID, markdown: "/notes/todo.md")
        let whatsNew = Pane(projectPath: "/proj", projectID: projectID, markdown: Pane.whatsNewFile)
        let file = LayoutSerializer.layout(
            tabs: tabs(.pane(inside)) + tabs(.pane(outside)) + tabs(.pane(whatsNew)),
            projectName: "proj",
            projectRoot: "/proj",
            liveCommand: { _ in "btop" },
            liveShell: { _ in "/bin/zsh" }
        )
        #expect(file.tabs.map { leaf($0.layout) } == [
            LayoutPane(markdown: "./docs/plan.md"),
            LayoutPane(markdown: "/notes/todo.md"),
            LayoutPane(markdown: Pane.whatsNewFile),
        ])
    }

    @Test
    func a_remote_markdown_pane_saves_its_path_on_the_host() {
        let root = "devbox:/srv/api"
        let projectID = UUID()
        let inside = Pane(projectPath: root, projectID: projectID, markdown: "/srv/api/docs/plan.md")
        let outside = Pane(projectPath: root, projectID: projectID, markdown: "/etc/notes.md")
        let file = LayoutSerializer.layout(tabs: tabs(.pane(inside)) + tabs(.pane(outside)), projectName: "api", projectRoot: root)
        #expect(file.tabs.map { leaf($0.layout)?.markdown } == ["docs/plan.md", "/etc/notes.md"])
        #expect(LayoutBuilder.resolveMarkdown("docs/plan.md", projectRoot: root) == (root, "/srv/api/docs/plan.md"))
    }

    @Test
    func a_pinned_markdown_pane_saves_a_path_that_is_complete_in_itself() {
        let home = ProjectPath.currentHome
        let local = Pane(projectPath: home, projectID: UUID(), markdown: home + "/notes/plan.md")
        let remote = Pane(projectPath: "me@devbox:/srv", projectID: UUID(), markdown: "/srv/plan.md")
        #expect(leaf(LayoutSerializer.pinnedDeclaration(for: tabs(.pane(local))[0]).layout)?.markdown == "~/notes/plan.md")
        #expect(leaf(LayoutSerializer.pinnedDeclaration(for: tabs(.pane(remote))[0]).layout)?.markdown == "me@devbox:/srv/plan.md")
        // The way back: the folder of the file is the pane's folder.
        let marker = PinnedTabs.pathMarker
        #expect(LayoutBuilder.resolveMarkdown("~/notes/plan.md", projectRoot: marker) == (home + "/notes", home + "/notes/plan.md"))
        #expect(LayoutBuilder.resolveMarkdown("me@devbox:/srv/plan.md", projectRoot: marker) == ("me@devbox:/srv", "/srv/plan.md"))
        #expect(LayoutBuilder.resolveMarkdown(Pane.whatsNewFile, projectRoot: marker) == (home, Pane.whatsNewFile))
    }
}
