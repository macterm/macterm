import Foundation
@testable import Macterm
import Testing

@MainActor
struct LayoutReconcilerTests {
    /// The tabs of a project with one tab of a split tree.
    private func projectTabs(projectID _: UUID, root: SplitNode, title: String? = nil) -> [TerminalTab] {
        [TerminalTab(id: UUID(), splitRoot: root, focusedPaneID: root.allPanes().first?.id, customTitle: title)]
    }

    /// Parse a layout from a `tabs:` fixture. Throws (rather than `try!`) so a
    /// malformed fixture fails THIS test at its own line instead of crashing
    /// the whole hosted test process.
    private func layout(_ yaml: String) throws -> LayoutFile {
        try LayoutFixture.parse(yaml)
    }

    /// Run the reconciler with a stubbed live-command lookup. Unit tests have no
    /// live surface, so by default we model each pane's *live* command as the
    /// one it was constructed with (`Pane.start`) — i.e. "the pane is
    /// currently running what it was spawned with." Tests exercising idle /
    /// exited processes pass their own `liveCommand`. `liveShellName` models the
    /// basename of the shell an idle pane is running (default: the pane's
    /// declared `shell`, else nil); tests swapping shells inject their own.
    private func plan(
        _ file: LayoutFile,
        projectTabs: [TerminalTab]?,
        projectRoot: String,
        projectID: UUID,
        liveCommand: @escaping (Pane) -> String? = { $0.start?.text },
        liveShellName: @escaping (Pane) -> String? = { $0.shell.map { ($0 as NSString).lastPathComponent } }
    ) -> LayoutReconciler.Plan {
        LayoutReconciler.plan(
            layout: file,
            tabs: projectTabs ?? [],
            projectRoot: projectRoot,
            projectID: projectID,
            liveCommand: liveCommand,
            liveShellName: liveShellName
        )
    }

    @Test
    func remote_pane_matches_its_declared_run_through_the_default_seams() throws {
        // Remote panes (#104): the default liveCommand seam answers from the
        // probe cache and the default liveCwd seam keys on the scp-style
        // projectPath (never the pane's remote-filesystem currentPwd), so a
        // save→apply round trip of a running remote command reuses the pane
        // instead of respawning it.
        let pid = UUID()
        let root = "devbox:~/dev/api"
        let btop = Pane(projectPath: root, projectID: pid)
        btop.applyForeground(SessionForeground(comm: "btop", command: "btop"))
        let ws = projectTabs(projectID: pid, root: .pane(btop))

        let file = try layout("""
        tabs:
          - { run: "btop" }
        """)

        let plan = LayoutReconciler.plan(layout: file, tabs: ws, projectRoot: root, projectID: pid)
        #expect(!plan.isDestructive)
        #expect(plan.tabs[0].root.allPanes().map(\.id) == [btop.id])
    }

    @Test
    func identical_layout_keeps_all_panes_and_destroys_nothing() throws {
        let pid = UUID()
        let dev = Pane(projectPath: "/proj/api", projectID: pid, start: .typed("npm run dev"))
        let shell = Pane(projectPath: "/proj", projectID: pid)
        let ws = projectTabs(projectID: pid, root: .split(SplitBranch(
            direction: .horizontal, ratio: 0.6,
            first: .pane(dev), second: .pane(shell)
        )))

        let file = try layout("""
        tabs:
          - split:
              direction: horizontal
              ratio: 0.6
              first:  { cwd: "./api", run: "npm run dev" }
              second: {}
        """)

        let plan = plan(file, projectTabs: ws, projectRoot: "/proj", projectID: pid)
        #expect(plan.panesToDestroy.isEmpty)
        #expect(!plan.isDestructive)
        // Both live panes reused (same IDs in the new tree).
        let newIDs = Set(plan.tabs[0].root.allPanes().map(\.id))
        #expect(newIDs == Set([dev.id, shell.id]))
    }

