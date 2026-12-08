import Foundation

/// The What's New in Macterm 2 sheet in one window: its v1 host sessions,
/// read when the sheet opens.
struct WhatsNewRequest: Identifiable {
    let id = UUID()
    /// The v1 sessions on hosts (`V1HostSessions`). Empty: the sheet has no
    /// box for them.
    var hostSessions: [V1HostSessions.Host]
}

/// The state of the What's New sheet: `Preferences.whatsNew`. nil: never
/// asked for (a fresh install, or no import yet). true: it waits. false:
/// the user pressed Continue, and it never shows again, also after a second
/// import. Tests hand in their own, so that two tests never share it.
struct WhatsNewFlag {
    var read: @MainActor () -> Bool?
    var write: @MainActor (Bool) -> Void

    /// A hermetic run (tests, the benchmark, e2e, the smoke check) shares the
    /// real defaults domain: it reads a sheet that is done and writes
    /// nothing, so it cannot show the sheet of the real first launch or clear it.
    static let preferences = WhatsNewFlag(
        read: { PasswordVault.isHermetic ? false : Preferences.shared.whatsNew },
        write: { if !PasswordVault.isHermetic { Preferences.shared.whatsNew = $0 } }
    )
}

/// The What's New in Macterm 2 sheet (design/002 Decision, issue 0198):
/// once, after the import of v1's files, never on a fresh install. Continue
/// marks it done; a quit before it shows the sheet again at the next launch.
/// Migration code: remove it with the v1 readers (design/010 §9).
extension AppState {
    /// After a successful import (`importV1Files`). `foundV1Files` is false
    /// on a fresh install, which has neither of v1's files.
    func noteV1Import(foundV1Files: Bool) {
        guard foundV1Files, whatsNewPending.read() == nil else { return }
        whatsNewPending.write(true)
        presentWhatsNewIfPending()
    }

    /// Shows the sheet in the key window, else the first, when it waits and
    /// no window shows it yet. From the import and from the launch task.
    func presentWhatsNewIfPending() {
        guard whatsNewPending.read() == true, !windows.contains(where: { $0.whatsNew != nil }),
              let window = windowRegistry.keyOrFirstWindow
        else { return }
        window.whatsNew = WhatsNewRequest(hostSessions: v1HostSessions())
    }

    /// The v1 sessions on hosts, from the panes that the import takes: the
    /// same cleanup (`V1TabsSerializer.withoutRepeatedSessions`), and no tab
    /// of a project that is not in `projects.json`, so a project that v1
    /// removed names no host.
    private func v1HostSessions() -> [V1HostSessions.Host] {
        let (rows, failed) = ProjectStore.readV1(fileURL: v1ProjectsURL)
        guard !failed else { return [] }
        let valid = Set(rows.map(\.id)).union([ModelConversion.V1.scratchID])
        var loaded = V1TabsSerializer.withoutRepeatedSessions(v1TabsStore.load(), validIDs: valid)
        loaded.workspaces.removeAll { !valid.contains($0.projectID) }
        return V1HostSessions.hosts(in: loaded, zmxPaths: V1HostSessions.zmxPaths(projectsURL: v1ProjectsURL))
    }

    /// Continue: the sheet never shows again. With `endHostSessions`, the
    /// v1 sessions of `request` end on their hosts, in the background. A
    /// host that could not be reached gets a toast. A second Continue of the
    /// same sheet does nothing.
    func finishWhatsNew(_ request: WhatsNewRequest, endHostSessions: Bool) {
        guard let window = windows.first(where: { $0.whatsNew?.id == request.id }) else { return }
        window.whatsNew = nil
        whatsNewPending.write(false)
        guard endHostSessions, !request.hostSessions.isEmpty else { return }
        let run = endV1HostSessions
        Task { [weak self] in
            let failed = await V1HostSessions.end(request.hostSessions, run: run)
            guard let self, !failed.isEmpty else { return }
            presentToast(
                String(localized: "Macterm could not end the old sessions on \(failed.joined(separator: ", "))"),
                subtitle: String(localized: "They continue to run on the host.")
            )
        }
    }
}
