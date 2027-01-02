import AppKit
import SwiftUI

/// Settings → General → Layouts: the layout files on disk, each
/// manageable without the CLI.
///
/// The sidebar shows the projects, and a file is not one: the server's model
/// owns which projects exist, and `~/.config/macterm/projects/*.yaml` owns
/// their declared layouts, matched by path, not identity. A layout file can
/// exist with no project backing it (hand-authored, or left behind by a removed
/// project). Those orphans are invisible anywhere else in the UI, so the list
/// shows every file and offers to turn one into a project.
struct LayoutFilesSection: View {
    @Environment(AppState.self)
    private var appState
    @Environment(ProjectStore.self)
    private var projectStore

    /// Layout files, read again after every mutation. There's no
    /// file watcher anywhere in the app by design (hand-edits surface on next
    /// use), so this mirrors that: a snapshot, refreshed at the points where
    /// the user can expect it to change. Nil until the first read ends: the
    /// read is off the main actor, so the pane does not wait for it.
    @State private var layouts: [ProjectFileStore.Listing]?
    @State private var layoutPendingDeletion: ProjectFileStore.Listing?
    @State private var deleteFailure: String?
    /// The layout whose Create Project checks its remote folder now.
    @State private var checkingLayout: URL?
    /// The check of `checkingLayout`. Settings closes: it stops.
    @State private var folderCheck: Task<Void, Never>?
    /// Why Create Project added nothing.
    @State private var createFailure: String?

