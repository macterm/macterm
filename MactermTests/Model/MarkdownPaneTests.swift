import AppKit
import Foundation
@testable import Macterm
import SwiftUI
import Testing

/// A pane that shows a Markdown file (design/019 §2): the app makes no
/// session name, no shell and no view for it, and each place that takes a
/// pane for a terminal leaves it out.
@MainActor
struct MarkdownPaneTests {
    private static let file = "/src/api/docs/README.md"

    private func document(_ projectID: UUID, path: String = "/tmp") -> Pane {
        Pane(projectPath: path, projectID: projectID, markdown: Self.file)
    }

    /// A project whose first tab has a terminal and, next to it, a document.
    /// The pane is the one of the mirror after the server's answer.
    private func host() throws -> (state: AppState, project: Project, tab: TerminalTab, terminal: Pane, document: Pane) {
        let state = TestModel.appState()
        let project = TestModel.project(state, name: "p", path: "/tmp")
        let tab = try #require(state.model.tabs(of: project.id).first)
        let terminal = try #require(tab.splitRoot.allPanes().first)
        let made = document(project.id)
        _ = try #require(state.writer.paneSplit(tab: tab.id, target: terminal.id, new: made, direction: .horizontal))
        return try (state, project, tab, terminal, #require(tab.splitRoot.findPane(id: made.id)))
    }

    // MARK: - The pane and the model

    @Test
    func a_document_has_a_file_name_for_a_title_and_no_session() {
        let pane = document(UUID())
        #expect(pane.content == .markdown(file: Self.file))
        #expect(pane.sessionName == nil)
        #expect(pane.markdownFile == Self.file)
        #expect(pane.displayTitle == "README.md")
        #expect(pane.sessionLink == nil)
        #expect(Pane(projectPath: "/tmp", projectID: UUID()).markdownFile == nil)
    }

    @Test
    func the_mirror_makes_no_session_name_and_follows_a_change_of_the_file() throws {
        let mirror = ModelMirror()
        func tab(_ file: String) -> MactermProtocol.Tab {
            .init(id: "t1", root: .split(.init(
                id: "s1",
                dir: .horizontal,
                ratio: 0.5,
                first: .pane(.init(id: "a", session: "macterm-x-a")),
                second: .pane(.init(id: "b", session: "", host: "me@box", slug: "api", originPath: "me@box:/src", markdown: file))
            )))
        }
        mirror.install(.init(
            epoch: 1,
            seq: 1,
            model: .init(projects: [.init(id: "p1", name: "One", path: "/a", tabs: [tab(Self.file)])]),
            sessions: [],
            client: 1
        ))
        let pane = try #require(mirror.pane(mirror.uuid("b")))
        #expect(pane.content == .markdown(file: Self.file))
        #expect(pane.isRemote)
        #expect(pane.sessionSlug == "api")
        #expect(mirror.pane(mirror.uuid("a"))?.sessionName == "macterm-x-a")

        mirror.apply(.init(seq: 2, events: [.model(.tabChanged(.init(project: "p1", tab: tab("/src/plan.md"))))]))
        #expect(mirror.pane(mirror.uuid("b")) === pane)
        #expect(pane.markdownFile == "/src/plan.md")
    }

    @Test
    func a_terminal_pane_never_takes_a_file() {
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), sessionName: "macterm-x-a")
        pane.showMarkdown(Self.file)
        #expect(pane.content == .terminal(session: "macterm-x-a"))
    }

    @Test
    func the_server_keeps_a_document_that_the_app_makes() throws {
        let (state, _, _, terminal, document) = try host()
        let value = try #require(state.model.paneValue(document.id))
        #expect(value.session.isEmpty)
        #expect(value.markdown == Self.file)
        #expect(state.model.paneValue(terminal.id)?.markdown == nil)
        #expect(document.markdownFile == Self.file)
    }

    // MARK: - No shell and no view

    @Test
    func a_document_is_warmed_as_a_terminal_is() throws {
        let (state, _, _, terminal, document) = try host()
        var warmed: [UUID] = []
        state.incubatePane = { warmed.append($0.id) }
        state.warmStaggered([document])
        state.warmStaggered([terminal])
        #expect(warmed == [document.id, terminal.id])
    }

    /// A Markdown pane of a tab that no window shows gets its view in the
    /// incubator, so the previews have a picture of it, and no terminal view.
    @Test
    func the_incubator_gives_a_document_a_view_and_a_picture() async throws {
        let folder = TestModel.folder("markdown-incubator")
        let url = folder.appending(path: "a.md")
        try Data("# Title\n\nText.".utf8).write(to: url)
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: url.path(percentEncoded: false))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        SurfaceIncubator.shared.warm(pane)
        let surface = SurfaceRegistry.shared.preferredSurface(of: pane)
        let view = try #require(surface.contentView)
        #expect(view === surface.document?.markdownView)
        #expect(view.window is SurfaceIncubatorWindow)
        #expect(SurfaceRegistry.shared.view(of: pane) == nil)
        // A second warm keeps the view.
        SurfaceIncubator.shared.warm(pane)
        #expect(surface.contentView === view)
        // The view reads its file off the main actor.
        await surface.document?.markdownView?.waitForLoad()
        let preview = PanePreviewCapture.capture(pane, fillsBackground: false)
        #expect(preview.background == PanePreviewCapture.background(of: surface))
        // The view in the hidden window draws its text: the picture has
        // pixels that are not clear.
        let image = try #require(preview.image)
        let rep = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init))
        let drawn = (0 ..< rep.pixelsHigh).contains { y in
            (0 ..< rep.pixelsWide).contains { x in (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 }
        }
        #expect(drawn)
    }

    /// The picture of a document that no window showed has the text color of
    /// the theme's look, not of the system's look (UI review 1122), in dark
    /// and in light, and again after a change of the theme.
    @Test
    func a_document_that_no_window_showed_draws_the_text_color_of_the_theme() async throws {
        let folder = TestModel.folder("markdown-incubator-appearance")
        let url = folder.appending(path: "a.md")
        try Data("# Title\n\nText text text text.".utf8).write(to: url)
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: url.path(percentEncoded: false))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        SurfaceIncubator.shared.warm(pane)
        let surface = SurfaceRegistry.shared.preferredSurface(of: pane)
        let view = try #require(surface.document?.markdownView)
        await view.waitForLoad()
        #expect(view.window is SurfaceIncubatorWindow)

        /// The mean brightness of the opaque pixels: the text.
        func textBrightness() throws -> CGFloat {
            let image = try #require(PanePreviewCapture.capture(pane, fillsBackground: false).image)
            let rep = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init))
            var sum: CGFloat = 0
            var count = 0
            for y in 0 ..< rep.pixelsHigh {
                for x in 0 ..< rep.pixelsWide {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.alphaComponent > 0.5 else { continue }
                    sum += color.brightnessComponent
                    count += 1
                }
            }
            try #require(count > 0)
            return sum / CGFloat(count)
        }

        // No await from here: no other test sees the override.
        let app = GhosttyApp.shared
        let before = app.windowThemeOverride
        defer { app.setWindowThemeOverride(before) }
        for side in [WindowTheme.Override.dark, .light, .dark] {
            app.setWindowThemeOverride(side)
            let dark = side == .dark
            #expect(SurfaceIncubator.shared.appearance?.name == (dark ? .darkAqua : .aqua))
            let brightness = try textBrightness()
            #expect(dark ? brightness > 0.7 : brightness < 0.3, "\(side): \(brightness)")
        }
    }

    /// The Edit pill shows only while there is a file to edit (issue 1240).
    @Test
    func a_file_that_cannot_be_opened_has_no_edit() async throws {
        let url = TestModel.folder("markdown-edit").appending(path: "gone.md")
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: url.path(percentEncoded: false))
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(UUID()))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let document = try #require(surface.document)
        let view = try #require(document.ensureMarkdownView())
        var opened: [URL] = []
        view.openInEditor = { opened.append($0) }
        await view.waitForLoad()
        #expect(view.content == .unreadable && !document.canEdit)
        view.edit()
        #expect(opened.isEmpty)
        func isEnabled(_ title: String) -> Bool? {
            MarkdownPaneMenu.make(for: view, isZoomed: false, onSplit: { _, _ in }, onZoom: {})
                .items.first { $0.title == title }?.isEnabled
        }
        #expect(isEnabled("Open in Editor") == false && isEnabled("Open with Default App") == false)
        // The file comes back, and the view finds it with no Reload.
        try Data("# A".utf8).write(to: url)
        for _ in 0 ..< 100 where !document.canEdit {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(view.content == .text("# A") && document.canEdit)
        view.edit()
        #expect(opened == [view.url])
        #expect(isEnabled("Open in Editor") == true && isEnabled("Open with Default App") == true)
        // A file that Macterm does not show can still open in the editor.
        try Data([0xFF, 0xFE, 0x00]).write(to: url)
        view.reload()
        await view.waitForLoad()
        #expect(view.content == .notText && document.canEdit)
    }

    /// A window's host takes the view out of the incubator, as
    /// `TerminalSurface` takes a warmed terminal.
    @Test
    func a_host_in_a_window_takes_the_view_from_the_incubator() throws {
        let folder = TestModel.folder("markdown-adopt")
        let url = folder.appending(path: "a.md")
        try Data("# Title".utf8).write(to: url)
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: url.path(percentEncoded: false))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        SurfaceIncubator.shared.warm(pane)
        let view = try #require(SurfaceRegistry.shared.preferredSurface(of: pane).document?.markdownView)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = MarkdownHostView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        window.contentView?.addSubview(host)
        host.adopt(view)
        #expect(view.superview === host)
        #expect(view.window === window)
    }

    /// The preview wake goes through the content, and a document has no
    /// renderer to wake.
    @Test
    func a_document_has_no_renderer_to_wake() {
        let pane = document(UUID())
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let content = SurfaceRegistry.shared.preferredSurface(of: pane).content
        content.rendersForPreview = true
        #expect(!content.rendersForPreview)
    }

    @Test
    func a_leaf_of_a_document_makes_no_terminal_view() throws {
        let (state, project, _, _, document) = try host()
        let windowID = UUID()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SplitTreeView(
            node: .pane(document),
            focusedPaneID: nil,
            isActiveProject: true,
            projectID: project.id,
            isSplit: true,
            onFocusPane: { _ in },
            onSplit: { _, _, _ in },
            onClosePane: { _ in },
            onAdaptiveBackgroundChange: { _, _ in }
        ).environment(state).environment(\.paneHost, .window(windowID)))
        window.contentView?.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        // The dim of an unfocused split asks for the surface of this window,
        // so the body ran.
        #expect(SurfaceRegistry.shared.existingSurface(for: document, in: .window(windowID)) != nil)
        #expect(SurfaceRegistry.shared.view(of: document) == nil)
    }

    /// The badge of a lost connection comes from the pane's host, which no
    /// driver sets for a document.
    @Test
    func a_drawn_document_of_a_host_knows_its_host() async throws {
        let pane = Pane(projectPath: "preview-host.invalid:/src", projectID: UUID(), markdown: Self.file)
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let host = SurfaceHost.window(UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: host)
        let document = try #require(surface.document)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.contentView = nil }
        window.contentView = NSHostingView(rootView: MarkdownPane(
            pane: pane, surface: surface, document: document, focused: false, isZoomed: false,
            onFocus: {}, onSplitRequest: { _, _ in }, onZoomRequest: {}
        ).environment(\.paneHost, host))
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(try await MarkdownMediaTests.poll { pane.linkHost != nil })
        #expect(pane.linkHost === RemoteHosts.shared.host("preview-host.invalid"))
        // It connects to nothing by itself.
        #expect(pane.linkHost?.state.isTrying == false && pane.remoteLinkBadge == nil)
    }

    // MARK: - Closing

    @Test
    func a_close_never_asks_and_ends_no_session() async throws {
        let (state, project, tab, _, document) = try host()
        state.confirmCloseSurface = { .always }
        #expect(!document.needsConfirmClose)
        #expect(await !state.judgeClose([document]))

        let ended = LockedBox<[String]>([])
        var client = SessionClient.noop
        client.killSession = { name in ended.mutate { $0.append(name) } }
        client.killRemoteSession = { _, name in ended.mutate { $0.append(name) } }
        state.sessionClient = client
        // The app itself ends the session of a remote pane that leaves the
        // model. The terminal comes last, so the wait for it is enough.
        let remote = [
            self.document(project.id, path: "me@box:/src"),
            Pane(projectPath: "me@box:/src", projectID: project.id, sessionName: "macterm-x-remote"),
        ]
        for pane in remote {
            _ = try #require(state.writer.paneSplit(tab: tab.id, target: document.id, new: pane, direction: .vertical))
        }
        for id in [document.id] + remote.map(\.id) {
            #expect(state.writer.paneClose(id))
            #expect(tab.splitRoot.findPane(id: id) == nil)
        }
        let deadline = ContinuousClock.now + .seconds(5)
        while ended.value.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(ended.value == ["macterm-x-remote"])
    }

    // MARK: - Sessions

    @Test
    func two_documents_are_not_clients_of_one_session() throws {
        let (state, project, tab, terminal, document) = try host()
        _ = try #require(state.writer.paneSplit(
            tab: tab.id,
            target: document.id,
            new: self.document(project.id),
            direction: .vertical
        ))
        #expect(Set(state.sessionAttachments().keys) == [terminal.sessionName])
        var claims = 0
        state.sendClaim = { _ in
            claims += 1
            return true
        }
        state.claimSessionLeadership(document)
        #expect(claims == 0)
        #expect(!state.isLedFromAnotherWindow(document, window: UUID()))
        // The empty name of the wire is no session.
        state.outdatedSessions = [""]
        #expect(state.outdatedPanes(in: tab).isEmpty)
        #expect(!state.showsOutdatedSessionBadge(document))
        #expect(state.localPane(session: "") == nil)
        #expect(state.remotePane(session: "") == nil)
    }

    @Test
    func a_shortcut_never_names_a_document() throws {
        let (state, project, _, terminal, document) = try host()
        let ctx = AppCommandContext(appState: state, projectStore: TestModel.projectStore(state))
        #expect(IntentTargets.allPanes(in: ctx).map(\.pane.id) == [terminal.id])
        #expect(MactermPaneEntity(document, projectID: project.id, in: ctx) == nil)
        #expect(throws: MactermIntentError.self) { try IntentTargets.pane(session: "", in: ctx) }
    }

    @Test
    func copy_session_id_is_off_for_a_document() throws {
        let (state, project, _, terminal, document) = try host()
        let ctx = AppCommandContext(appState: state, projectStore: TestModel.projectStore(state))
        state.focusPane(document.id, projectID: project.id)
        #expect(AppCommand.copySessionID.action(in: ctx) == nil)
        state.focusPane(terminal.id, projectID: project.id)
        #expect(AppCommand.copySessionID.action(in: ctx) != nil)
    }

    // MARK: - Opening a file (design/019 §3)

    @Test
    func a_file_opens_beside_the_focused_pane() throws {
        let state = TestModel.appState()
        let project = TestModel.project(state, name: "p", path: "/tmp")
        let tab = try #require(state.model.tabs(of: project.id).first)
        let terminal = try #require(tab.splitRoot.allPanes().first)
        let id = try #require(state.openMarkdown(Self.file, projectID: project.id))
        #expect(tab.splitRoot.allPanes().map(\.id) == [terminal.id, id])
        let pane = try #require(tab.splitRoot.findPane(id: id))
        #expect(pane.markdownFile == Self.file)
        #expect(pane.sessionSlug == terminal.sessionSlug)
        #expect(tab.focusedPaneID == id)
        #expect(state.model.tabs(of: project.id).count == 1)
    }

    @Test
    func a_second_open_of_the_same_file_focuses_its_pane() throws {
        let (state, project, tab, terminal, document) = try host()
        state.focusPane(terminal.id, projectID: project.id)
        #expect(state.openMarkdown(Self.file, projectID: project.id) == document.id)
        #expect(tab.splitRoot.allPanes().count == 2)
        #expect(tab.focusedPaneID == document.id)
    }

    @Test
    func another_file_gets_a_new_pane() throws {
        let (state, project, tab, _, document) = try host()
        let id = try #require(state.openMarkdown("/src/api/docs/PLAN.markdown", projectID: project.id))
        #expect(id != document.id)
        #expect(tab.splitRoot.allPanes().count == 3)
        #expect(document.markdownFile == Self.file)
    }

    @Test
    func the_same_file_in_another_tab_gets_a_pane_here() throws {
        let (state, project, _, _, document) = try host()
        let tabID = try #require(state.createTab(projectID: project.id, projectPath: "/tmp"))
        let other = try #require(state.model.tab(tabID))
        let id = try #require(state.openMarkdown(Self.file, projectID: project.id, beside: other.focusedPaneID))
        #expect(id != document.id)
        #expect(other.splitRoot.findPane(id: id)?.markdownFile == Self.file)
    }

    @Test
    func a_project_with_no_tab_gets_a_new_tab() throws {
        let state = TestModel.appState()
        let project = TestModel.project(state, name: "p", path: "/tmp")
        for tab in state.model.tabs(of: project.id) {
            #expect(state.writer.tabClose(tab.id))
        }
        let id = try #require(state.openMarkdown(Self.file, projectID: project.id))
        let tabs = state.model.tabs(of: project.id)
        #expect(tabs.count == 1)
        #expect(tabs.first?.splitRoot.allPanes().map(\.id) == [id])
    }

    @Test
    func only_markdown_files_open() {
        let state = TestModel.appState()
        let project = TestModel.project(state, name: "p", path: "/tmp")
        #expect(state.openMarkdown("/tmp/notes.txt", projectID: project.id) == nil)
        #expect(AppState.isMarkdown(URL(fileURLWithPath: "/a/B.MD")))
        #expect(AppState.isMarkdown(URL(fileURLWithPath: "/a/b.markdown")))
        #expect(!AppState.isMarkdown(URL(fileURLWithPath: "/a/b.mdx")))
    }

    @Test
    func a_change_of_the_file_goes_to_the_model() throws {
        let (state, _, _, _, document) = try host()
        state.writer.paneSet(document.id, markdown: "/src/plan.md")
        #expect(document.markdownFile == "/src/plan.md")
        #expect(state.model.paneValue(document.id)?.markdown == "/src/plan.md")
    }

    @Test
    func a_split_from_a_document_starts_in_the_folder_of_the_file() {
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: Self.file)
        #expect(pane.localMarkdownURL?.path == Self.file)
        #expect(pane.liveLocalWorkingDirectory() == "/src/api/docs")
        let remote = Pane(projectPath: "me@box:/src", projectID: UUID(), markdown: Self.file)
        #expect(remote.localMarkdownURL == nil)
        #expect(remote.liveLocalWorkingDirectory() == nil)
        #expect(remote.markdownURL == RemoteFile(destination: "me@box", path: Self.file).url)
        #expect(remote.remoteMarkdownFile?.displayPath == "box:" + Self.file)
        #expect(Pane(projectPath: "me@box:/src", projectID: UUID()).markdownURL == nil)
        // What's New is a file of the app: a split starts in the project's folder.
        let whatsNew = Pane(projectPath: "/tmp", projectID: UUID(), markdown: "macterm:whats-new")
        #expect(whatsNew.localMarkdownURL == WhatsNew.fileURL())
        #expect(whatsNew.liveLocalWorkingDirectory() == nil)
    }

    @Test
    func a_preview_of_a_document_is_a_picture_of_its_view() async throws {
        let folder = TestModel.folder("markdown-preview")
        let url = folder.appending(path: "a.md")
        try Data("# Title\n\nText.".utf8).write(to: url)
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: url.path(percentEncoded: false))
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .window(UUID()))
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let view = try #require(surface.document?.ensureMarkdownView())
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
        window.contentView?.addSubview(view)
        defer { window.close() }
        // Before the first read, the view has no whole picture.
        #expect(PanePreviewCapture.capture(surface, longEdge: nil, fillsBackground: true).image == nil)
        await view.waitForLoad()
        let preview = PanePreviewCapture.capture(surface, longEdge: nil, fillsBackground: true)
        #expect(preview.image != nil)
        #expect(preview.aspectRatio == 2)
        #expect(SurfaceRegistry.shared.view(of: pane) == nil)
    }

    @Test
    func the_contrast_fallback_draws_the_text_background_under_4_5() {
        #expect(!MarkdownHostView.needsTextBackground(text: .black, window: .white))
        #expect(MarkdownHostView.needsTextBackground(text: .black, window: NSColor(white: 0.2, alpha: 1)))
    }

    // MARK: - Layouts and pinned tabs

    @Test
    func a_declared_terminal_does_not_reuse_a_document() throws {
        let (_, project, tab, _, document) = try host()
        let file = LayoutFile(tabs: [LayoutTab(name: nil, layout: .split(LayoutBranch(
            direction: .horizontal,
            ratio: 0.5,
            first: .pane(LayoutPane(cwd: nil, run: nil)),
            second: .pane(LayoutPane(cwd: nil, run: nil))
        )))])
        let plan = LayoutReconciler.plan(layout: file, tabs: [tab], projectRoot: "/tmp", projectID: project.id)
        #expect(plan.panesToDestroy.contains { $0 === document })
        #expect(plan.tabs[0].root.allPanes().allSatisfy { $0.sessionName != nil })
    }

    @Test
    func a_pinned_tab_with_only_documents_stays_at_launch() async throws {
        let dir = TestModel.folder("pinned-document")
        let store = GUIStateStore(fileURL: dir.appending(path: "gui-state.json"))
        let files = ProjectFileStore(directoryURL: dir.appending(path: "projects", directoryHint: .isDirectory))
        let state = TestModel.appState(guiStateStore: store, projectFiles: files)
        state.sessionClient = .noop
        let project = TestModel.project(state, name: "p", path: "/tmp")
        let tabID = try #require(state.createTab(projectID: project.id, projectPath: "/tmp"))
        let terminal = try #require(state.model.tab(tabID)?.splitRoot.allPanes().first)
        #expect(state.writer.paneReplace(terminal.id, with: document(project.id)))
        state.pinTab(tabID, fromProject: project.id)

        let relaunched = TestModel.relaunch(state, guiStateStore: store, projectFiles: files)
        relaunched.incubatePane = { _ in }
        var dead = SessionClient.noop
        dead.isBundled = { true }
        dead.listSessions = { [] }
        relaunched.sessionClient = dead
        await relaunched.restoreAtLaunch(projectStore: TestModel.projectStore(relaunched)).value

        let panes = try #require(relaunched.model.tab(tabID)).splitRoot.allPanes()
        #expect(panes.map(\.markdownFile) == [Self.file])
    }

    // MARK: - A click on a video

    /// A click goes through the window, the split tree, the pane's overlays
    /// and the document to the video, as in the app (UI reviews 1042, 1054).
    @Test
    func a_click_in_the_pane_stops_and_plays_a_video_with_no_controls() async throws {
        let folder = TestModel.folder("markdown-video-click")
        _ = try await MarkdownMediaTests.makeClip(at: folder.appending(path: "clip.mp4"), size: CGSize(width: 320, height: 180))
        let file = folder.appending(path: "a.md")
        try "Text\n\n<video src=\"clip.mp4\" autoplay loop></video>\n\nMore text\n".write(to: file, atomically: true, encoding: .utf8)

        let state = TestModel.appState()
        let project = TestModel.project(state, name: "p", path: folder.path(percentEncoded: false))
        let tab = try #require(state.model.tabs(of: project.id).first)
        let terminal = try #require(tab.splitRoot.allPanes().first)
        #expect(state.writer.paneReplace(
            terminal.id,
            with: Pane(projectPath: folder.path(percentEncoded: false), projectID: project.id, markdown: file.path(percentEncoded: false))
        ))
        let document = try #require(state.model.tab(tab.id)?.splitRoot.allPanes().first)
        let windowID = UUID()
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 500),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: SplitTreeView(
            node: .pane(document),
            focusedPaneID: document.id,
            isActiveProject: true,
            projectID: project.id,
            isSplit: false,
            onFocusPane: { _ in },
            onSplit: { _, _, _ in },
            onClosePane: { _ in },
            onAdaptiveBackgroundChange: { _, _ in }
        ).environment(state).environment(\.paneHost, .window(windowID)))
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.contentView = nil }

        let surface = try #require(SurfaceRegistry.shared.existingSurface(for: document, in: .window(windowID)))
        #expect(try await MarkdownMediaTests.poll { surface.document?.markdownView?.window === window })
        let text = try #require(surface.document?.markdownView?.textView)
        // The window is off screen, so it counts as hidden. Here it counts as
        // seen.
        text.isWindowVisible = { _ in true }
        text.reduceMotion = { false }
        #expect(try await MarkdownMediaTests.poll {
            window.displayIfNeeded()
            text.placeMedia()
            return text.mediaCells.first?.player?.isPlaying == true
        })
        let video = try #require(text.mediaCells.first?.view as? MarkdownPlayerView)
        let player = video.video

        let center = video.convert(NSPoint(x: video.bounds.midX, y: video.bounds.midY), to: nil)
        func click() throws {
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(
                    with: type, location: center, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                ))
            }
            try window.postEvent(event(.leftMouseUp), atStart: false)
            try window.sendEvent(event(.leftMouseDown))
        }
        let hit = window.contentView?.hitTest(center)
        #expect(hit === video, "The click goes to \(String(describing: hit))")
        try click()
        window.displayIfNeeded()
        text.placeMedia()
        #expect(!player.isPlaying)
        // AVPlayerView adds a view of its own after a click. The next
        // clicks go to the video too.
        #expect(window.contentView?.hitTest(center) === video)
        try click()
        window.displayIfNeeded()
        text.placeMedia()
        #expect(player.isPlaying)
        try click()
        #expect(!player.isPlaying)
    }

    // MARK: - The place of the pills

    private func views<V: NSView>(_: V.Type, in view: NSView?) -> [V] {
        guard let view else { return [] }
        return (view as? V).map { [$0] } ?? view.subviews.flatMap { views(V.self, in: $0) }
    }

    private enum Pill: Int, CaseIterable {
        case edit
        case back
        case zoomed
    }

    /// A click on a pill leaves the keys in the document, also when they were not
    /// there before (issue 1292). The Edit pill opens nothing here.
    @Test(arguments: Pill.allCases, [true, false])
    private func find_works_after_a_click_on_a_pill(pill: Pill, hadKeys: Bool) async throws {
        let folder = TestModel.folder("markdown-pill-keys")
        let file = folder.appending(path: "a.md")
        try "# One".write(to: file, atomically: true, encoding: .utf8)
        try "# Two".write(to: folder.appending(path: "b.md"), atomically: true, encoding: .utf8)
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: file.path(percentEncoded: false))
        let host = SurfaceHost.window(UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: host)
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let document = try #require(surface.document)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 400), styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var unzooms = 0
        window.contentView = NSHostingView(rootView: MarkdownPane(
            pane: pane, surface: surface, document: document, focused: true, isZoomed: true, onFocus: {}, onSplitRequest: { _, _ in },
            onZoomRequest: { unzooms += 1 }
        ).environment(TestModel.appState()).environment(\.paneHost, host))
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.contentView = nil }
        #expect(try await MarkdownMediaTests.poll { document.markdownView?.window === window })
        let view = try #require(document.markdownView)
        await view.waitForLoad()
        view.follow(MarkdownLink("b.md", from: view.url))
        await view.waitForLoad()
        #expect(view.canGoBack)
        var edited: [URL] = []

        func pills() -> [NSRect] {
            window.contentView?.layoutSubtreeIfNeeded()
            return views(ArrowCursorArea.CursorView.self, in: window.contentView).map { $0.convert($0.bounds, to: nil) }
                .sorted { $0.minX < $1.minX }
        }
        #expect(try await MarkdownMediaTests.poll { pills().count == 3 })
        // The row stops moving after the Back pill comes in.
        var last: [NSRect] = []
        #expect(try await MarkdownMediaTests.poll {
            defer { last = pills() }
            return pills() == last
        })
        view.openInEditor = { edited.append($0) }
        if hadKeys { view.focus() } else { window.makeFirstResponder(nil) }
        let place = try #require(pills().dropFirst(pill.rawValue).first)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            try window.sendEvent(#require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: place.midX, y: place.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            )))
        }
        #expect(try await MarkdownMediaTests.poll {
            switch pill {
            case .edit: !edited.isEmpty
            case .back: view.url.lastPathComponent == "a.md"
            case .zoomed: unzooms == 1
            }
        })
        await view.waitForLoad()
        #expect(window.firstResponder === view.textView)
        #expect(try window.performKeyEquivalent(with: #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3
        ))))
        #expect(view.textView.enclosingScrollView?.isFindBarVisible == true)
    }

    /// The find bar and the pills are both whole, at a wide and at a narrow
    /// width, and the scroll bar starts under the pills, in both styles of the
    /// scroll bar.
    @Test(arguments: [700, 260] as [CGFloat], [NSScroller.Style.overlay, .legacy])
    func the_pills_are_clear_of_the_find_bar_and_the_scroll_bar(width: CGFloat, style: NSScroller.Style) async throws {
        let folder = TestModel.folder("markdown-pills")
        let file = folder.appending(path: "a.md")
        try String(repeating: "Text\n\n", count: 200).write(to: file, atomically: true, encoding: .utf8)
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), markdown: file.path(percentEncoded: false))
        let host = SurfaceHost.window(UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: host)
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        let document = try #require(surface.document)
        document.canGoBack = true
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: width, height: 400),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: MarkdownPane(
            pane: pane, surface: surface, document: document, focused: true, isZoomed: true, onFocus: {}, onSplitRequest: { _, _ in },
            onZoomRequest: {}
        ).environment(TestModel.appState()).environment(\.paneHost, host))
        window.alphaValue = 0
        window.orderFrontRegardless()
        defer { window.contentView = nil }

        #expect(try await MarkdownMediaTests.poll { document.markdownView?.window === window })
        let view = try #require(document.markdownView)
        await view.waitForLoad()
        let scrollView = try #require(view.textView.enclosingScrollView)
        scrollView.scrollerStyle = style

        /// The pills in the window. Each has one arrow area of its own size.
        func pills() -> [NSRect] {
            window.contentView?.layoutSubtreeIfNeeded()
            return views(ArrowCursorArea.CursorView.self, in: window.contentView).map { $0.convert($0.bounds, to: nil) }
        }
        /// The space between the top of the pane and the highest pill.
        func top() -> CGFloat {
            400 - (pills().map(\.maxY).max() ?? 0)
        }
        #expect(try await MarkdownMediaTests.poll { pills().count == 3 })
        #expect(try await MarkdownMediaTests.poll { abs(top() - PanePillRow.edgePadding) < 1 })
        let scroller = try #require(scrollView.verticalScroller)
        /// The scroll bar starts under the pills and ends at the bottom, and
        /// the pills are as far from the right edge as from the top.
        func expectScrollerUnderPills() throws {
            let row = pills()
            let track = scroller.convert(scroller.bounds, to: nil)
            let bottom = try #require(row.map(\.minY).min())
            #expect(abs(bottom - track.maxY - PanePillRow.scrollerGap) < 1, "pills \(row), track \(track)")
            #expect(track.minY == 0)
            #expect(try abs(width - #require(row.map(\.maxX).max()) - PanePillRow.edgePadding) < 1)
            #expect(row.allSatisfy { $0.minX >= 0 })
        }
        try expectScrollerUnderPills()
        let clip = scrollView.contentView
        try PanePillRowTests.dragKnob(of: scroller, by: -400)
        #expect(abs(clip.bounds.maxY - view.textView.frame.maxY) < 1)
        try PanePillRowTests.dragKnob(of: scroller, by: 400)
        #expect(clip.bounds.minY == 0)

        /// The places of the row for longer than an animation takes. A row
        /// that moves at once is only at the two ends.
        func places() async throws -> [CGFloat] {
            var places: [CGFloat] = []
            for _ in 0 ..< 60 {
                places.append(top())
                try await Task.sleep(for: .milliseconds(5))
            }
            return places
        }

        #expect(view.perform(.find))
        let bar = try #require(scrollView.findBarView)
        #expect(bar.frame.height > 0)
        let ends = [PanePillRow.edgePadding, bar.frame.height + PanePillRow.edgePadding]
        let opening = try await places()
        #expect(opening.allSatisfy { place in ends.contains { abs(place - $0) < 1 } }, "\(opening)")
        #expect(try await MarkdownMediaTests.poll { abs(top() - ends[1]) < 1 })
        let barRect = bar.convert(bar.bounds, to: nil)
        #expect(pills().allSatisfy { !$0.intersects(barRect) }, "bar \(barRect), pills \(pills())")
        try expectScrollerUnderPills()

        view.cancelOperation(nil)
        let closing = try await places()
        #expect(closing.allSatisfy { place in ends.contains { abs(place - $0) < 1 } }, "\(closing)")
        #expect(try await MarkdownMediaTests.poll { abs(top() - ends[0]) < 1 })
        #expect(document.findBarHeight == 0)
    }
}