    @Test
    func only_ratio_differs_reuses_panes_without_destruction() throws {
        let pid = UUID()
        let dev = Pane(projectPath: "/proj", projectID: pid, start: .typed("npm run dev"))
        let shell = Pane(projectPath: "/proj", projectID: pid)
        let ws = projectTabs(projectID: pid, root: .split(SplitBranch(
            direction: .horizontal, ratio: 0.5,
            first: .pane(dev), second: .pane(shell)
        )))

        let file = try layout("""
        tabs:
          - split:
              direction: horizontal
              ratio: 0.8
              first:  { run: "npm run dev" }
              second: {}
        """)

        let plan = plan(file, projectTabs: ws, projectRoot: "/proj", projectID: pid)
        #expect(plan.panesToDestroy.isEmpty)
        // New ratio applied, panes preserved.
        guard case let .split(b) = plan.tabs[0].root else { Issue.record("expected split")
            return
        }
        #expect(b.ratio == 0.8)
        #expect(Set(plan.tabs[0].root.allPanes().map(\.id)) == Set([dev.id, shell.id]))
    }

    @Test
    func changed_run_respawns_only_that_pane() throws {
        let pid = UUID()
        let dev = Pane(projectPath: "/proj", projectID: pid, start: .typed("npm run dev"))
        let test = Pane(projectPath: "/proj", projectID: pid, start: .typed("npm test"))
        let ws = projectTabs(projectID: pid, root: .split(SplitBranch(
            direction: .vertical, ratio: 0.5,
            first: .pane(dev), second: .pane(test)
        )))

        // dev unchanged, test's command changed.
        let file = try layout("""
        tabs:
          - split:
              direction: vertical
              first:  { run: "npm run dev" }
              second: { run: "npm start" }
        """)

        let plan = plan(file, projectTabs: ws, projectRoot: "/proj", projectID: pid)
        // Exactly the changed pane is destroyed.
        #expect(plan.panesToDestroy.map(\.id) == [test.id])
        #expect(plan.isDestructive)
        let newIDs = Set(plan.tabs[0].root.allPanes().map(\.id))
        #expect(newIDs.contains(dev.id)) // kept
        #expect(!newIDs.contains(test.id)) // replaced
    }

    @Test
    func moved_pane_with_same_identity_survives_structural_edit() throws {
        let pid = UUID()
        let dev = Pane(projectPath: "/proj/api", projectID: pid, start: .typed("npm run dev"))
        let shell = Pane(projectPath: "/proj", projectID: pid)
        // Live: dev is `first`. Declared: dev is `second` (and direction flipped).
        let ws = projectTabs(projectID: pid, root: .split(SplitBranch(
            direction: .horizontal, ratio: 0.5,
            first: .pane(dev), second: .pane(shell)
        )))

        let file = try layout("""
        tabs:
          - split:
              direction: vertical
              first:  {}
              second: { cwd: "./api", run: "npm run dev" }
        """)

        let plan = plan(file, projectTabs: ws, projectRoot: "/proj", projectID: pid)
        #expect(plan.panesToDestroy.isEmpty)
        // dev kept despite moving position; identity matched on (run, cwd).
        #expect(Set(plan.tabs[0].root.allPanes().map(\.id)).contains(dev.id))
    }

    @Test
    func extra_live_pane_is_flagged_for_destruction() throws {
        let pid = UUID()
        let dev = Pane(projectPath: "/proj", projectID: pid, start: .typed("npm run dev"))
        let extra = Pane(projectPath: "/proj", projectID: pid, start: .typed("htop"))
        let ws = projectTabs(projectID: pid, root: .split(SplitBranch(
            direction: .horizontal, ratio: 0.5,
            first: .pane(dev), second: .pane(extra)
        )))

        // Layout only declares dev.
        let file = try layout("""
        tabs:
          - { run: "npm run dev" }
        """)

        let plan = plan(file, projectTabs: ws, projectRoot: "/proj", projectID: pid)
        #expect(plan.panesToDestroy.map(\.id) == [extra.id])
        #expect(plan.isDestructive)
    }