    var body: some View {
        Section {
            if let layouts {
                if layouts.isEmpty {
                    Text("No layout files.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsFirstPart(of: GeneralEntries.layouts)
                } else {
                    ForEach(layouts) { layout in
                        LayoutRow(
                            layout: layout,
                            hasProject: hasProject(for: layout),
                            isChecking: checkingLayout == layout.id,
                            canCreate: checkingLayout == nil,
                            onCreateProject: { createProject(from: layout) },
                            onRemove: { layoutPendingDeletion = layout }
                        )
                        .settingsPart(of: GeneralEntries.layouts)
                        .id(layout.id == layouts.first?.id ? AnyHashable(SettingsRow.part(of: GeneralEntries.layouts.id)) : layout.id)
                    }
                }
            }
            folderRow
                .settingsRow(GeneralEntries.layoutFolder)
                .settingsLateRows(layouts?.count)
        } header: {
            SettingsSectionHeader(GeneralEntries.layouts, docs: .layouts)
        }
    }

    /// The one row that is always there. It carries the read and the alerts
    /// of the section, because SwiftUI gives a modifier of a `Section` to
    /// each of its rows.
    private var folderRow: some View {
        LabeledContent {
            Button(ProjectFileStore.defaultDirectory().path(percentEncoded: false)) {
                revealLayoutFolder()
            }
            .buttonStyle(.link)
            .linkPointer()
            .lineLimit(1)
            .truncationMode(.middle)
        } label: {
            SettingsRowLabel(GeneralEntries.layoutFolder)
        }
        // A Save Layout while the window is open changes the version: it can
        // create a file that the list does not know about yet.
        .task(id: appState.layoutFilesVersion) { await reloadLayouts() }
        .onDisappear {
            folderCheck?.cancel()
            folderCheck = nil
            checkingLayout = nil
        }
        .alert(
            "Remove layout file?",
            isPresented: Binding(
                get: { layoutPendingDeletion != nil },
                set: { if !$0 { layoutPendingDeletion = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) { layoutPendingDeletion = nil }
                .keyboardShortcut(.cancelAction)
            Button("Remove", role: .destructive) { confirmDeletion() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("""
            Macterm deletes “\(layoutPendingDeletion?.filename ?? "")”. The projects that use it stay, \
            but they lose their saved layout.
            """)
        }
        .alert(
            "Cannot remove the layout file",
            isPresented: Binding(
                get: { deleteFailure != nil },
                set: { if !$0 { deleteFailure = nil } }
            )
        ) {
            Button("OK", role: .cancel) { deleteFailure = nil }
        } message: {
            Text(deleteFailure ?? "")
        }
        .alert(
            "Cannot create the project",
            isPresented: Binding(
                get: { createFailure != nil },
                set: { if !$0 { createFailure = nil } }
            )
        ) {
            Button("OK", role: .cancel) { createFailure = nil }
        } message: {
            Text(createFailure ?? "")
        }
        .returnClosesNotice(deleteFailure != nil || createFailure != nil)
    }

    private func reloadLayouts() async {
        let files = appState.projectFiles
        let listed = await Task.detached { files.listAll() }.value
        guard !Task.isCancelled else { return }
        layouts = listed
    }

    /// Whether some project in the list already backs this file's declared
    /// path. Drives the muted "Create Project" affordance: creating a second
    /// project for a path is legal (a directory is not an identity), but for a
    /// file that already has one it's rarely what's wanted, so it's labeled.
    private func hasProject(for layout: ProjectFileStore.Listing) -> Bool {
        guard let declared = layout.declaredPath else { return false }
        return projectStore.projects.contains { ProjectPath.matches($0.path, declared) }
    }

    /// Add a project for this file's declaration and select it. The new
    /// project opens with the default tab. The file's layout takes
    /// effect through Apply Layout, never on selection. A remote path gets the folder check of New Remote Project
    /// first (`RemoteHosts.refusal`, 0366). A refusal shows in an alert and
    /// adds nothing. One check runs at a time. Settings closes: the check
    /// stops and adds nothing.
    private func createProject(from layout: ProjectFileStore.Listing) {
        guard folderCheck == nil, let path = layout.declaredPath else { return }
        guard ProjectPath.isRemote(path) else {
            if let project = Self.addProject(from: layout, path: path, in: projectStore) { appState.selectProject(project) }
            return
        }
        checkingLayout = layout.id
        folderCheck = Task {
            let outcome = await Self.createProject(from: layout, in: projectStore)
            // `onDisappear` cleared the state, and a new check can own it now.
            guard !Task.isCancelled else { return }
            checkingLayout = nil
            folderCheck = nil
            switch outcome {
            case let .created(project): appState.selectProject(project)
            case let .refused(line): createFailure = line
            case .noPath,
                 .cancelled: break
            }
        }
    }

    /// What `createProject(from:in:refusal:)` did.
    enum CreateOutcome: Equatable {
        case created(Project)
        /// The line that says why nothing is added.
        case refused(String)
        /// The file declares no path.
        case noPath
        /// The task stopped during the check.
        case cancelled
    }

    /// Create Project without the view. `refusal` gives nil when Macterm can
    /// add the path. Tests answer it.
    static func createProject(
        from layout: ProjectFileStore.Listing,
        in store: ProjectStore,
        refusal: @MainActor (String) async -> String? = { await RemoteHosts.shared.refusal(forNewProjectPath: $0) }
    ) async -> CreateOutcome {
        guard let path = layout.declaredPath else { return .noPath }
        if let line = await refusal(path) { return .refused(line) }
        guard !Task.isCancelled else { return .cancelled }
        guard let project = addProject(from: layout, path: path, in: store)
        else { return .refused(String(localized: "Macterm could not add the project.")) }
        return .created(project)
    }

    private static func addProject(from layout: ProjectFileStore.Listing, path: String, in store: ProjectStore) -> Project? {
        // `name:` is optional in a project file; fall back to the filename,
        // which is the slug of a name Macterm itself wrote.
        let declared = layout.declaredName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (declared?.isEmpty == false ? declared : nil)
            ?? layout.url.deletingPathExtension().lastPathComponent
        return store.create(name: name, path: path)
    }

    private func confirmDeletion() {
        guard let target = layoutPendingDeletion else { return }
        layoutPendingDeletion = nil
        do {
            try appState.projectFiles.delete(at: target.url)
        } catch {
            deleteFailure = error.localizedDescription
        }
        appState.noteLayoutFilesChanged()
    }

    private func revealLayoutFolder() {
        let dir = ProjectFileStore.defaultDirectory()
        // The directory is created lazily on the first save, so a reveal before
        // then would silently do nothing.
        try? FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: dir.path(percentEncoded: false))
    }
}

// MARK: - Layout row

private struct LayoutRow: View {
    let layout: ProjectFileStore.Listing
    let hasProject: Bool
    /// Create Project of this row checks the remote folder now. The row
    /// shows a spinner.
    let isChecking: Bool
    /// No check runs. Create Project is off in every row during a check.
    let canCreate: Bool
    let onCreateProject: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: layout.isInvalid ? "exclamationmark.triangle" : "doc.text")
                .foregroundStyle(layout.isInvalid ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 1) {
                Text(layout.filename)
                Text(subtitle)
                    .settingsSecondaryText()
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            ProgressView()
                .controlSize(.small)
                .opacity(isChecking ? 1 : 0)
                .accessibilityHidden(!isChecking)

            Menu {
                Button(hasProject ? "Create Another Project" : "Create Project") { onCreateProject() }
                    .disabled(layout.declaredPath == nil || !canCreate)
                Divider()
                Button("Remove", role: .destructive) { onRemove() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 2)
    }

    private var subtitle: String {
        if layout.isInvalid {
            return String(localized: "Invalid file. Fix it in an editor to use it.")
        }
        guard let path = layout.declaredPath else {
            return String(localized: "No path declared.")
        }
        return switch layout.tabCount {
        case 0: String(localized: "\(path) — no tabs", comment: "Settings → General → Layouts: a layout file's path and tab count")
        case 1: String(localized: "\(path) — 1 tab", comment: "Settings → General → Layouts: a layout file's path and tab count")
        default: String(
                localized: "\(path) — \(layout.tabCount) tabs",
                comment: "Settings → General → Layouts: a layout file's path and tab count"
            )
        }
    }
}
