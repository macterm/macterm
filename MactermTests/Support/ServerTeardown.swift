import Foundation
@testable import Macterm

extension LocalServer {
    /// Ends each session of this server and then the server, for a test that
    /// runs a server in a folder of its own (issue 1506).
    ///
    /// One list and one kill of each session is not sufficient. A create that
    /// a test started (a driver, a connect of a host) can be in progress at
    /// the list, and its session then starts after it. A session does not end
    /// with its server. So this kills until two lists with 100 ms between
    /// them are empty, and after the exit it looks for a session socket in
    /// the folder that answers. A new server finds such a session
    /// (`registry.discover`), and the next round ends it.
    ///
    /// The work runs in a task of its own, because a test that hit its time
    /// limit is cancelled, and a request of a cancelled task is not sent.
    func endSessionsAndServer() async {
        let server = self
        await Task { await server.endAll() }.value
    }

    private func endAll() async {
        for _ in 0 ..< 5 {
            let connection: ServerConnection
            if let open = try? ServerConnection.connect(path: socketPath) {
                connection = open
            } else {
                guard await liveSessionSocketAppears() else { return }
                guard let started = try? await connect() else { return }
                connection = started
            }
            var empty = 0
            for _ in 0 ..< 50 where empty < 2 {
                let sessions = await (try? connection.call(MactermProtocol.SessionList.self, .init()).sessions) ?? []
                empty = sessions.isEmpty ? empty + 1 : 0
                for session in sessions {
                    _ = try? await connection.call(MactermProtocol.SessionKill.self, .init(id: session.id))
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            _ = try? await connection.call(MactermProtocol.ServerExit.self, .init())
            connection.close()
        }
    }

    /// A socket of a session in the folder that takes a connection, within
    /// 1 s: the server spawned each session before it answered the exit, and
    /// a session binds its socket soon after its start.
    private func liveSessionSocketAppears() async -> Bool {
        for _ in 0 ..< 10 {
            if liveSessionSocket() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    private func liveSessionSocket() -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.contains { name in
            guard name != Self.socketName,
                  let fd = try? ServerConnection.connectSocket(path: directory.appending(path: name).path)
            else { return false }
            close(fd)
            return true
        }
    }
}
