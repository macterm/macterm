import Foundation

/// The What's New in Macterm 2 sheet in one window: its v1 host sessions,
/// read when the sheet opens.
struct WhatsNewRequest: Identifiable {
    let id = UUID()
    /// The v1 sessions on hosts (`V1HostSessions`). Empty: the sheet has no
    /// box for them.
    var hostSessions: [V1HostSessions.Host]
}

/// The once-flag of the What's New sheet: `Preferences.whatsNewPending`.
/// Tests hand in their own, so that two tests never share it.
struct WhatsNewFlag {
    var read: @MainActor () -> Bool
    var write: @MainActor (Bool) -> Void

    /// A hermetic run (tests, the benchmark, e2e, the smoke check) shares the
    /// real defaults domain: it reads no sheet and writes nothing, so it
    /// cannot show the sheet of the real first launch or clear it.
    static let preferences = WhatsNewFlag(
        read: { !PasswordVault.isHermetic && Preferences.shared.whatsNewPending },
        write: { if !PasswordVault.isHermetic { Preferences.shared.whatsNewPending = $0 } }
    )
}

/// The What's New in Macterm 2 sheet (design/002 Decision, issue 0198):
/// once, after the import of v1's files, never on a fresh install. Continue
/// clears the flag; a quit before it shows the sheet again at the next launch.
/// Migration code: remove it with the v1 readers (design/010 §9).
extension AppState {
    /// After a successful import (`importV1Files`). `foundV1Files` is false
    /// on a fresh install, which has neither of v1's files.
    func noteV1Import(foundV1Files: Bool) {
        guard foundV1Files else { return }
        whatsNewPending.write(true)
        presentWhatsNewIfPending()
    }

    /// Shows the sheet in the key window, else the first, when it waits and
    /// no window shows it yet. From the import and from the launch task of
    /// each window.
    func presentWhatsNewIfPending() {
        guard whatsNewPending.read(), !windows.contains(where: { $0.whatsNew != nil }),
              let window = windowRegistry.keyOrFirstWindow
        else { return }
        let hosts = V1HostSessions.hosts(
            in: v1TabsStore.load(),
            zmxPaths: V1HostSessions.zmxPaths(projectsURL: v1ProjectsURL)
        )
        window.whatsNew = WhatsNewRequest(hostSessions: hosts)
    }

    /// Continue: the sheet never shows again. With `endHostSessions`, the
    /// v1 sessions of `request` end on their hosts, in the background.
    func finishWhatsNew(_ request: WhatsNewRequest, endHostSessions: Bool) {
        whatsNewPending.write(false)
        for window in windows where window.whatsNew != nil {
            window.whatsNew = nil
        }
        guard endHostSessions, !request.hostSessions.isEmpty else { return }
        let run = endV1HostSessions
        Task { await V1HostSessions.end(request.hostSessions, run: run) }
    }
}
