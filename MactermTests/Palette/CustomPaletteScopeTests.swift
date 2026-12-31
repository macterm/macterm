import Foundation
@testable import Macterm
import Testing

/// A custom palette's screens (`CustomPaletteScope`) over a store of files,
/// with the listing command replaced by canned output.
@MainActor
struct CustomPaletteScopeTests {
    /// A store in a temp directory holding the Kubernetes example and a
    /// broken file, and a context whose `AppState` reads from it.
    private func makeContext(files: [String: String], hotkeys: PaletteHotkeys = .isolated()) throws
        -> (PaletteContext, CustomPaletteStore, URL)
    {
        let base = TestRunFolder.url
            .appendingPathComponent("macterm-palette-tests-\(UUID().uuidString)", isDirectory: true)
        let config = base.appendingPathComponent("config", isDirectory: true)
        // One test extension, `t`: its palettes have the ids `t/<file stem>`.
        let folder = config.appendingPathComponent("extensions/t", isDirectory: true)
        let palettes = folder.appendingPathComponent("palettes", isDirectory: true)
        try FileManager.default.createDirectory(at: palettes, withIntermediateDirectories: true)
        try "name: Test\ndescription: Palettes for the tests\nicon: shippingbox\n"
            .write(to: folder.appendingPathComponent("extension.yaml"), atomically: true, encoding: .utf8)
        for (name, text) in files {
            try text.write(to: palettes.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let state = AppState(
            modelConnection: TestModel.connection(),
            v1TabsStore: V1TabsStore(fileURL: base.appendingPathComponent("workspaces_v3.json")),
            guiStateStore: GUIStateStore(fileURL: base.appendingPathComponent("gui-state.json")),
            projectFiles: ProjectFileStore(
                directoryURL: base.appendingPathComponent("projects", isDirectory: true),
                configDirectoryURL: config
            ),
            paletteHotkeys: hotkeys,
            quickTerminal: QuickTerminalSplitState(),
            legacyPanelVisible: { false }
        )
        let store = TestModel.projectStore(state)
        store.onAdd = { [weak state] in state?.projectAdded($0) }
        let project = try #require(store.add(Project(name: "api", path: "/tmp", sortOrder: 0)))
        state.projectAdded(project)
        state.selectProject(project)
        return (PaletteContext(appState: state, projectStore: store), state.customPalettes, palettes)
    }

    private static let podsJSON = """
    {"items": [
      {"metadata": {"name": "api-1", "namespace": "prod", "labels": {"app": "api"}}, "status": {"phase": "Running"}},
      {"metadata": {"name": "web-1", "namespace": "prod", "labels": {"app": "web"}}, "status": {"phase": "Running"}}
    ]}
    """

    /// A runner that answers from `outputs` by command and records what it
    /// was asked, including the environment. The login shell is always
    /// handed the trampoline, so the command is the one it carries.
    private final class Recorder: @unchecked Sendable {
        // `when:` checks run concurrently.
        private let lock = NSLock()
        private var _calls: [(command: String, environment: [String: String], cwd: String?)] = []
        private var _outputs: [String: CustomPaletteCommandResult] = [:]
        var calls: [(command: String, environment: [String: String], cwd: String?)] { lock.withLock { _calls } }
        var outputs: [String: CustomPaletteCommandResult] {
            get { lock.withLock { _outputs } }
            set { lock.withLock { _outputs = newValue } }
        }

        var runner: CustomPaletteCommandRunner {
            { [self] line, environment, cwd in
                #expect(line == CustomPaletteScript.trampoline)
                let command = environment[CustomPaletteScript.commandVariable] ?? ""
                return lock.withLock {
                    _calls.append((command, environment, cwd))
                    return _outputs[command] ?? CustomPaletteCommandResult(stdout: "", stderr: "no canned output for \(command)", status: 1)
                }
            }
        }
    }

    private static let ok = CustomPaletteCommandResult(stdout: "", stderr: "", status: 0)
    private static let down = CustomPaletteCommandResult(stdout: "", stderr: "unreachable", status: 1)

    private func settle() async {
        for _ in 0 ..< 50 {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// A palette kept by a dotfiles manager is a link: saving the file it
    /// points at changes the target's date, never the link's.
    @Test
    func an_edit_through_a_symlinked_file_is_seen() throws {
        let (_, store, dir) = try makeContext(files: [:])
        let target = dir.deletingLastPathComponent().appendingPathComponent("dotfiles-git.yaml")
        try "name: Before\nnodes: { root: { list: ls, action: { copy: . } } }".write(to: target, atomically: false, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("git.yaml"), withDestinationURL: target)
        store.reload()
        #expect(store.palette(id: "t/git")?.name == "Before")

        try "name: After\nnodes: { root: { list: ls, action: { copy: . } } }".write(to: target, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: target.path)
        store.reloadIfChanged()
        #expect(store.palette(id: "t/git")?.name == "After")
    }

    /// `git.yaml` and `git.yml` would share an id; the second says so
    /// rather than shadowing the first unseen.
    @Test
    func two_files_with_one_name_keep_the_first_and_explain_the_second() throws {
        let palette = "name: Git\nnodes: { root: { list: ls, action: { copy: . } } }"
        let (_, store, _) = try makeContext(files: ["git.yaml": palette, "git.yml": palette])
        #expect(store.entries.map(\.id) == ["t/git", "t/git.yml"])
        #expect(store.palette(id: "t/git")?.name == "Git")
        #expect(store.entry(id: "t/git.yml")?.failure?.errorDescription == "another file is already the palette git. Rename one")
    }

    @Test
    func the_store_reads_every_file_and_keeps_a_broken_one_with_its_error() throws {
        let hotkeys = PaletteHotkeys.isolated()
        let (_, store, dir) = try makeContext(
            files: [
                "kubernetes.yaml": CustomPaletteFileTests.kubernetes,
                "broken.yml": "name: Broken\nnodes: { root: { list: ls } }",
                "notes.txt": "not a palette",
            ],
            hotkeys: hotkeys
        )
        #expect(store.entries.map(\.id) == ["t/broken", "t/kubernetes"], "by file name, yaml and yml alike, nothing else")
        #expect(store.palette(id: "t/kubernetes")?.name == "Kubernetes")
        #expect(store.entry(id: "t/broken")?.failure?.errorDescription == "root: needs enter: or action:")
        #expect(store.entry(id: "t/broken")?.pill.title == "Broken", "a broken file is named as far as its YAML parses")
        #expect(store.rootTarget(id: "t/kubernetes") == CustomPaletteTarget(
            paletteID: "t/kubernetes", node: "menu", exports: [:], pill: PalettePill(title: "Kubernetes", icon: "shippingbox")
        ))
        #expect(store.rootTarget(id: "t/broken")?.node == "root", "a broken file still opens: on its error")
        #expect(store.rootTarget(id: "t/nope") == nil)
        #expect(hotkeys.paletteIDs == ["t/broken", "t/kubernetes"], "the keybind table learns the files")

        // A save is seen on the next reload-if-changed; an untouched folder is left alone.
        try "name: Fixed\nnodes: { root: { list: ls, action: { copy: . } } }"
            .write(to: dir.appendingPathComponent("broken.yml"), atomically: true, encoding: .utf8)
        store.reloadIfChanged()
        #expect(store.palette(id: "t/broken")?.name == "Fixed")
    }

    @Test
    func a_menu_lists_its_items_and_entering_one_names_the_next_frame_after_it() throws {
        let (context, store, _) = try makeContext(files: ["kubernetes.yaml": CustomPaletteFileTests.kubernetes])
        let root = try #require(store.rootTarget(id: "t/kubernetes"))
        let scope = CustomPaletteScope(target: root, runner: Recorder().runner)
        scope.activate(context: context) {}
        #expect(scope.loading == nil, "a menu has nothing to list")

        let items = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        #expect(items.map(\.title) == ["Namespaces", "Pods"])
        #expect(items.map(\.icon) == ["shippingbox", "shippingbox"], "rows wear the extension's glyph by default")
        guard case let .custom(next)? = items[0].opensScope else { Issue.record("Namespaces does not enter a node")
            return
        }
        #expect(next.node == "namespaces")
        #expect(next.pill == PalettePill(title: "Namespaces", icon: "shippingbox"), "the pill is the row that was picked")
        #expect(next.exports.isEmpty)

        let filtered = scope.sections(for: PaletteQuery(raw: "pod"), context: context).flatMap(\.items)
        #expect(filtered.map(\.title) == ["Pods"])
    }

    static let sessions = """
    name: Sessions
    nodes:
      root:
        items:
          - { title: New Session, action: { run: claude }, alt: { title: New Session in a Split, run: claude, in: split } }
          - { title: Copy Hello, action: { copy: hello }, alt: { open: "https://example.com" } }
        list: printf '%s\\n' one two
        export: { SESSION: . }
        action: { run: claude --resume "$SESSION" }
        alt: { run: claude --resume "$SESSION", in: split }
    """

    @Test
    func a_node_with_items_and_a_listing_shows_the_items_first_and_at_once() async throws {
        let (context, _, _) = try makeContext(files: ["sessions.yaml": Self.sessions])
        let recorder = Recorder()
        recorder.outputs["printf '%s\\n' one two"] = CustomPaletteCommandResult(stdout: "one\ntwo\n", stderr: "", status: 0)
        let target = CustomPaletteTarget(
            paletteID: "t/sessions",
            node: "root",
            exports: [:],
            pill: PalettePill(title: "Sessions", icon: "x")
        )
        let scope = CustomPaletteScope(target: target, runner: recorder.runner)
        scope.activate(context: context) {}
        #expect(scope.loading != nil, "the listing runs")
        #expect(
            scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items).map(\.title) == ["New Session", "Copy Hello"],
            "the written rows don't wait for the listing"
        )
        await settle()
        let items = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        #expect(items.map(\.title) == ["New Session", "Copy Hello", "one", "two"])
        #expect(
            items.map(\.alt?.title) == ["New Session in a Split", "Open", "Run in a Split", "Run in a Split"],
            "an alt without a title is named after what it does"
        )
    }

    @Test
    func a_listing_runs_its_command_once_with_the_exports_in_the_environment_and_filters_the_cached_rows() async throws {
        let (context, _, _) = try makeContext(files: ["kubernetes.yaml": CustomPaletteFileTests.kubernetes])
        let recorder = Recorder()
        let command = "if [ -n \"$NAMESPACE\" ]; then set -- -n \"$NAMESPACE\"; else set -- -A; fi; kubectl get pods \"$@\" -o json"
        recorder.outputs[command] = CustomPaletteCommandResult(stdout: Self.podsJSON, stderr: "", status: 0)
        let target = CustomPaletteTarget(
            paletteID: "t/kubernetes", node: "pods", exports: ["NAMESPACE": "prod"],
            pill: PalettePill(title: "Pods", icon: "shippingbox")
        )
        let scope = CustomPaletteScope(target: target, runner: recorder.runner)
        var redraws = 0
        scope.activate(context: context) { redraws += 1 }
        #expect(scope.loading?.message == "Listing Pods…")
        #expect(scope.sections(for: PaletteQuery(raw: ""), context: context).isEmpty)

        await settle()
        #expect(scope.loading == nil)
        #expect(scope.failure == nil)
        #expect(redraws == 2)
        #expect(recorder.calls.count == 1)
        #expect(recorder.calls[0].command == command)
        #expect(recorder.calls[0].environment["NAMESPACE"] == "prod")
        #expect(recorder.calls[0].environment[CustomPaletteEnvironment.projectNameKey] == "api")
        #expect(recorder.calls[0].environment[CustomPaletteEnvironment.projectDirectoryKey] == "/tmp")
        #expect(recorder.calls[0].cwd == "/tmp")

        let all = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        #expect(all.map(\.title) == ["api-1", "web-1"])
        #expect(all.map(\.subtitle) == ["Running", "Running"])
        #expect(all[0].opensScope == nil, "pods act; they don't enter")
        let byApp = scope.sections(for: PaletteQuery(raw: "web"), context: context).flatMap(\.items)
        #expect(byApp.map(\.title) == ["web-1"], "match: fields are searched, nothing is listed again")
        #expect(recorder.calls.count == 1)

        // Told again when its frame returns to the top: nothing restarts.
        scope.activate(context: context) { redraws += 1 }
        #expect(recorder.calls.count == 1)
    }

    @Test
    func a_listing_row_shows_its_detail_and_state() async throws {
        let yaml = "name: Pods\nnodes: { root: { list: pods, title: .n, detail: .age, state: .s, action: { copy: . } } }\n"
        let (context, _, _) = try makeContext(files: ["pods.yaml": yaml])
        let recorder = Recorder()
        recorder.outputs["pods"] = CustomPaletteCommandResult(
            stdout: #"[{"n": "api", "age": "2h", "s": "ok"}, {"n": "web", "s": "unknown"}]"#, stderr: "", status: 0
        )
        let pill = PalettePill(title: "Pods", icon: "shippingbox")
        let scope = CustomPaletteScope(
            target: CustomPaletteTarget(paletteID: "t/pods", node: "root", exports: [:], pill: pill),
            runner: recorder.runner
        )
        scope.activate(context: context) {}
        await settle()
        let rows = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        #expect(rows.map(\.detail) == ["2h", nil])
        #expect(rows.map(\.state) == [.ok, nil])
        let searched = scope.sections(for: PaletteQuery(raw: "api"), context: context).flatMap(\.items)
        #expect(searched.first?.detail == "2h" && searched.first?.state == .ok, "a scored copy keeps them")
    }

    /// A pull request row picks its image by its data: the listing's
    /// `icon:` is a path into each row, and the row holds the file's path.
    @Test
    func a_node_an_item_and_each_listing_row_can_show_an_icon_file_of_the_extension() async throws {
        let yaml = """
        name: Pulls
        nodes:
          root:
            icon: icons/repo.png
            items:
              - { title: Repo, action: { copy: x } }
              - { title: Gone, icon: icons/gone.png, action: { copy: x } }
              - { title: Pulls, enter: pulls }
              - { title: Gone Pulls, icon: icons/gone.png, enter: pulls }
              - { title: Linked, icon: icons/linked.png, action: { copy: x } }
          pulls:
            icon: .icon
            list: pulls
            title: .t
            action: { copy: . }
        """
        let (context, store, dir) = try makeContext(files: ["pulls.yaml": yaml])
        let icons = dir.deletingLastPathComponent().appendingPathComponent("icons", isDirectory: true)
        try FileManager.default.createDirectory(at: icons, withIntermediateDirectories: true)
        let repo = PaletteRegistryTests.png(side: MactermExtension.iconPixelSize)
        // Two images with different bytes, so that the test sees which one a row has.
        let open = PaletteRegistryTests.png(side: MactermExtension.iconPixelSize) + Data([0])
        let merged = PaletteRegistryTests.png(side: MactermExtension.iconPixelSize) + Data([1])
        try repo.write(to: icons.appendingPathComponent("repo.png"))
        try open.write(to: icons.appendingPathComponent("open.png"))
        try merged.write(to: icons.appendingPathComponent("merged.png"))
        try PaletteRegistryTests.png(side: 64).write(to: icons.appendingPathComponent("small.png"))
        store.reload()

        let entry = try #require(store.entry(id: "t/pulls"))
        #expect(entry.palette != nil, "a missing icon file never stops the palette")
        #expect(entry.iconProblems == [
            "root item 2 (Gone): icon: no file icons/gone.png",
            "root item 4 (Gone Pulls): icon: no file icons/gone.png",
            "root item 5 (Linked): icon: no file icons/linked.png",
        ])
        #expect(store.installedExtension(id: "t")?.problem == "palettes/pulls.yaml: root item 2 (Gone): icon: no file icons/gone.png")

        // A new icon file is seen on the next open, as an edit to a palette
        // is. A dotfiles manager keeps it as a link.
        let target = dir.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("linked.png")
        let linked = PaletteRegistryTests.png(side: MactermExtension.iconPixelSize) + Data([2])
        try linked.write(to: target)
        try FileManager.default.createSymbolicLink(at: icons.appendingPathComponent("linked.png"), withDestinationURL: target)
        store.reloadIfChanged()
        #expect(try #require(store.entry(id: "t/pulls")).iconProblems.count == 2)

        let root = try #require(store.rootTarget(id: "t/pulls"))
        let menu = CustomPaletteScope(target: root, runner: Recorder().runner)
        menu.activate(context: context) {}
        let items = menu.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        #expect(
            items.map(\.icon) == [.image(repo), nil, .image(repo), nil, .image(linked)],
            "an item without its own icon takes the node's, and a missing file draws no icon, not the pill's"
        )
        guard case let .custom(next)? = items[3].opensScope else { Issue.record("Gone Pulls does not enter a node")
            return
        }
        #expect(next.pill.icon == nil, "the pill of a missing file has no icon too")
        guard case let .custom(pullsTarget)? = items[2].opensScope else { Issue.record("Pulls does not enter a node")
            return
        }
        #expect(pullsTarget.pill.icon == .image(repo), "a listing's path into each row is no icon of its pill")

        let recorder = Recorder()
        recorder.outputs["pulls"] = CustomPaletteCommandResult(
            stdout: #"""
            [{"t": "1", "icon": "icons/open.png"}, {"t": "2", "icon": "icons/merged.png"},
             {"t": "3", "icon": "icons/small.png"}, {"t": "4", "icon": "checkmark.circle"}]
            """#,
            stderr: "",
            status: 0
        )
        let pulls = CustomPaletteScope(
            target: CustomPaletteTarget(paletteID: "t/pulls", node: "pulls", exports: [:], pill: root.pill),
            runner: recorder.runner
        )
        pulls.activate(context: context) {}
        await settle()
        let rows = pulls.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        #expect(rows.map(\.icon) == [.image(open), .image(merged), nil, .symbol("checkmark.circle")])
    }

    @Test
    func the_pill_of_an_entered_row_shows_the_rows_icon_before_the_icon_of_the_node() async throws {
        // The GitHub shape: each pull request row draws the icon of its state,
        // and the node that it enters has `safari` for its Open in Browser row.
        let yaml = """
        name: Pulls
        description: x
        root: pulls
        nodes:
          pulls:
            icon: .icon
            list: pulls
            title: .t
            enter: pull
          pull:
            list: printf x
            title: Open in Browser
            icon: safari
            action: { open: . }
        """
        let (context, _, _) = try makeContext(files: ["pulls.yaml": yaml])
        let recorder = Recorder()
        recorder.outputs["pulls"] = CustomPaletteCommandResult(
            stdout: ##"""
            [{"t": "#1 Fix", "icon": "arrow.triangle.merge"}, {"t": "#2 Add"},
             {"t": "#3 Gone", "icon": "icons/gone.png"}]
            """##,
            stderr: "",
            status: 0
        )
        let scope = CustomPaletteScope(
            target: CustomPaletteTarget(paletteID: "t/pulls", node: "pulls", exports: [:], pill: PalettePill(title: "Pulls", icon: "x")),
            runner: recorder.runner
        )
        scope.activate(context: context) {}
        await settle()
        let rows = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        let pills = rows.compactMap { item -> PalettePill? in
            guard case let .custom(next)? = item.opensScope else { return nil }
            return next.pill
        }
        #expect(pills == [
            PalettePill(title: "#1 Fix", icon: "arrow.triangle.merge"),
            PalettePill(title: "#2 Add", icon: "safari"),
            PalettePill(title: "#3 Gone", icon: nil),
        ], "the row's icon, else the node's; a missing icon file gives no icon, not the node's")
    }

    @Test
    func entering_from_a_listing_row_carries_its_exports_down() async throws {
        let (context, _, _) = try makeContext(files: ["kubernetes.yaml": CustomPaletteFileTests.kubernetes])
        let recorder = Recorder()
        recorder.outputs["kubectl get ns -o json"] = CustomPaletteCommandResult(
            stdout: #"{"items": [{"metadata": {"name": "prod"}}, {"metadata": {"name": "staging"}}]}"#, stderr: "", status: 0
        )
        let target = CustomPaletteTarget(
            paletteID: "t/kubernetes",
            node: "namespaces",
            exports: [:],
            pill: PalettePill(title: "Namespaces", icon: "shippingbox")
        )
        let scope = CustomPaletteScope(target: target, runner: recorder.runner)
        scope.activate(context: context) {}
        await settle()
        let rows = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        #expect(rows.map(\.title) == ["prod", "staging"])
        guard case let .custom(next)? = rows[1].opensScope else { Issue.record("a namespace does not enter its menu")
            return
        }
        #expect(next.node == "namespace-menu")
        #expect(next.exports == ["NAMESPACE": "staging"])
        #expect(next.pill.title == "staging")
    }

    @Test
    func a_failing_command_reports_why_and_a_retry_runs_it_again() async throws {
        let (context, _, _) = try makeContext(files: ["kubernetes.yaml": CustomPaletteFileTests.kubernetes])
        let recorder = Recorder()
        recorder.outputs["kubectl get ns -o json"] = CustomPaletteCommandResult(
            stdout: "", stderr: "error: You must be logged in to the server (Unauthorized)", status: 1
        )
        let target = CustomPaletteTarget(
            paletteID: "t/kubernetes",
            node: "namespaces",
            exports: [:],
            pill: PalettePill(title: "Namespaces", icon: "shippingbox")
        )
        let scope = CustomPaletteScope(target: target, runner: recorder.runner)
        scope.activate(context: context) {}
        await settle()
        #expect(scope.failure == PaletteFailure(
            title: "Cannot list Namespaces",
            detail: "error: You must be logged in to the server (Unauthorized)"
        ))
        #expect(scope.sections(for: PaletteQuery(raw: ""), context: context).isEmpty)
        #expect(recorder.calls.count == 1, "nothing is required, so nothing is probed")

        // Activation after a failure does not retry on its own; ⌘R does.
        scope.activate(context: context) {}
        #expect(recorder.calls.count == 1)
        recorder.outputs["kubectl get ns -o json"] = CustomPaletteCommandResult(stdout: "not json at all", stderr: "", status: 0)
        scope.retry()
        #expect(scope.failure == nil)
        #expect(scope.loading != nil)
        await settle()
        #expect(recorder.calls.count == 2)
        #expect(scope.failure?.title == "Cannot read Namespaces")
        #expect(scope.failure?.detail == "rows: .items names a path, but the output is not JSON")
    }

    @Test
    func a_failing_listing_names_the_required_programs_that_are_missing() async throws {
        let (context, _, _) = try makeContext(files: ["pods.yaml": """
        name: Pods
        requires: [kubectl, jq]
        nodes: { root: { list: kubectl get pods -o json | jq .items, action: { copy: . } } }
        """])
        let recorder = Recorder()
        recorder.outputs["kubectl get pods -o json | jq .items"] = CustomPaletteCommandResult(
            stdout: "", stderr: "bash: kubectl: command not found", status: 127
        )
        recorder.outputs[CustomPaletteRequirements.probe] = CustomPaletteCommandResult(stdout: "kubectl\n", stderr: "", status: 0)
        let scope = CustomPaletteScope(
            target: CustomPaletteTarget(
                paletteID: "t/pods",
                node: "root",
                exports: [:],
                pill: PalettePill(title: "Pods", icon: "x")
            ),
            runner: recorder.runner
        )
        scope.activate(context: context) {}
        await settle()
        #expect(scope.failure == PaletteFailure(
            title: "Cannot list Pods",
            detail: "This palette needs kubectl, which is not on your PATH."
        ))
        #expect(recorder.calls.map(\.command) == ["kubectl get pods -o json | jq .items", CustomPaletteRequirements.probe])
        #expect(recorder.calls[1].environment[CustomPaletteRequirements.variable] == "kubectl jq")
        #expect(recorder.calls[1].environment[CustomPaletteEnvironment.projectDirectoryKey] == "/tmp", "probed on the listing's PATH")

        // Everything there: the listing's own error stands.
        recorder.outputs[CustomPaletteRequirements.probe] = CustomPaletteCommandResult(stdout: "", stderr: "", status: 0)
        scope.retry()
        await settle()
        #expect(scope.failure?.detail == "bash: kubectl: command not found")
    }

    @Test
    func entering_a_broken_palette_shows_its_error_and_a_retry_rereads_the_file() throws {
        let (context, store, dir) = try makeContext(files: ["broken.yml": "name: Broken\nnodes: { root: { list: ls } }"])
        let target = try #require(store.rootTarget(id: "t/broken"))
        let scope = CustomPaletteScope(target: target, runner: Recorder().runner)
        var redraws = 0
        scope.activate(context: context) { redraws += 1 }
        #expect(scope.failure == PaletteFailure(title: "Cannot read broken.yml", detail: "root: needs enter: or action:"))
        #expect(scope.loading == nil)
        #expect(scope.sections(for: PaletteQuery(raw: ""), context: context).isEmpty)

        try "name: Broken\nnodes: { root: { items: [{ title: Fixed, action: { copy: x } }] } }"
            .write(to: dir.appendingPathComponent("broken.yml"), atomically: true, encoding: .utf8)
        scope.retry()
        #expect(scope.failure == nil, "⌘R reads the file again")
        #expect(redraws == 1)
        #expect(scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items).map(\.title) == ["Fixed"])
    }

    @Test
    func the_rows_of_a_result_name_each_kind_of_failure() throws {
        let listing = try #require(CustomPaletteFileTests.palette(CustomPaletteFileTests.kubernetes).nodes["pods"]?.listing)
        #expect(CustomPaletteScope.rows(from: .init(stdout: "", stderr: "", status: 127), listing: listing, title: "Pods")
            == .failure(PaletteFailure(title: "Cannot list Pods", detail: "The command exited with status 127.")))
        #expect(CustomPaletteScope.rows(from: .init(stdout: "{\"items\": 3}", stderr: "", status: 0), listing: listing, title: "Pods")
            == .failure(PaletteFailure(title: "Cannot read Pods", detail: "rows: .items is not an array")))
        #expect(
            CustomPaletteScope.rows(from: .init(stdout: Self.podsJSON, stderr: "warning", status: 0), listing: listing, title: "Pods")
                .map(\.count) == .success(2),
            "stderr beside good output is not a failure"
        )
    }

    @Test
    func a_run_action_hands_a_local_pane_its_command_in_the_environment_never_typed() throws {
        let (context, _, _) = try makeContext(files: [:])
        let state = context.appState
        let project = try #require(context.projectStore.projects.first)
        CustomPaletteActions.perform(
            .run(command: "\n  kubectl logs -f \"$POD\"", in: .tab),
            operand: nil,
            exports: ["POD": "api-1"],
            appState: state,
            projects: context.projectStore.projects
        )
        let pane = try #require(state.focusedPane(for: project.id))
        #expect(pane.start == .wrapped("\n  kubectl logs -f \"$POD\""), "nothing is typed at the prompt")
        #expect(pane.env?[CustomPaletteScript.commandVariable] == nil, "the launch adds it, not the pane")
        let launch = PaneStartCommand.launch(pane.start, remote: false, cli: "/App/bin/macterm", shell: "/bin/zsh")
        #expect(launch.input == nil)
        #expect(launch.environment[CustomPaletteScript.commandVariable] == "kubectl logs -f \"$POD\"")
        #expect(pane.env?["POD"] == "api-1")
        #expect(pane.env?[CustomPaletteEnvironment.projectDirectoryKey] == "/tmp")
    }

    /// A card runs its command while the window shows the project screen: the
    /// window then shows the pane of the command, also for a split, which
    /// shows no tab by itself (UI review 1403). A second click makes one more
    /// split of the same tab, as a second pick in the palette does.
    @Test(arguments: [
        CustomPaletteAction.run(command: "git status", in: .split),
        .run(command: "git status", in: .tab),
        .run(command: nil, in: .split, cwd: "."),
    ])
    func a_command_on_the_project_screen_shows_its_pane(action: CustomPaletteAction) throws {
        let (context, _, _) = try makeContext(files: [:])
        let state = context.appState
        let project = try #require(context.projectStore.projects.first)
        let window = WindowState(activeProjectID: project.id)
        state.registerWindow(window)
        state.noteKeyWindow(window)
        let panes = try #require(state.selectedTab(for: project.id, in: window)).splitRoot.allPanes().count
        let tabs = state.model.tabs(of: project.id).count
        guard case let .run(command, place, _) = action else { return }
        var seen = Set(state.model.tabs(of: project.id).flatMap { $0.splitRoot.allPanes().map(\.id) })
        for click in 1 ... 2 {
            state.showProjectScreen(project, in: window)
            #expect(state.selectedTab(for: project.id, in: window) == nil)
            CustomPaletteActions.perform(
                action, operand: "/tmp", exports: [:], appState: state, projects: context.projectStore.projects
            )
            #expect(!window.showsProjectScreen)
            let shown = try #require(state.selectedTab(for: project.id, in: window))
            let pane = try #require(shown.focusedPane)
            #expect(seen.insert(pane.id).inserted, "the pane of this click has the focus")
            #expect(pane.start == command.map(PaneStartCommand.wrapped))
            #expect(shown.splitRoot.allPanes().count == (place == .split ? panes + click : 1))
            #expect(state.model.tabs(of: project.id).count == (place == .split ? tabs : tabs + click))
        }
    }

    /// An extension's rows and exports are of this Mac, so a `run:` in a
    /// remote project opens no pane on the host.
    @Test(arguments: [CustomPaletteRunTarget.tab, .split])
    func a_run_action_in_a_remote_project_refuses_with_a_toast(place: CustomPaletteRunTarget) throws {
        let (context, _, _) = try makeContext(files: [:])
        let state = context.appState
        let remote = Project(name: "box", path: "me@box:/srv", sortOrder: 1)
        context.projectStore.add(remote)
        state.selectProject(remote)
        let panes = state.liveTabs[remote.id]?.tabs.flatMap { $0.splitRoot.allPanes() }.count
        #expect(state.activeToast == nil)
        CustomPaletteActions.perform(
            .run(command: "ssh \"$TARGET\"", in: place),
            operand: nil,
            exports: ["TARGET": "laptop", MactermExtension.directoryVariable: "/Users/me/ext"],
            appState: state,
            projects: context.projectStore.projects
        )
        #expect(state.liveTabs[remote.id]?.tabs.flatMap { $0.splitRoot.allPanes() }.count == panes)
        #expect(state.activeToast?.title == "A remote project cannot run an extension's command")
    }

    /// A pinned tab belongs to no project: the command splits beside it,
    /// untyped, in the pinned tabs' home — never a tab, which would be
    /// pinned itself.
    @Test
    func a_run_action_with_a_pinned_tab_active_splits_beside_it() throws {
        let (context, _, _) = try makeContext(files: [:])
        let state = context.appState
        let pinnedID = try #require(state.ensurePinnedProject())
        _ = try #require(state.createTab(projectID: pinnedID, projectPath: PinnedTabs.fallbackRoot))
        // Pinned with no tab is not a selection (issue 1362).
        state.selectPinnedProject()
        let before = state.liveTabs[pinnedID]?.tabs.count
        CustomPaletteActions.perform(
            .run(command: "htop", in: .tab),
            operand: nil,
            exports: ["HOST": "a"],
            appState: state,
            projects: context.projectStore.projects
        )
        #expect(state.liveTabs[pinnedID]?.tabs.count == before, "no new pinned tab")
        let panes = try #require(state.liveTabs[pinnedID]?.activeTab?.splitRoot.allPanes())
        #expect(panes.count == 2)
        let pane = try #require(state.focusedPane(for: pinnedID))
        #expect(pane.start == .wrapped("htop"))
        #expect(pane.env?["HOST"] == "a")
    }

    /// A split beside a remote pinned pane is on the host, so it refuses.
    @Test
    func a_run_action_beside_a_remote_pinned_pane_refuses_with_a_toast() throws {
        let (context, _, _) = try makeContext(files: [:])
        let state = context.appState
        let pinnedID = try #require(state.ensurePinnedProject())
        _ = try #require(state.createTab(projectID: pinnedID, projectPath: "me@box:/srv"))
        state.selectPinnedProject()
        #expect(state.focusedPane(for: pinnedID)?.isRemote == true)
        CustomPaletteActions.perform(
            .run(command: "htop", in: .tab),
            operand: nil,
            exports: [:],
            appState: state,
            projects: context.projectStore.projects
        )
        #expect(state.liveTabs[pinnedID]?.activeTab?.splitRoot.allPanes().count == 1)
        #expect(state.activeToast?.title == "A remote project cannot run an extension's command")
    }

    /// A `cwd:` opens a terminal in its directory: relative to the project,
    /// a plain shell when there is no `run:`, the command in the env when
    /// there is one. A directory that is not there, or a remote project,
    /// opens nothing.
    @Test
    func a_cwd_action_opens_a_terminal_in_its_directory() throws {
        let (context, _, _) = try makeContext(files: [:])
        let state = context.appState
        let project = try #require(context.projectStore.projects.first)
        // A folder of the run under `/tmp`, the folder of the project.
        let name = "\(TestRunFolder.short.lastPathComponent)/macterm-cwd-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: "/tmp/\(name)", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: "/tmp/\(name)") }
        let perform = { (action: CustomPaletteAction, operand: String?) in
            CustomPaletteActions.perform(action, operand: operand, exports: [:], appState: state, projects: context.projectStore.projects)
        }

        perform(.run(command: nil, in: .tab, cwd: ".path"), name)
        let shell = try #require(state.focusedPane(for: project.id))
        #expect(shell.projectPath == "/tmp/\(name)", "relative to the project")
        #expect(shell.start == nil, "no run: is a plain shell")

        perform(.run(command: "make", in: .split, cwd: "/tmp/\(name)/"), "/tmp/\(name)/")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        #expect(tab.splitRoot.allPanes().count == 2, "in: split splits")
        let split = try #require(state.focusedPane(for: project.id))
        #expect(split.id != shell.id)
        #expect(split.start == .wrapped("make"))

        let tabs = state.liveTabs[project.id]?.tabs.count
        perform(.run(command: nil, in: .tab, cwd: ".path"), "\(name)/missing")
        #expect(state.liveTabs[project.id]?.tabs.count == tabs)
        #expect(state.activeToast?.title == "No directory at /tmp/\(name)/missing")

        let remote = Project(name: "box", path: "me@box:/srv", sortOrder: 1)
        context.projectStore.add(remote)
        state.selectProject(remote)
        let remoteTabs = state.liveTabs[remote.id]?.tabs.count
        perform(.run(command: nil, in: .tab, cwd: "/tmp"), "/tmp")
        #expect(state.liveTabs[remote.id]?.tabs.count == remoteTabs)
        #expect(state.activeToast?.title == "A remote project cannot open a directory on this Mac")
    }

    /// An `open:` path a listing printed relative to the project (`git
    /// ls-files`) opens there, not under the app's `/`.
    @Test
    func a_relative_open_path_resolves_against_the_project() throws {
        let (context, _, _) = try makeContext(files: [:])
        let projects = context.projectStore.projects
        #expect(CustomPaletteActions.fileURL("src/main.swift", appState: context.appState, projects: projects)
            .path == "/tmp/src/main.swift")
        #expect(CustomPaletteActions.fileURL("/etc/hosts", appState: context.appState, projects: projects).path == "/etc/hosts")
        #expect(CustomPaletteActions.fileURL("~/x", appState: context.appState, projects: projects).path
            == (NSHomeDirectory() as NSString).appendingPathComponent("x"))
    }

    /// An item's `when:` mutes it, with its reason, once the check fails;
    /// items sharing one command run it once; the rest stay as they are.
    @Test
    func a_failing_item_check_mutes_its_items_and_each_command_runs_once() async throws {
        let (context, _, _) = try makeContext(files: ["ops.yaml": """
        name: Ops
        nodes:
          root:
            items:
              - { title: Pods, enter: root, when: &up { run: api-check, unavailable: API down } }
              - { title: Services, enter: root, when: *up }
              - { title: Contexts, enter: root }
              - { title: Logs, action: { copy: x }, when: { run: other-check } }
        """])
        let recorder = Recorder()
        recorder.outputs = ["api-check": Self.down, "other-check": Self.ok]
        let scope = CustomPaletteScope(
            target: CustomPaletteTarget(paletteID: "t/ops", node: "root", exports: [:], pill: PalettePill(title: "Ops", icon: "x")),
            runner: recorder.runner,
            conditionRunner: recorder.runner
        )
        scope.activate(context: context) {}
        let before = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        let usableBefore = before.allSatisfy(\.isEnabled)
        #expect(usableBefore, "usable until a check says otherwise")
        await settle()

        let rows = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items)
        #expect(rows.map(\.title) == ["Pods", "Services", "Contexts", "Logs"])
        #expect(rows.map(\.isEnabled) == [false, false, true, true])
        #expect(rows[0].subtitle == "API down")
        #expect(recorder.calls.map(\.command).sorted() == ["api-check", "other-check"], "one run per command")
        #expect(recorder.calls.first?.cwd == "/tmp", "where a listing would run")

        // Told again when its frame returns to the top: nothing reruns. ⌘R does.
        scope.activate(context: context) {}
        #expect(recorder.calls.count == 2)
        recorder.outputs["api-check"] = Self.ok
        scope.retry()
        await settle()
        let usableAfter = scope.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items).allSatisfy(\.isEnabled)
        #expect(usableAfter)
    }

    /// The palette's own `when:` gates its root: checked first, nothing
    /// shown meanwhile, the reason instead of a listing when it fails — and
    /// only on the root.
    @Test
    func a_palette_whose_check_fails_says_why_instead_of_listing() async throws {
        let (context, _, _) = try makeContext(files: ["k8s.yaml": """
        name: K8s
        when: { run: cluster-check, unavailable: Cluster unreachable }
        root: pods
        nodes:
          pods: { list: list-pods, action: { copy: . } }
          more: { list: list-more, action: { copy: . } }
        """])
        let recorder = Recorder()
        recorder.outputs = [
            "cluster-check": Self.down,
            "list-pods": CustomPaletteCommandResult(stdout: "api\nweb\n", stderr: "", status: 0),
        ]
        let root = CustomPaletteScope(
            target: CustomPaletteTarget(paletteID: "t/k8s", node: "pods", exports: [:], pill: PalettePill(title: "K8s", icon: "x")),
            runner: recorder.runner,
            conditionRunner: recorder.runner
        )
        root.activate(context: context) {}
        #expect(root.loading?.message == "Checking K8s…")
        #expect(root.sections(for: PaletteQuery(raw: ""), context: context).isEmpty)
        await settle()
        #expect(root.failure == PaletteFailure(title: "K8s is not available", detail: "Cluster unreachable"))
        #expect(recorder.calls.map(\.command) == ["cluster-check"], "no listing behind a failed check")

        recorder.outputs["cluster-check"] = Self.ok
        root.retry()
        await settle()
        #expect(root.failure == nil)
        #expect(root.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items).map(\.title) == ["api", "web"])

        // A deeper screen isn't gated again.
        recorder.outputs["list-more"] = CustomPaletteCommandResult(stdout: "x\n", stderr: "", status: 0)
        let deeper = CustomPaletteScope(
            target: CustomPaletteTarget(paletteID: "t/k8s", node: "more", exports: [:], pill: PalettePill(title: "More", icon: "x")),
            runner: recorder.runner,
            conditionRunner: recorder.runner
        )
        let checksSoFar = recorder.calls.count(where: { $0.command == "cluster-check" })
        deeper.activate(context: context) {}
        await settle()
        #expect(recorder.calls.count(where: { $0.command == "cluster-check" }) == checksSoFar)
        #expect(deeper.sections(for: PaletteQuery(raw: ""), context: context).flatMap(\.items).map(\.title) == ["x"])
    }

    /// The root list's palette rows: checked once per open, muted with the
    /// reason when the check fails, and forgotten when the palette closes.
    @Test
    func a_palette_row_is_muted_while_its_check_fails_and_checked_once_per_open() async throws {
        let (context, store, _) = try makeContext(files: ["k8s.yaml": """
        name: K8s
        description: Cluster screens
        when: { run: cluster-check, unavailable: Cluster unreachable }
        nodes: { root: { list: ls, action: { copy: . } } }
        """])
        let recorder = Recorder()
        recorder.outputs = ["cluster-check": Self.down]
        let availability = CustomPaletteAvailability(runner: recorder.runner)
        let palettes = store.entries.compactMap(\.palette)
        availability.check(palettes, context: context)
        availability.check(palettes, context: context)
        await settle()
        #expect(availability.unavailable == ["t/k8s": "Cluster unreachable"])
        #expect(recorder.calls.count == 1, "once per open")

        let row = { (unavailable: [String: String]) in
            CommandSource(unavailablePalettes: unavailable).emptyItems(context: context)?.first { $0.title == "K8s" }
        }
        #expect(row(availability.unavailable)?.isEnabled == false)
        #expect(row(availability.unavailable)?.subtitle == "Cluster unreachable")
        #expect(row(availability.unavailable)?.opensScope == nil, "nowhere to go: no chevron")
        #expect(row(availability.unavailable)?.icon == "shippingbox", "its glyph, kept")
        #expect(row([:])?.opensScope != nil)
        #expect(row([:])?.isEnabled == true)
        #expect(row([:])?.subtitle == "Cluster screens")

        availability.reset()
        #expect(availability.unavailable.isEmpty)
        recorder.outputs["cluster-check"] = Self.ok
        availability.check(palettes, context: context)
        await settle()
        #expect(recorder.calls.count == 2, "checked again on the next open")
        #expect(availability.unavailable.isEmpty)
    }

    @Test
    func every_palette_shows_the_icon_of_its_extension_and_ignores_its_own() throws {
        let (_, store, palettes) = try makeContext(files: [
            "own.yaml": "name: Own\nicon: star\nnodes: { root: { list: ls, action: { copy: . } } }",
            "broken.yml": "name: Broken\nicon: star\nnodes: { root: { list: ls } }",
        ])
        #expect(store.palette(id: "t/own") != nil, "a file that sets icon: still reads")
        #expect(store.entries.map(\.pill.icon) == ["shippingbox", "shippingbox"])

        // An extension with no icon gives its palettes the default.
        try "name: Test\ndescription: Palettes for the tests\n"
            .write(to: palettes.deletingLastPathComponent().appendingPathComponent("extension.yaml"), atomically: true, encoding: .utf8)
        store.reload()
        #expect(store.entries.map(\.pill.icon) == [.symbol(MactermExtension.defaultIcon), .symbol(MactermExtension.defaultIcon)])
    }

    @Test
    func a_palette_icon_that_is_not_an_sf_symbol_is_the_problem_of_its_extension() throws {
        let (_, store, _) = try makeContext(files: [
            "own.yaml": "name: Own\nnodes: { root: { items: [{ title: One, icon: pluss, action: { copy: x } }] } }",
        ])
        #expect(store.palette(id: "t/own") != nil, "an icon does not stop the palette")
        #expect(store.extensions.first?.problem == "palettes/own.yaml: root item 1 (One): icon: pluss is not an SF Symbol on this Mac")
    }

    @Test
    func the_root_lists_extensions_under_palettes_and_broken_files_muted() throws {
        let (context, store, _) = try makeContext(files: [
            "kubernetes.yaml": CustomPaletteFileTests.kubernetes,
            "broken.yml": "name: Broken\nnodes: { root: { list: ls } }",
        ])
        let rows = { CommandSource().emptyItems(context: context) ?? [] }
        let palettes = rows().filter { $0.category == AppCommand.Category.palettes.title }
        #expect(
            palettes.map(\.title) == ["Password Manager", "Files", "Broken", "Kubernetes"],
            "custom palettes follow the built-in screens"
        )
        let kubernetes = try #require(palettes.first { $0.title == "Kubernetes" })
        #expect(try kubernetes.opensScope == .custom(#require(store.rootTarget(id: "t/kubernetes"))))
        #expect(kubernetes.icon == "shippingbox")
        #expect(kubernetes.subtitle == "Namespaces, pods and their logs", "a palette's description is its row's second line")
        let broken = try #require(palettes.first { $0.title == "Broken" })
        #expect(broken.isEnabled, "a broken file's row reads like any other")
        #expect(broken.warning == "root: needs enter: or action:")
        #expect(try broken.opensScope == .custom(#require(store.rootTarget(id: "t/broken"))))
        #expect(kubernetes.warning == nil)
    }

    // MARK: - query: true (issue 0901)

    /// A runner for the runs of a `query: true` listing: it answers each
    /// text (`MACTERM_QUERY`) from `answers`, and holds a text in `held`
    /// until the test lets it go, whether or not its task was cancelled.
    private final class QueryRunner: @unchecked Sendable {
        private let lock = NSLock()
        private var _texts: [String?] = []
        private var _held: Set<String> = []
        let answers: [String: CustomPaletteCommandResult]

        init(answers: [String: CustomPaletteCommandResult], held: Set<String> = []) {
            self.answers = answers
            _held = held
        }

        /// The text of each run, in order; nil for a run with no variable.
        var texts: [String?] { lock.withLock { _texts } }
        func release(_ text: String) {
            _ = lock.withLock { _held.remove(text) }
        }

        var runner: CustomPaletteCommandRunner {
            { [self] _, environment, _ in
                let text = environment[CustomPaletteEnvironment.queryKey]
                lock.withLock { _texts.append(text) }
                // Held past a cancel, as a command that ends late: a sleep
                // that a cancel does not cut short.
                while lock.withLock({ _held.contains(text ?? "") }) {
                    await withCheckedContinuation { done in
                        DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { done.resume() }
                    }
                }
                return answers[text ?? ""] ?? CustomPaletteCommandResult(stdout: "", stderr: "no answer", status: 1)
            }
        }
    }

    private static func rows(_ titles: String...) -> CustomPaletteCommandResult {
        CustomPaletteCommandResult(stdout: titles.joined(separator: "\n"), stderr: "", status: 0)
    }

    /// Polls `condition` until it holds, for at most 5 s.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0 ..< 500 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private func titles(_ scope: CustomPaletteScope, _ query: String, _ context: PaletteContext) -> [String] {
        scope.sections(for: PaletteQuery(raw: query), context: context).flatMap(\.items).map(\.title)
    }

    private func queryScope(
        _ runner: QueryRunner, query: Bool = true
    ) throws -> (CustomPaletteScope, PaletteContext) {
        let yaml = "name: Things\nnodes: { root: { list: things, query: \(query), action: { copy: . } } }\n"
        let (context, _, _) = try makeContext(files: ["things.yaml": yaml])
        let scope = CustomPaletteScope(
            target: CustomPaletteTarget(paletteID: "t/things", node: "root", exports: [:], pill: PalettePill(title: "Things", icon: nil)),
            runner: runner.runner
        )
        scope.activate(context: context) {}
        return (scope, context)
    }

    /// The GitHub extension's issue list, from the file in the repository:
    /// a typed number, with or without `#`, a part of a number and words of
    /// a title find a loaded row at once, before any run for the text
    /// (Ethan, issue 0897).
    @Test(arguments: ["1122", "#1122", "112", "pill", "round pill", "#1122 pill", "ethan"])
    func the_github_issue_list_finds_a_loaded_issue_by_number_or_title(query: String) async throws {
        let runner = QueryRunner(answers: ["": Self.githubRows])
        let (scope, context) = try githubIssues(runner)
        await waitUntil { scope.loading == nil }
        #expect(scope.failure == nil, "\(String(describing: scope.failure))")
        #expect(titles(scope, "", context).count == 3)
        let found = titles(scope, query, context)
        #expect(found.first == "#1122 Make a collapsed pill round", "\(query): \(found)")
    }

    /// An issue that the first run did not list is found by the run for the
    /// typed text, which GitHub's search answers (issue 0901). Meanwhile the
    /// screen says that it searches, not that nothing matches.
    @Test
    func the_github_issue_list_finds_an_older_issue_through_a_run_for_the_text() async throws {
        let older = Self.rows(##"{"number": 419, "url": "u4", "title": "#419 Processes launched from Macterm", "detail": "dc · Closed"}"##)
        let runner = QueryRunner(answers: ["": Self.githubRows, "#419": older])
        let (scope, context) = try githubIssues(runner)
        await waitUntil { scope.loading == nil }
        #expect(runner.texts == [""], "the first run has an empty MACTERM_QUERY")
        #expect(titles(scope, "#419", context).isEmpty)
        #expect(scope.loading != nil && scope.failure == nil, "no row and a run on its way: Searching, not No Matches")
        await waitUntil { !titles(scope, "#419", context).isEmpty }
        #expect(titles(scope, "#419", context) == ["#419 Processes launched from Macterm"])
        #expect(runner.texts == ["", "#419"])
        #expect(scope.loading == nil)
    }

    /// GitHub's search does not read an author as text, so its run finds
    /// other items. The loaded issue of that author stays first.
    @Test
    func a_loaded_issue_stays_when_the_run_for_the_text_finds_others() async throws {
        let other = Self.rows(##"{"number": 12, "url": "u5", "title": "#12 Mentions someone", "detail": "x · Closed"}"##)
        let runner = QueryRunner(answers: ["": Self.githubRows, "ethan": other])
        let (scope, context) = try githubIssues(runner)
        await waitUntil { scope.loading == nil }
        _ = titles(scope, "ethan", context)
        await waitUntil { titles(scope, "ethan", context).count == 2 }
        #expect(titles(scope, "ethan", context) == ["#1122 Make a collapsed pill round", "#12 Mentions someone"])
    }

    /// The issues list of the GitHub extension, from the file in the
    /// repository, with the rows of `runner`. The `when:` check runs outside
    /// the scope's runner; these tests are about the search.
    private func githubIssues(_ runner: QueryRunner) throws -> (CustomPaletteScope, PaletteContext) {
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("extensions/github/palettes/issues.yaml")
        let text = try String(contentsOf: file, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.hasPrefix("when:") }
            .joined(separator: "\n")
        let (context, _, _) = try makeContext(files: ["issues.yaml": text])
        let scope = CustomPaletteScope(
            target: CustomPaletteTarget(
                paletteID: "t/issues", node: "issues", exports: [:],
                pill: PalettePill(title: "GitHub Issues", icon: "shippingbox")
            ),
            runner: runner.runner
        )
        scope.activate(context: context) {}
        return (scope, context)
    }

    private static let githubRows = rows(
        ##"{"number": 1122, "url": "u1", "title": "#1122 Make a collapsed pill round", "detail": "ethan · Open"}"##,
        ##"{"number": 1093, "url": "u2", "title": "#1093 Read the ssh config", "detail": "someone · Closed"}"##,
        ##"{"number": 7, "url": "u3", "title": "#7 First issue", "detail": "other · Closed"}"##
    )

    /// The rows of a run for the text join the first rows: the search reads
    /// them all, a row that both runs give shows once, and the run's rows
    /// that the search does not match follow in the command's order. An
    /// empty field shows the first rows again with no new run.
    @Test
    func a_run_for_the_text_adds_its_rows_and_an_empty_field_shows_the_first_rows() async throws {
        let runner = QueryRunner(answers: [
            "": Self.rows("alpha", "beta"),
            "be": Self.rows("zeta", "beta", "gamma", "bell"),
        ])
        let (scope, context) = try queryScope(runner)
        await waitUntil { scope.loading == nil }
        #expect(titles(scope, "be", context) == ["beta"])
        await waitUntil { titles(scope, "be", context).count == 4 }
        let found = titles(scope, "be", context)
        #expect(Set(found.prefix(2)) == ["beta", "bell"], "\(found)")
        #expect(Array(found.suffix(2)) == ["zeta", "gamma"], "the rest in the command's order: \(found)")
        #expect(titles(scope, "", context) == ["alpha", "beta"])
        #expect(runner.texts == ["", "be"])
    }

    /// Back to the text of a finished run while a run for longer text
    /// waits: the waiting run is cancelled, and its rows never show.
    @Test
    func going_back_to_earlier_text_cancels_the_run_for_the_longer_text() async throws {
        let runner = QueryRunner(
            answers: ["": Self.rows("base"), "f": Self.rows("fig"), "fo": Self.rows("fox food")],
            held: ["fo"]
        )
        let (scope, context) = try queryScope(runner)
        await waitUntil { scope.loading == nil }
        _ = titles(scope, "f", context)
        await waitUntil { titles(scope, "f", context) == ["fig"] }
        _ = titles(scope, "fo", context)
        await waitUntil { runner.texts.contains("fo") }
        #expect(titles(scope, "f", context) == ["fig"])
        runner.release("fo")
        try await Task.sleep(for: .milliseconds(200))
        #expect(titles(scope, "f", context) == ["fig"], "the rows of fo must not show")
        #expect(runner.texts == ["", "f", "fo"])
    }

    /// ⌘R runs the first listing and the run for the text again.
    @Test
    func a_retry_runs_the_first_listing_and_the_run_for_the_text_again() async throws {
        let runner = QueryRunner(answers: ["": Self.rows("one"), "x": Self.rows("xray")])
        let (scope, context) = try queryScope(runner)
        await waitUntil { scope.loading == nil }
        _ = titles(scope, "x", context)
        await waitUntil { titles(scope, "x", context) == ["xray"] }
        scope.retry()
        await waitUntil { scope.loading == nil }
        _ = titles(scope, "x", context)
        await waitUntil { runner.texts.count == 4 }
        #expect(runner.texts == ["", "x", "", "x"])
    }

    /// A run for older text that ends after newer text came never shows its
    /// rows: until the newer run ends, the screen searches the rows it had.
    @Test
    func a_run_for_older_text_never_shows_its_rows() async throws {
        let runner = QueryRunner(
            answers: ["": Self.rows("base"), "a": Self.rows("a stale row b"), "ab": Self.rows("ab row")],
            held: ["a", "ab"]
        )
        let (scope, context) = try queryScope(runner)
        await waitUntil { scope.loading == nil }
        _ = titles(scope, "a", context)
        await waitUntil { runner.texts.contains("a") }
        #expect(titles(scope, "ab", context).isEmpty)
        await waitUntil { runner.texts.contains("ab") }
        runner.release("a")
        try await Task.sleep(for: .milliseconds(200))
        #expect(titles(scope, "ab", context).isEmpty, "the stale run's row matches ab, and must not show")
        runner.release("ab")
        await waitUntil { !titles(scope, "ab", context).isEmpty }
        #expect(titles(scope, "ab", context) == ["ab row"])
    }

    /// While a run is on its way, the rows on screen stay, with no spinner,
    /// until the run takes longer than `CustomPaletteScope.slowQuery`.
    @Test
    func the_rows_stay_while_a_run_is_on_its_way_and_a_slow_run_spins() async throws {
        let runner = QueryRunner(answers: ["": Self.rows("bread", "butter"), "b": Self.rows("bagel")], held: ["b"])
        let (scope, context) = try queryScope(runner)
        await waitUntil { scope.loading == nil }
        #expect(titles(scope, "b", context) == ["bread", "butter"])
        await waitUntil { runner.texts.contains("b") }
        #expect(titles(scope, "b", context) == ["bread", "butter"])
        #expect(scope.loading == nil, "a run that is not slow shows no spinner over rows")
        await waitUntil { scope.loading != nil }
        #expect(scope.loading != nil, "a slow run shows the spinner")
        #expect(titles(scope, "b", context) == ["bread", "butter"])
        runner.release("b")
        await waitUntil { titles(scope, "b", context) == ["bagel"] }
        #expect(scope.loading == nil)
    }

    /// A failed run for the text is the screen's failure; ⌘R runs it again.
    @Test
    func a_failed_run_for_the_text_is_the_failure_and_a_retry_runs_it_again() async throws {
        let runner = QueryRunner(answers: ["": Self.rows("one")])
        let (scope, context) = try queryScope(runner)
        await waitUntil { scope.loading == nil }
        _ = titles(scope, "q", context)
        await waitUntil { scope.failure != nil }
        #expect(scope.failure?.detail == "no answer")
        #expect(runner.texts == ["", "q"])
        _ = titles(scope, "q", context)
        try await Task.sleep(for: .milliseconds(400))
        #expect(runner.texts == ["", "q"], "the same text does not run again by itself")
        scope.retry()
        #expect(scope.failure == nil)
        _ = titles(scope, "q", context)
        await waitUntil { runner.texts.count == 3 }
        #expect(runner.texts == ["", "q", "q"])
    }

    /// A listing with no `query:` runs once, as before: typing only
    /// searches its rows, and its command gets no MACTERM_QUERY.
    @Test
    func a_listing_without_query_runs_once() async throws {
        let runner = QueryRunner(answers: ["": Self.rows("alpha", "beta")])
        let (scope, context) = try queryScope(runner, query: false)
        await waitUntil { scope.loading == nil }
        #expect(titles(scope, "be", context) == ["beta"])
        try await Task.sleep(for: .milliseconds(500))
        #expect(titles(scope, "be", context) == ["beta"])
        #expect(runner.texts == [nil])
    }
}
