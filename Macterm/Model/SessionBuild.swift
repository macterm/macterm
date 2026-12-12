import Foundation

/// Which sessions run older code than the app (design/002, option A).
/// A session keeps the build that started it, and an update never changes
/// it. The tab shows one badge for it, and Restart Session cures it.
///
/// A session reports its session key (`session_key` in `session.list`): the
/// hash of only the sources of the session process
/// (`scripts/build-server.sh session-key`). The app compares it with the
/// session key of the bundled server (`ServerBuilds.bundledSessionKey`). Two
/// keys that differ mean that the session runs other code. A change to the
/// CLI, the server or the schemas of `macterm mcp` makes a new build key,
/// but not a new session key, so it marks no session (Ethan, issue 0943).
///
/// When either side has no session key (a session of a build from before
/// the session key), the build keys decide (`build_key`,
/// `ServerBuilds.bundledKey`): two that differ mean another build. Each
/// build flavor has its own runtime folder, so a session of another build is
/// an older one. If either side has no key, the key marks nothing.
///
/// A session whose own file an update deleted is older too, also with the
/// same keys. Each session process is the responsible process of its
/// programs, and tccd denies every protected folder (Documents, Desktop,
/// Downloads) to a process with no file (server/AGENTS.md, "Session daemons
/// and macOS attribution"). Only a restart gives the access back.
///
/// A session now runs from the server's bundle outside the app
/// (`ServerBundle`). An update does not delete that file, so only the keys
/// mark such a session. The check of the deleted file is for a session
/// that started from the app's own file, before the bundle, and for a
/// bundle that something outside Macterm deleted. The bundle stays while a
/// session runs from it, whatever the keys say (the server's prune reads
/// the build keys).
enum SessionBuild {
    /// The keys of the app's own server.
    struct App: Equatable {
        var buildKey: String?
        var sessionKey: String?

        /// The bundled server's keys.
        static var bundled: App {
            App(buildKey: ServerBuilds.bundledKey, sessionKey: ServerBuilds.bundledSessionKey)
        }
    }

    /// Whether `session` runs other session code than `app`: by the session
    /// keys when both sides have one, else by the build keys.
    static func isOlder(_ session: SessionInfo, than app: App) -> Bool {
        if let sessionKey = session.sessionKey, let appKey = app.sessionKey {
            return sessionKey != appKey
        }
        guard let appKey = app.buildKey, let sessionKey = session.buildKey else { return false }
        return sessionKey != appKey
    }

    /// The names of the running sessions that are older than the app.
    /// `executableIsDeleted` is asked for each session process
    /// (`ProcessInspector.executableIsDeleted`).
    static func outdatedNames(
        in sessions: [SessionInfo],
        app: App,
        executableIsDeleted: (pid_t) -> Bool = ProcessInspector.executableIsDeleted
    ) -> Set<String> {
        Set(sessions.filter { session in
            guard session.isRunning else { return false }
            if isOlder(session, than: app) { return true }
            return session.pid.map(executableIsDeleted) ?? false
        }.map(\.name))
    }
}