    @Test
    func plain_shells_match_positionally() throws {
        let pid = UUID()
        let s1 = Pane(projectPath: "/proj", projectID: pid)
        let s2 = Pane(projectPath: "/proj", projectID: pid)
        let ws = projectTabs(projectID: pid, root: .split(SplitBranch(
            direction: .horizontal, ratio: 0.5,
            first: .pane(s1), second: .pane(s2)
        )))

        // Two declared plain shells → reuse the two live shells positionally.
        let file = try layout("""
        tabs:
          - split:
              direction: horizontal
              first:  {}
              second: {}
        """)

        let plan = plan(file, projectTabs: ws, projectRoot: "/proj", projectID: pid)
        #expect(plan.panesToDestroy.isEmpty)
        #expect(Set(plan.tabs[0].root.allPanes().map(\.id)) == Set([s1.id, s2.id]))
    }

    @Test
    func declared_shell_mismatch_respawns_the_pane() throws {
        // A pane idle in `nu` against a declared `shell: /bin/zsh` is out of sync
        // — it must be destroyed and respawned, not reused.
        let pid = UUID()
        let live = Pane(projectPath: "/proj", projectID: pid)
        let ws = projectTabs(projectID: pid, root: .pane(live))

        let file = try layout("""
        tabs:
          - shell: /bin/zsh
        """)

        let plan = plan(
            file,
            projectTabs: ws,
            projectRoot: "/proj",
            projectID: pid,
            liveCommand: { _ in nil }, // idle at a prompt
            liveShellName: { _ in "nu" } // …but running nu, not zsh
        )
        #expect(plan.panesToDestroy.map(\.id) == [live.id])
        #expect(plan.isDestructive)
        #expect(!plan.tabs[0].root.allPanes().map(\.id).contains(live.id))
    }

    @Test
    func declared_shell_match_reuses_the_pane() throws {
        // A pane idle in the declared shell is reused, not respawned.
        let pid = UUID()
        let live = Pane(projectPath: "/proj", projectID: pid)
        let ws = projectTabs(projectID: pid, root: .pane(live))

        let file = try layout("""
        tabs:
          - shell: /bin/zsh
        """)

        let plan = plan(
            file,
            projectTabs: ws,
            projectRoot: "/proj",
            projectID: pid,
            liveCommand: { _ in nil },
            liveShellName: { _ in "zsh" }
        )
        #expect(plan.panesToDestroy.isEmpty)
        #expect(plan.tabs[0].root.allPanes().map(\.id) == [live.id])
    }

    @Test
    func no_live_tabs_spawns_everything_non_destructively() throws {
        let pid = UUID()
        let file = try layout("""
        tabs:
          - split:
              direction: horizontal
              first:  { run: "npm run dev" }
              second: {}
        """)

        let plan = plan(file, projectTabs: nil, projectRoot: "/proj", projectID: pid)
        #expect(plan.panesToDestroy.isEmpty)
        #expect(!plan.isDestructive)
        #expect(plan.tabs[0].root.allPanes().count == 2)
    }

    @Test
    func unmatched_live_tab_is_closed() throws {
        let pid = UUID()
        let keep = Pane(projectPath: "/proj", projectID: pid, start: .typed("npm run dev"))
        let goneShell = Pane(projectPath: "/proj", projectID: pid)
        let tabA = TerminalTab(id: UUID(), splitRoot: .pane(keep), focusedPaneID: keep.id, customTitle: "Dev")
        let tabB = TerminalTab(id: UUID(), splitRoot: .pane(goneShell), focusedPaneID: goneShell.id, customTitle: "Scratch")
        let ws = [tabA, tabB]

        // Only the "Dev" tab is declared.
        let file = try layout("""
        tabs:
          - name: "Dev"
            run: "npm run dev"
        """)

        let plan = plan(file, projectTabs: ws, projectRoot: "/proj", projectID: pid)
        #expect(plan.tabsToClose == [tabB.id])
        #expect(plan.panesToDestroy.map(\.id) == [goneShell.id])
        // Dev tab's pane kept.
        #expect(plan.tabs.count == 1)
        #expect(plan.tabs[0].existingTabID == tabA.id)
        #expect(Set(plan.tabs[0].root.allPanes().map(\.id)) == Set([keep.id]))
    }

