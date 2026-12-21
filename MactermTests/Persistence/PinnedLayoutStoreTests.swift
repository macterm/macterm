import Foundation
@testable import Macterm
import Testing

@MainActor
struct PinnedLayoutStoreTests {
    private func makeStore() -> (store: PinnedLayoutStore, dir: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-pinned-\(UUID().uuidString)", isDirectory: true)
        return (PinnedLayoutStore(directoryURL: dir), dir)
    }

    @Test
    func read_absent_file() {
        let (store, _) = makeStore()
        guard case .absent = store.read() else {
            Issue.record("expected .absent")
            return
        }
    }

    @Test
    func read_empty_file_is_absent_not_remove_everything() throws {
        // An editor's truncate-then-write save can expose a momentarily empty
        // file; reading it as "zero pinned tabs" would unpin the whole set.
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "  \n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case .absent = store.read() else {
            Issue.record("expected .absent for an empty file")
            return
        }
    }

    @Test
    func write_then_read_round_trips_tabs_and_marker() throws {
        let (store, _) = makeStore()
        let tabs = [LayoutTab(
            name: "dev server",
            layout: .split(LayoutBranch(
                direction: .horizontal,
                ratio: 0.6,
                first: .pane(LayoutPane(cwd: "~/dev/api", run: "npm run dev")),
                second: .pane(LayoutPane(cwd: "~/dev/api"))
            ))
        )]

        try store.write(tabs: tabs)

        guard case let .file(readTabs, text) = store.read() else {
            Issue.record("expected .file")
            return
        }
        #expect(readTabs == tabs)
        #expect(text.contains("<pinned>"))
        #expect(text.contains("dev server"))
    }

    @Test
    func read_unparseable_yaml_is_invalid() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "path: <pinned>\ntabs: [ {{".write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case .invalid = store.read() else {
            Issue.record("expected .invalid")
            return
        }
    }

    @Test
    func read_file_without_marker_is_invalid() throws {
        // A foreign file squatting on the name (a project file declaring a
        // real path) must never be treated — or overwritten — as ours.
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "path: ~/dev\ntabs:\n  - run: btop\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case .invalid = store.read() else {
            Issue.record("expected .invalid without the path marker")
            return
        }
    }

    // MARK: - Project-file machinery keeps its hands off

    @Test
    func projectFileStore_listAll_excludes_pinned_yaml() throws {
        let (store, dir) = makeStore()
        try store.write(tabs: [])
        let projectFiles = ProjectFileStore(directoryURL: dir)
        try projectFiles.write(
            ProjectFile(name: "api", path: "/tmp/api", tabs: nil),
            projectName: "api"
        )

        let listed = projectFiles.listAll().map(\.filename)

        #expect(listed == ["api.yaml"])
    }

    @Test
    func project_named_pinned_never_claims_pinned_yaml() throws {
        // Even before pinned.yaml exists: the name is reserved outright, so
        // the collision suffix kicks in.
        let (_, dir) = makeStore()
        let projectFiles = ProjectFileStore(directoryURL: dir)

        let target = try projectFiles.write(
            ProjectFile(name: "Pinned", path: "/tmp/whatever", tabs: nil),
            projectName: "Pinned"
        )

        #expect(target.lastPathComponent == "pinned_2.yaml")
    }

    @Test
    func save_layout_never_realign_deletes_pinned_yaml() throws {
        // A hand-crafted pinned.yaml carrying a path: must not be bound (and
        // realign-deleted) by a project save declaring the same path.
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "path: /tmp/api\ntabs:\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        let projectFiles = ProjectFileStore(directoryURL: dir)

        let target = try projectFiles.write(
            ProjectFile(name: "api", path: "/tmp/api", tabs: nil),
            projectName: "api"
        )

        #expect(target.lastPathComponent == "api.yaml")
        #expect(FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    // MARK: - Declaration capture

    @Test
    func pinnedDeclaration_captures_run_and_absolute_cwd() {
        let (tree, ids) = build(H(pane("a", projectPath: "/tmp/api"), pane("b", projectPath: "/tmp/api/sub")))
        let tab = TerminalTab(id: UUID(), splitRoot: tree, focusedPaneID: ids["a"], customTitle: "dev")

        let declaration = LayoutSerializer.pinnedDeclaration(
            for: tab,
            liveCommand: { $0.id == ids["a"] ? "npm run dev" : nil },
            liveShell: { _ in nil }
        )

        #expect(declaration.name == "dev")
        guard case let .split(branch) = declaration.layout,
              case let .pane(first) = branch.first,
              case let .pane(second) = branch.second
        else {
            Issue.record("expected a split of two leaves")
            return
        }
        #expect(first.cwd == "/tmp/api")
        #expect(first.run == "npm run dev")
        #expect(second.cwd == "/tmp/api/sub")
        #expect(second.run == nil)
    }

    @Test
    func pinnedDeclaration_contracts_home_and_keeps_remote_specs_verbatim() {
        let home = ProjectPath.currentHome
        let (tree, _) = build(H(
            pane("local", projectPath: home + "/dev/api"),
            pane("remote", projectPath: "devbox:~/work")
        ))
        let tab = TerminalTab(id: UUID(), splitRoot: tree, focusedPaneID: nil)

        let declaration = LayoutSerializer.pinnedDeclaration(
            for: tab,
            liveCommand: { _ in nil },
            liveShell: { _ in nil }
        )

        guard case let .split(branch) = declaration.layout,
              case let .pane(local) = branch.first,
              case let .pane(remote) = branch.second
        else {
            Issue.record("expected a split of two leaves")
            return
        }
        #expect(local.cwd == "~/dev/api")
        #expect(remote.cwd == "devbox:~/work")
        // Round trip: both resolve back to full self-contained paths under
        // the pinned pseudo-root.
        #expect(LayoutBuilder.resolveCwd(local.cwd, projectRoot: PinnedTabs.pathMarker) == home + "/dev/api")
        #expect(LayoutBuilder.resolveCwd(remote.cwd, projectRoot: PinnedTabs.pathMarker) == "devbox:~/work")
    }

    @Test
    func resolveCwd_self_contained_semantics_are_scoped_to_the_pinned_root() {
        // Under a REAL local root, a colon-bearing cwd is a legal relative
        // directory name — it must join the root, not turn into an ssh host.
        #expect(LayoutBuilder.resolveCwd("build:release", projectRoot: "/tmp/api") == "/tmp/api/build:release")
        // Under the pinned pseudo-root the same shape IS a remote spec.
        #expect(LayoutBuilder.resolveCwd("build:release", projectRoot: PinnedTabs.pathMarker) == "build:release")
        // And the empty pinned cwd falls back to home, not to the marker.
        #expect(LayoutBuilder.resolveCwd(nil, projectRoot: PinnedTabs.pathMarker) == ProjectPath.currentHome)
    }

    // MARK: - Id-less entry matching

    private func record(name: String? = nil, run: String? = nil) -> PinnedTabRecord {
        PinnedTabRecord(
            id: UUID(),
            declaration: LayoutTab(name: name, layout: .pane(LayoutPane(run: run))),
            originProjectID: nil
        )
    }

    @Test
    func matcher_pairs_by_name_across_a_reorder() {
        let a = record(name: "a", run: "one")
        let b = record(name: "b", run: "two")
        let matching = PinnedLayoutMatcher.match(
            entries: [b.declaration, a.declaration],
            records: [a, b]
        )
        #expect(matching.pairs.map { $0.record?.id } == [b.id, a.id])
        #expect(matching.removed.isEmpty)
    }

    @Test
    func matcher_pairs_unnamed_unchanged_entries_by_content() {
        let a = record(run: "one")
        let b = record(run: "two")
        let matching = PinnedLayoutMatcher.match(
            entries: [b.declaration, a.declaration],
            records: [a, b]
        )
        #expect(matching.pairs.map { $0.record?.id } == [b.id, a.id])
    }

    @Test
    func matcher_pairs_an_edited_entry_positionally() {
        let a = record(run: "one")
        var edited = a.declaration
        edited.layout = .pane(LayoutPane(run: "one --port 3000"))
        let matching = PinnedLayoutMatcher.match(entries: [edited], records: [a])
        #expect(matching.pairs.first?.record?.id == a.id)
        #expect(matching.removed.isEmpty)
    }

    @Test
    func matcher_reports_additions_and_removals() {
        let kept = record(name: "kept")
        let gone = record(name: "gone")
        let added = LayoutTab(name: "added", layout: .pane(LayoutPane(run: "new")))
        let matching = PinnedLayoutMatcher.match(
            entries: [kept.declaration, added],
            records: [kept, gone]
        )
        #expect(matching.pairs[0].record?.id == kept.id)
        #expect(matching.pairs[1].record == nil)
        #expect(matching.removed.map(\.id) == [gone.id])
    }

    @Test
    func a_markdown_leaf_never_takes_the_run_of_a_shell() {
        let fresh = LayoutNode.pane(LayoutPane(markdown: "~/plan.md"))
        let old = LayoutNode.pane(LayoutPane(cwd: "/tmp", run: "btop"))
        #expect(fresh.preservingRuns(from: old) == fresh)
        let shell = LayoutNode.pane(LayoutPane(cwd: "/tmp"))
        #expect(shell.preservingRuns(from: .pane(LayoutPane(markdown: "~/plan.md"))) == shell)
    }

    @Test
    func a_pinned_markdown_file_with_no_absolute_path_on_its_host_is_not_valid() throws {
        let (store, dir) = makeStore()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "path: <pinned>\ntabs:\n  - { markdown: devbox:/srv/plan.md }\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case .file = store.read() else {
            Issue.record("expected .file for an absolute path on the host")
            return
        }
        try "path: <pinned>\ntabs:\n  - { markdown: devbox:~/plan.md }\n".write(to: store.fileURL, atomically: true, encoding: .utf8)
        guard case let .invalid(reason) = store.read() else {
            Issue.record("expected .invalid")
            return
        }
        #expect(reason.english.contains("devbox:~/plan.md"))
    }
}
