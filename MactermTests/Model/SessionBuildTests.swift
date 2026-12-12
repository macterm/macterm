import Foundation
@testable import Macterm
import Testing

struct SessionBuildTests {
    private func session(_ name: String, key: String?, sessionKey: String? = nil, running: Bool = true) -> SessionInfo {
        SessionInfo(name: name, isRunning: running, buildKey: key, sessionKey: sessionKey)
    }

    private func app(_ key: String?, sessionKey: String? = nil) -> SessionBuild.App {
        SessionBuild.App(buildKey: key, sessionKey: sessionKey)
    }

    private let noFileDeleted: (pid_t) -> Bool = { _ in false }

    @Test
    func a_session_of_another_build_is_older() {
        #expect(SessionBuild.isOlder(session("s", key: "aaa111"), than: app("bbb222")))
    }

    @Test
    func a_session_of_the_same_build_is_not_marked() {
        #expect(!SessionBuild.isOlder(session("s", key: "bbb222"), than: app("bbb222")))
    }

    @Test
    func nothing_is_marked_when_a_side_has_no_key() {
        #expect(!SessionBuild.isOlder(session("s", key: nil), than: app("bbb222")))
        #expect(!SessionBuild.isOlder(session("s", key: "aaa111"), than: app(nil)))
    }

    /// Issue 0943: a new build that changed only the CLI, the server or a
    /// schema has a new build key and the same session key. The session runs
    /// the same code, so it is not marked.
    @Test
    func a_change_to_only_the_cli_or_the_schemas_marks_no_session() {
        let running = session("pinned", key: "572598526408001f", sessionKey: "16eb6e21e0573de6")
        let update = app("da78082e5054a39d", sessionKey: "16eb6e21e0573de6")
        #expect(!SessionBuild.isOlder(running, than: update))
        #expect(SessionBuild.outdatedNames(in: [running], app: update, executableIsDeleted: noFileDeleted).isEmpty)
    }

    /// A change to the session process is a new session key, and marks the
    /// session.
    @Test
    func a_change_to_the_session_process_marks_the_session() {
        let running = session("pinned", key: "8f1c2a7e90b3d4c5", sessionKey: "a98aa3288b35b473")
        let update = app("572598526408001f", sessionKey: "16eb6e21e0573de6")
        #expect(SessionBuild.isOlder(running, than: update))
        #expect(SessionBuild.outdatedNames(in: [running], app: update, executableIsDeleted: noFileDeleted) == ["pinned"])
    }

    /// A session of a build from before the session key says no session
    /// key: the build keys decide, as before.
    @Test
    func with_no_session_key_on_a_side_the_build_keys_decide() {
        let update = app("da78082e5054a39d", sessionKey: "16eb6e21e0573de6")
        #expect(SessionBuild.isOlder(session("old", key: "572598526408001f"), than: update))
        #expect(!SessionBuild.isOlder(session("same", key: "da78082e5054a39d"), than: update))
        let noAppSessionKey = app("da78082e5054a39d")
        #expect(SessionBuild.isOlder(session("s", key: "572598526408001f", sessionKey: "16eb6e21e0573de6"), than: noAppSessionKey))
    }

    @Test
    func only_running_sessions_of_another_build_are_listed() {
        let sessions = [
            session("old", key: "aaa111"),
            session("new", key: "bbb222"),
            session("gone", key: "aaa111", running: false),
            session("unknown", key: nil),
        ]
        #expect(SessionBuild.outdatedNames(in: sessions, app: app("bbb222"), executableIsDeleted: noFileDeleted) == ["old"])
    }

    @Test
    func a_session_whose_file_an_update_deleted_is_older_with_the_same_key() {
        let sessions = [
            SessionInfo(name: "stale", pid: 101, buildKey: "bbb222"),
            SessionInfo(name: "current", pid: 102, buildKey: "bbb222"),
            SessionInfo(name: "stale-exited", pid: 103, isRunning: false, buildKey: "bbb222"),
            SessionInfo(name: "no-pid", buildKey: "bbb222"),
            SessionInfo(name: "no-key", pid: 104, buildKey: nil),
        ]
        let deleted: Set<pid_t> = [101, 103, 104]
        let names = SessionBuild.outdatedNames(in: sessions, app: app("bbb222")) { deleted.contains($0) }
        #expect(names == ["stale", "no-key"])
    }

    /// Issue 0943 keeps the second cause: a session whose own file is gone
    /// is marked also when its session key is the app's.
    @Test
    func a_session_whose_file_is_gone_is_older_with_the_same_session_key() {
        let sessions = [
            SessionInfo(name: "stale", pid: 101, buildKey: "572598526408001f", sessionKey: "16eb6e21e0573de6"),
            SessionInfo(name: "current", pid: 102, buildKey: "572598526408001f", sessionKey: "16eb6e21e0573de6"),
        ]
        let names = SessionBuild.outdatedNames(
            in: sessions, app: app("da78082e5054a39d", sessionKey: "16eb6e21e0573de6")
        ) { $0 == 101 }
        #expect(names == ["stale"])
    }

    @Test
    func a_session_key_file_reads_one_key() {
        #expect(ServerBuilds.sessionKey(in: "16eb6e21e0573de6\n") == "16eb6e21e0573de6")
        #expect(ServerBuilds.sessionKey(in: "") == nil)
        #expect(ServerBuilds.sessionKey(in: "not a key") == nil)
    }
}