    @Test
    func pane_idle_despite_declared_run_is_not_in_sync() throws {
        // The reported bug: a pane spawned with `btop` that the user has since
        // quit is idle. Identity is the *live* command, so an idle pane (live
        // command nil) does NOT match a declared `run: btop` — it's destroyed
        // and a fresh pane is spawned to run btop again.
        let pid = UUID()
        let stale = Pane(projectPath: "/proj", projectID: pid, start: .typed("btop"))
        let ws = projectTabs(projectID: pid, root: .pane(stale))

        let file = try layout("""
        tabs:
          - { run: "btop" }
        """)

        // Live command is nil (idle) even though it was spawned with btop.
        let plan = plan(file, projectTabs: ws, projectRoot: "/proj", projectID: pid) { _ in nil }
        #expect(plan.panesToDestroy.map(\.id) == [stale.id])
        #expect(plan.isDestructive)
        // A fresh pane (new id) is planned to run btop.
        let newPanes = plan.tabs[0].root.allPanes()
        #expect(newPanes.count == 1)
        #expect(newPanes[0].id != stale.id)
        #expect(newPanes[0].start == .typed("btop"))
    }

    @Test
    func pane_running_declared_command_stays_in_sync() throws {
        // Counterpart: a pane actually running its declared command matches and
        // is kept untouched.
        let pid = UUID()
        let live = Pane(projectPath: "/proj", projectID: pid, start: .typed("btop"))
        let ws = projectTabs(projectID: pid, root: .pane(live))

        let file = try layout("""
        tabs:
          - { run: "btop" }
        """)

        // Live command equals the declared run.
        let plan = plan(file, projectTabs: ws, projectRoot: "/proj", projectID: pid) { _ in "btop" }
        #expect(plan.panesToDestroy.isEmpty)
        #expect(!plan.isDestructive)
        #expect(plan.tabs[0].root.allPanes().map(\.id) == [live.id])
    }

    // MARK: - A pane that shows a Markdown file

    @Test
    func a_markdown_leaf_opens_a_pane_that_shows_the_file() throws {
        let pid = UUID()
        let plan = try plan(layout("""
        tabs:
          - split:
              direction: horizontal
              first: { run: "npm run dev" }
              second: { markdown: docs/plan.md }
        """), projectTabs: nil, projectRoot: "/proj", projectID: pid)
        let panes = plan.tabs[0].root.allPanes()
        #expect(panes.map(\.markdownFile) == [nil, "/proj/docs/plan.md"])
        #expect(panes[1].sessionName == nil)
        #expect(panes[1].projectPath == "/proj")
        #expect(panes[1].projectID == pid)
    }

    @Test
    func apply_keeps_an_open_file_by_its_path_and_never_uses_it_as_a_shell() throws {
        let pid = UUID()
        let shell = Pane(projectPath: "/proj", projectID: pid)
        let document = Pane(projectPath: "/proj", projectID: pid, markdown: "/proj/docs/plan.md")
        let live = projectTabs(
            projectID: pid,
            root: .split(SplitBranch(direction: .horizontal, first: .pane(document), second: .pane(shell)))
        )

        // The same file is kept, wherever it moves in the tree.
        let same = try plan(layout("""
        tabs:
          - split: { direction: vertical, first: {}, second: { markdown: ./docs/plan.md } }
        """), projectTabs: live, projectRoot: "/proj", projectID: pid)
        #expect(same.tabs[0].root.allPanes().map(\.id) == [shell.id, document.id])
        #expect(!same.isDestructive)

        // A declared shell never takes the file's pane: the file closes and a
        // new shell starts. Its close ends no process, so no question.
        let shells = try plan(layout("""
        tabs:
          - split: { direction: vertical, first: {}, second: {} }
        """), projectTabs: live, projectRoot: "/proj", projectID: pid)
        let panes = shells.tabs[0].root.allPanes()
        #expect(panes.first?.id == shell.id)
        #expect(panes.allSatisfy { $0.markdownFile == nil })
        #expect(shells.panesToDestroy.map(\.id) == [document.id])
        #expect(!shells.isDestructive)

        // Another file is a new pane.
        let other = try plan(layout("""
        tabs:
          - split: { direction: vertical, first: {}, second: { markdown: README.md } }
        """), projectTabs: live, projectRoot: "/proj", projectID: pid)
        #expect(other.tabs[0].root.allPanes().last?.markdownFile == "/proj/README.md")
        #expect(other.panesToDestroy.map(\.id) == [document.id])
    }

