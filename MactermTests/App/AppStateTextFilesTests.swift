import Foundation
@testable import Macterm
import Testing

/// Opening a text file in the user's terminal editor: a ⌘-clicked path in a
/// pane, and a file Finder hands Macterm (`AppState+TextFiles`).
@MainActor
struct AppStateTextFilesTests {
    private func makeAppState(placement: TextFilePlacement) -> AppState {
        let state = TestModel.appState()
        state.textFilePlacement = { placement }
        state.opensTextFileHere = { _ in true }
        return state
    }

    /// A real directory holding `src/main.rs`, since a click only opens a file
    /// that exists.
    private func makeProjectDirectory() throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-textfiles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try Data("fn main() {}\n".utf8).write(to: dir.appendingPathComponent("src/main.rs"))
        return ProjectPath.canonicalLocal(dir.path(percentEncoded: false))
    }

    private func seedProject(_ state: AppState, path: String) -> Project {
        TestModel.project(state, name: "proj", path: path)
    }

    // MARK: - Clicked links

    @Test
    func a_clicked_path_with_a_line_opens_the_editor_in_a_split_beside_the_pane() throws {
        let root = try makeProjectDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: root)
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let clicked = try #require(tab.focusedPane)
        SurfaceRegistry.shared.ensureView(of: clicked).currentPwd = root

        #expect(state.openClickedLink("src/main.rs:12:4", in: clicked, projects: [project]))

        let panes = tab.splitRoot.allPanes()
        #expect(panes.count == 2)
        let editor = try #require(panes.first { $0.id != clicked.id })
        #expect(tab.focusedPaneID == editor.id)
        #expect(editor.start == .script(TextFileEditor.typedCommand))
        #expect(editor.env == [
            TextFileEditor.fileVariable: root + "/src/main.rs",
            TextFileEditor.lineVariable: "12",
        ])
    }

    @Test
    func the_tab_placement_opens_the_editor_in_a_new_tab() throws {
        let root = try makeProjectDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let state = makeAppState(placement: .tab)
        let project = seedProject(state, path: root)
        let projectTabs = try #require(state.liveTabs[project.id])
        let clicked = try #require(projectTabs.activeTab?.focusedPane)
        SurfaceRegistry.shared.ensureView(of: clicked).currentPwd = root

        #expect(state.openClickedLink(root + "/src/main.rs", in: clicked, projects: [project]))

        #expect(projectTabs.tabs.count == 2)
        let editor = try #require(projectTabs.activeTab?.focusedPane)
        #expect(editor.id != clicked.id)
        #expect(editor.env?[TextFileEditor.fileVariable] == root + "/src/main.rs")
        #expect(editor.env?[TextFileEditor.lineVariable] == nil)
    }

    @Test
    func a_click_that_names_no_local_file_is_left_to_the_system_opener() throws {
        let root = try makeProjectDirectory()
        defer { try? FileManager.default.removeItem(atPath: root) }
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: root)
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let clicked = try #require(tab.focusedPane)
        SurfaceRegistry.shared.ensureView(of: clicked).currentPwd = root

        #expect(!state.openClickedLink("https://example.com:8080", in: clicked, projects: [project]))
        #expect(!state.openClickedLink("src/missing.rs:3", in: clicked, projects: [project]))
        // A directory isn't a text file.
        #expect(!state.openClickedLink("src", in: clicked, projects: [project]))
        #expect(tab.splitRoot.allPanes().count == 1)
    }

    @Test
    func a_click_in_a_remote_pane_is_left_to_the_system_opener() throws {
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: "me@host:/srv/app")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let clicked = try #require(tab.focusedPane)

        // The file is on the host; nothing local can open it.
        #expect(!state.openClickedLink("/etc/hosts:1", in: clicked, projects: [project]))
        #expect(tab.splitRoot.allPanes().count == 1)
    }

    @Test
    func a_click_on_a_markdown_path_in_a_remote_pane_shows_the_hosts_file_beside_it() throws {
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: "me@host:/srv/app")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let clicked = try #require(tab.focusedPane)

        #expect(state.openClickedLink("/srv/app/docs/../README.md:3", in: clicked, projects: [project]))
        #expect(tab.splitRoot.allPanes().count == 2)
        let document = try #require(tab.focusedPane)
        #expect(document.markdownFile == "/srv/app/README.md")
        #expect(document.remoteDestination == "me@host")

        // The pane that shows the file gets the focus.
        #expect(state.openClickedLink("/srv/app/README.md", in: clicked, projects: [project]))
        #expect(tab.splitRoot.allPanes().count == 2)
        #expect(tab.focusedPaneID == document.id)
    }

    @Test
    func a_relative_path_in_a_remote_pane_starts_at_the_shells_folder() async throws {
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: "me@host:/srv/app")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let clicked = try #require(tab.focusedPane)
        SurfaceRegistry.shared.ensureView(of: clicked).currentPwd = "/srv/app/docs"
        #expect(state.openClickedLink("../plan.md", in: clicked, projects: [project]))
        #expect(try await MarkdownMediaTests.poll { tab.splitRoot.allPanes().count == 2 })
        #expect(tab.focusedPane?.markdownFile == "/srv/app/plan.md")
    }

    @Test
    func a_host_path_takes_the_first_folder_that_is_known() async {
        func path(_ path: String, reported: String? = nil, process: String? = nil) async -> String? {
            await AppState.hostPath(path, reported: reported, process: { process }, expand: {
                $0.replacingOccurrences(of: "~", with: "/home/me")
            })
        }
        #expect(await path("a.md", reported: "/r", process: "/p") == "/p/a.md")
        #expect(await path("./a.md", reported: "/r") == "/r/a.md")
        #expect(await path("a.md") == nil)
        #expect(await path("~/a.md", process: "/p") == "/home/me/a.md")
        #expect(await AppState.hostPath("~/a.md", reported: nil, process: { nil }, expand: { _ in nil }) == nil)
    }

    @Test
    func the_same_path_on_this_mac_and_on_a_host_is_two_panes() throws {
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: "me@host:/srv/app")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let clicked = try #require(tab.focusedPane)
        let local = try #require(state.openMarkdown("/tmp/a.md", projectID: project.id))
        #expect(state.openClickedLink("/tmp/a.md", in: clicked, projects: [project]))
        let remote = try #require(tab.focusedPane)
        #expect(remote.id != local && remote.remoteDestination == "me@host")
        #expect(state.openMarkdown("/tmp/a.md", projectID: project.id) == local)
    }

    @Test
    func a_local_file_beside_a_remote_pane_stays_on_this_mac() throws {
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: "me@host:/srv/app")
        let id = try #require(state.openMarkdown("/tmp/a.md", projectID: project.id))
        let pane = try #require(state.liveTabs[project.id]?.activeTab?.splitRoot.findPane(id: id))
        #expect(!pane.isRemote)
        #expect(pane.localMarkdownURL?.path == "/tmp/a.md")
    }

    @Test
    func a_host_file_opens_in_the_editor_of_the_host() throws {
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: "me@host:/srv/app")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let clicked = try #require(tab.focusedPane)
        state.openInEditor("/srv/app/a b.md", from: clicked, projects: [project])
        let editor = try #require(tab.focusedPane)
        #expect(editor.id != clicked.id && editor.remoteDestination == "me@host")
        #expect(editor.start == TextFileEditor.typedCommand(hostPath: "/srv/app/a b.md").map(PaneStartCommand.script))
    }

    /// A save in What's New would change the signed app (issue 1324).
    @Test
    func whats_new_does_not_open_in_the_editor() throws {
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: "/tmp")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let id = try #require(state.openMarkdown("/tmp/a.md", projectID: project.id))
        let pane = try #require(tab.splitRoot.findPane(id: id))
        let count = tab.splitRoot.allPanes().count
        state.writer.paneSet(id, markdown: Pane.whatsNewFile)
        #expect(pane.showsWhatsNew)
        try state.openInEditor(#require(pane.markdownURL).path(percentEncoded: false), from: pane, projects: [project])
        #expect(tab.splitRoot.allPanes().count == count)
        // A file of the user opens.
        state.writer.paneSet(id, markdown: "/tmp/a.md")
        state.openInEditor("/tmp/a.md", from: pane, projects: [project])
        #expect(tab.splitRoot.allPanes().count == count + 1)
    }

    @Test
    func the_line_of_the_host_editor_gives_the_path_as_it_is() throws {
        for path in ["/tmp/a b.md", "/tmp/it's.md", "/tmp/$(id)`x`!.md"] {
            let line = try #require(TextFileEditor.typedCommand(hostPath: path))
            for shell in ["/bin/sh", "/bin/zsh", "/bin/bash"] {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: shell)
                process.arguments = ["-c", line]
                process.environment = ["VISUAL": "printf %s", "PATH": "/usr/bin:/bin"]
                let output = Pipe()
                process.standardOutput = output
                try process.run()
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                #expect(String(decoding: data, as: UTF8.self) == TextFileEditorTests.signal("printf") + path)
            }
        }
        #expect(TextFileEditor.typedCommand(hostPath: "/tmp/it's $x.md") == nil)
        #expect(TextFileEditor.typedCommand(hostPath: "/tmp/a\\b.md") == nil)
        #expect(TextFileEditor.typedCommand(hostPath: "/tmp/a\nb.md") == nil)
    }

    // MARK: - Clicked Markdown files (issue 1251)

    /// A project whose folder has a `README.md`, and its one pane.
    private func makeMarkdownClick(_ state: AppState) throws -> (root: String, project: Project, tab: TerminalTab, pane: Pane) {
        let root = try makeProjectDirectory()
        try Data("# Read me\n".utf8).write(to: URL(fileURLWithPath: root + "/README.md"))
        let project = seedProject(state, path: root)
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let pane = try #require(tab.focusedPane)
        SurfaceRegistry.shared.ensureView(of: pane).currentPwd = root
        return (root, project, tab, pane)
    }

    @Test(arguments: ["README.md", "README.md:12"])
    func a_click_on_a_markdown_path_shows_the_file_beside_the_pane(link: String) throws {
        // A new tab for the editor does not change the place of the pane.
        let state = makeAppState(placement: .tab)
        state.previewsMarkdownFiles = { true }
        state.opensTextFileHere = { _ in false }
        var opened: [URL] = []
        state.openWithDefaultApp = { opened.append($0) }
        let (root, project, tab, clicked) = try makeMarkdownClick(state)
        defer { try? FileManager.default.removeItem(atPath: root) }

        #expect(state.openClickedLink(link, in: clicked, projects: [project]))
        #expect(tab.splitRoot.allPanes().count == 2)
        let document = try #require(tab.focusedPane)
        #expect(document.markdownFile == root + "/README.md")

        // The pane that shows the file gets the focus.
        state.focusPane(clicked.id, projectID: project.id)
        #expect(state.openClickedLink(link, in: clicked, projects: [project]))
        #expect(tab.splitRoot.allPanes().count == 2)
        #expect(tab.focusedPaneID == document.id)
        #expect(opened.isEmpty)
    }

    @Test
    func a_click_on_a_markdown_path_opens_as_a_text_file_with_the_setting_off() throws {
        let state = makeAppState(placement: .split)
        state.previewsMarkdownFiles = { false }
        let (root, project, tab, clicked) = try makeMarkdownClick(state)
        defer { try? FileManager.default.removeItem(atPath: root) }

        #expect(state.openClickedLink("README.md:12", in: clicked, projects: [project]))
        let editor = try #require(tab.focusedPane)
        #expect(editor.id != clicked.id && editor.markdownFile == nil)
        #expect(editor.env == [
            TextFileEditor.fileVariable: root + "/README.md",
            TextFileEditor.lineVariable: "12",
        ])
    }

    @Test
    func a_click_on_another_text_file_ignores_the_setting() throws {
        let state = makeAppState(placement: .split)
        state.previewsMarkdownFiles = { true }
        let (root, project, tab, clicked) = try makeMarkdownClick(state)
        defer { try? FileManager.default.removeItem(atPath: root) }

        #expect(state.openClickedLink("src/main.rs", in: clicked, projects: [project]))
        let editor = try #require(tab.focusedPane)
        #expect(editor.markdownFile == nil)
        #expect(editor.env == [TextFileEditor.fileVariable: root + "/src/main.rs"])
    }

    @Test
    func a_clicked_markdown_file_opens_as_a_text_file_when_the_server_refuses_the_pane() throws {
        let state = makeAppState(placement: .split)
        state.previewsMarkdownFiles = { true }
        state.opensTextFileHere = { _ in false }
        var opened: [URL] = []
        state.openWithDefaultApp = { opened.append($0) }
        let (root, project, tab, clicked) = try makeMarkdownClick(state)
        defer { try? FileManager.default.removeItem(atPath: root) }
        // With no connection, each request fails.
        state.modelConnection.close()

        #expect(state.openClickedLink("README.md", in: clicked, projects: [project]))
        #expect(tab.splitRoot.allPanes().count == 1)
        #expect(opened.map(\.path) == [root + "/README.md"])
    }

    @Test
    func a_click_on_a_markdown_path_in_the_quick_terminal_splits_the_panel() throws {
        let state = makeAppState(placement: .split)
        state.previewsMarkdownFiles = { true }
        let (root, project, _, _) = try makeMarkdownClick(state)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let quick = QuickTerminalService.newProject()
        try #require(state.writer.projectCreate(quick))
        let clicked = Pane(projectPath: root, projectID: quick.id)
        let tab = try #require(state.writer.tabCreate(in: quick.id, root: .pane(clicked)))

        #expect(state.openClickedLink(root + "/README.md", in: clicked, projects: [project]))
        #expect(tab.splitRoot.allPanes().count == 2)
        #expect(tab.focusedPane?.markdownFile == root + "/README.md")
    }

    @Test
    func a_click_on_a_markdown_path_in_a_desktop_widget_adds_no_pane() throws {
        let state = makeAppState(placement: .split)
        state.previewsMarkdownFiles = { true }
        state.opensTextFileHere = { _ in false }
        var opened: [URL] = []
        state.openWithDefaultApp = { opened.append($0) }
        let (root, project, _, _) = try makeMarkdownClick(state)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let widget = state.createDesktopWidget()
        let tab = try #require(state.liveTabs[widget.id]?.activeTab)
        let clicked = try #require(tab.focusedPane)

        #expect(state.openClickedLink(root + "/README.md", in: clicked, projects: [project]))
        #expect(tab.splitRoot.allPanes().count == 1)
        #expect(opened.map(\.path) == [root + "/README.md"])
    }

    // MARK: - Files from Finder

    @Test
    func a_file_from_finder_splits_the_projects_focused_pane() throws {
        let state = makeAppState(placement: .split)
        let project = seedProject(state, path: "/proj")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)
        let before = try #require(tab.focusedPaneID)

        let newID = try #require(state.openTextFile("/proj/README.md", line: nil, inProject: project.id, projects: [project]))

        #expect(tab.splitRoot.allPanes().count == 2)
        #expect(newID != before)
        let editor = try #require(tab.splitRoot.findPane(id: newID))
        #expect(editor.env == [TextFileEditor.fileVariable: "/proj/README.md"])
    }

    @Test
    func a_file_from_finder_gets_its_own_tab_under_the_tab_placement() throws {
        let state = makeAppState(placement: .tab)
        let project = seedProject(state, path: "/proj")
        let projectTabs = try #require(state.liveTabs[project.id])

        let newID = try #require(state.openTextFile("/proj/a.go", line: 9, inProject: project.id, projects: [project]))

        #expect(projectTabs.tabs.count == 2)
        #expect(projectTabs.activeTab?.focusedPaneID == newID)
    }

    // MARK: - Open Markdown files in a Markdown pane (issue 1039)

    @Test
    func a_markdown_file_opened_with_macterm_goes_to_the_editor_with_the_setting_off() throws {
        let state = makeAppState(placement: .split)
        state.previewsMarkdownFiles = { false }
        let project = seedProject(state, path: "/proj")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)

        let newID = try #require(state.openFileOpenedWithMacterm("/proj/README.md", inProject: project.id, projects: [project]))

        let pane = try #require(tab.splitRoot.findPane(id: newID))
        #expect(pane.markdownFile == nil)
        #expect(pane.env == [TextFileEditor.fileVariable: "/proj/README.md"])
    }

    @Test
    func a_markdown_file_opened_with_macterm_shows_in_a_markdown_pane_with_the_setting_on() throws {
        let state = makeAppState(placement: .split)
        state.previewsMarkdownFiles = { true }
        let project = seedProject(state, path: "/proj")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)

        let newID = try #require(state.openFileOpenedWithMacterm("/proj/README.md", inProject: project.id, projects: [project]))

        let pane = try #require(tab.splitRoot.findPane(id: newID))
        #expect(pane.markdownFile == "/proj/README.md")
        #expect(pane.env == nil)
        #expect(tab.focusedPaneID == newID)
    }

    @Test
    func the_setting_leaves_every_other_text_file_to_the_editor() throws {
        let state = makeAppState(placement: .split)
        state.previewsMarkdownFiles = { true }
        let project = seedProject(state, path: "/proj")
        let tab = try #require(state.liveTabs[project.id]?.activeTab)

        let newID = try #require(state.openFileOpenedWithMacterm("/proj/a.go", inProject: project.id, projects: [project]))

        let pane = try #require(tab.splitRoot.findPane(id: newID))
        #expect(pane.markdownFile == nil)
        #expect(pane.env == [TextFileEditor.fileVariable: "/proj/a.go"])
    }
}