    @Test
    func a_file_of_another_host_is_not_the_same_file() throws {
        let pid = UUID()
        let local = Pane(projectPath: "/srv", projectID: pid, markdown: "/srv/plan.md")
        let remote = Pane(projectPath: "devbox:/srv", projectID: pid, markdown: "/srv/plan.md")
        let file = try layout("tabs:\n  - { markdown: plan.md }\n")
        let onHost = plan(file, projectTabs: projectTabs(projectID: pid, root: .pane(local)), projectRoot: "devbox:/srv", projectID: pid)
        #expect(onHost.tabs[0].root.allPanes().first?.id != local.id)
        let kept = plan(file, projectTabs: projectTabs(projectID: pid, root: .pane(remote)), projectRoot: "devbox:/srv", projectID: pid)
        #expect(kept.tabs[0].root.allPanes().first?.id == remote.id)
    }

    @Test
    func a_file_with_no_full_path_on_the_host_is_named() throws {
        let file = try layout("""
        tabs:
          - { markdown: /srv/notes.md }
          - { markdown: docs/plan.md }
        """)
        #expect(LayoutFile.unresolvedMarkdown(in: file.tabs, projectRoot: "devbox:/srv") == nil)
        #expect(LayoutFile.unresolvedMarkdown(in: file.tabs, projectRoot: "devbox:~/src") == "docs/plan.md")
        #expect(LayoutFile.unresolvedMarkdown(in: file.tabs, projectRoot: "/proj") == nil)
    }

    @Test
    func a_file_written_in_another_form_is_the_same_file() throws {
        let pid = UUID()
        let remote = Pane(projectPath: "devbox:/srv/api", projectID: pid, markdown: "/srv/api/docs/plan.md")
        let local = Pane(projectPath: "/proj", projectID: pid, markdown: "/proj//docs/../docs/plan.md")
        let file = try layout("tabs:\n  - { markdown: ./docs/plan.md }\n")
        let onHost = plan(
            file,
            projectTabs: projectTabs(projectID: pid, root: .pane(remote)),
            projectRoot: "devbox:/srv/api",
            projectID: pid
        )
        #expect(onHost.tabs[0].root.allPanes().map(\.id) == [remote.id])
        let onMac = plan(file, projectTabs: projectTabs(projectID: pid, root: .pane(local)), projectRoot: "/proj", projectID: pid)
        #expect(onMac.tabs[0].root.allPanes().map(\.id) == [local.id])
    }

    @Test
    func only_a_tab_with_a_process_makes_the_apply_ask() throws {
        let pid = UUID()
        let document = Pane(projectPath: "/proj", projectID: pid, markdown: "/proj/plan.md")
        let shell = Pane(projectPath: "/proj", projectID: pid)
        let live = projectTabs(projectID: pid, root: .pane(shell)) + [
            TerminalTab(id: UUID(), splitRoot: .pane(document), focusedPaneID: document.id, customTitle: "notes"),
        ]
        // The tab of the document closes: no process ends.
        let keepShell = try plan(layout("tabs:\n  - {}\n"), projectTabs: live, projectRoot: "/proj", projectID: pid)
        #expect(keepShell.tabsToClose.count == 1)
        #expect(!keepShell.isDestructive)
        // The tab of the shell closes: its process ends.
        let keepDocument = try plan(
            layout("tabs:\n  - { name: notes, markdown: plan.md }\n"),
            projectTabs: live,
            projectRoot: "/proj",
            projectID: pid
        )
        #expect(keepDocument.tabsToClose.count == 1)
        #expect(keepDocument.isDestructive)
    }

    /// An earlier version wrote the joined arguments, and the reading of the
    /// pane is now the line that the user typed.
    @Test
    func a_pane_is_kept_by_the_line_that_an_earlier_version_wrote() {
        let projectID = UUID()
        let pane = Pane(projectPath: "/tmp", projectID: projectID)
        let tab = TerminalTab(id: UUID(), splitRoot: .pane(pane), focusedPaneID: pane.id, customTitle: nil)
        func plan(_ run: String, others: Set<String>) -> LayoutReconciler.Plan {
            LayoutReconciler.plan(
                layout: LayoutFile(tabs: [LayoutTab(name: nil, layout: .pane(LayoutPane(cwd: nil, run: run, shell: nil)))]),
                tabs: [tab],
                projectRoot: "/tmp",
                projectID: projectID,
                liveCommand: { _ in "ll" },
                liveShellName: { _ in "zsh" },
                liveOtherLines: { _ in others },
                liveCwd: { _ in LayoutBuilder.canonicalizeLocal("/tmp") }
            )
        }
        #expect(plan("ls -l", others: ["ls -l"]).panesToDestroy.isEmpty)
        #expect(plan("ls -a", others: ["ls -l"]).panesToDestroy.map(\.id) == [pane.id])
    }

    @Test
    func an_exact_command_takes_its_pane_before_another_line_does() {
        let projectID = UUID()
        let alias = Pane(projectPath: "/tmp", projectID: projectID)
        let plain = Pane(projectPath: "/tmp", projectID: projectID)
        let root = SplitNode.split(SplitBranch(direction: .horizontal, ratio: 0.5, first: .pane(alias), second: .pane(plain)))
        let tab = TerminalTab(id: UUID(), splitRoot: root, focusedPaneID: alias.id, customTitle: nil)
        let leaf = { (run: String) in LayoutNode.pane(LayoutPane(cwd: nil, run: run, shell: nil)) }
        let layout = LayoutNode.split(LayoutBranch(direction: .horizontal, ratio: 0.5, first: leaf("ls -l"), second: leaf("ll")))
        let plan = LayoutReconciler.plan(
            layout: LayoutFile(tabs: [LayoutTab(name: nil, layout: layout)]),
            tabs: [tab],
            projectRoot: "/tmp",
            projectID: projectID,
            liveCommand: { $0.id == alias.id ? "ll" : "ls -l" },
            liveShellName: { _ in "zsh" },
            liveOtherLines: { $0.id == alias.id ? ["ls -l"] : [] },
            liveCwd: { _ in LayoutBuilder.canonicalizeLocal("/tmp") }
        )
        #expect(plan.panesToDestroy.isEmpty)
        #expect(plan.tabs[0].root.allPanes().map(\.id) == [plain.id, alias.id])
    }

    /// A leaf of another folder that declares the typed line does not keep
    /// the pane from the leaf that has its earlier line.
    @Test
    func a_leaf_of_another_folder_does_not_hide_another_line() {
        let projectID = UUID()
        let pane = Pane(projectPath: "/tmp", projectID: projectID)
        let tab = TerminalTab(id: UUID(), splitRoot: .pane(pane), focusedPaneID: pane.id, customTitle: nil)
        let other = LayoutNode.pane(LayoutPane(cwd: "/usr", run: "d", shell: nil))
        let own = LayoutNode.pane(LayoutPane(cwd: "/tmp", run: "npm run dev", shell: nil))
        let layout = LayoutNode.split(LayoutBranch(direction: .horizontal, ratio: 0.5, first: other, second: own))
        let plan = LayoutReconciler.plan(
            layout: LayoutFile(tabs: [LayoutTab(name: nil, layout: layout)]),
            tabs: [tab],
            projectRoot: "/tmp",
            projectID: projectID,
            liveCommand: { _ in "d" },
            liveShellName: { _ in "zsh" },
            liveOtherLines: { _ in ["npm run dev"] },
            liveCwd: { _ in LayoutBuilder.canonicalizeLocal("/tmp") }
        )
        #expect(plan.panesToDestroy.isEmpty)
        #expect(plan.tabs[0].root.allPanes().last?.id == pane.id)
    }
}
