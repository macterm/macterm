import Foundation
@testable import Macterm
import Testing

@MainActor
struct V1HostSessionsTests {
    private static func pane(_ path: String, _ name: String?) -> SplitNodeSnapshot {
        .pane(PaneSnapshot(id: UUID(), projectPath: path, sessionName: name))
    }

    private static func tab(_ root: SplitNodeSnapshot) -> TabSnapshot {
        TabSnapshot(id: UUID(), customTitle: nil, focusedPaneID: nil, splitRoot: root)
    }

    private static func split(_ first: SplitNodeSnapshot, _ second: SplitNodeSnapshot) -> SplitNodeSnapshot {
        .split(SplitBranchSnapshot(direction: .horizontal, ratio: 0.5, first: first, second: second))
    }

    @Test
    func only_the_named_sessions_of_remote_panes_count_grouped_by_host() {
        var loaded = V1TabsStore.Loaded()
        loaded.workspaces = [
            V1ProjectTabs(projectID: UUID(), activeTabID: nil, tabs: [
                Self.tab(Self.split(Self.pane("box:~/api", "macterm-api-1"), Self.pane("box:~/api", "macterm-api-2"))),
                Self.tab(Self.pane("/Users/me/local", "macterm-local-1")),
            ]),
            V1ProjectTabs(projectID: UUID(), activeTabID: nil, tabs: [
                Self.tab(Self.pane("bob@web:/srv", "macterm-srv-1")),
                // A name that is not one plain word, and a pane with no name.
                Self.tab(Self.split(Self.pane("box:~/api", "bad name;rm"), Self.pane("box:~/api", nil))),
            ]),
        ]
        loaded.pinned = [PinnedTabSnapshot(
            id: UUID(),
            declaration: LayoutTab(layout: .pane(LayoutPane(cwd: "~/api"))),
            originProjectID: nil,
            live: Self.tab(Self.pane("box:~/api", "macterm-api-1"))
        )]
        loaded.quickTerminal = Self.tab(Self.pane("box:/etc", "macterm-quick-1"))

        let hosts = V1HostSessions.hosts(in: loaded, zmxPaths: ["bob@web:/srv": "~/bin/zmx"])
        #expect(hosts == [
            .init(destination: "box", zmxPath: nil, names: ["macterm-api-1", "macterm-api-2", "macterm-quick-1"]),
            .init(destination: "bob@web", zmxPath: "~/bin/zmx", names: ["macterm-srv-1"]),
        ])
    }

    @Test
    func a_fresh_install_has_no_host_sessions() {
        #expect(V1HostSessions.hosts(in: V1TabsStore.Loaded(), zmxPaths: [:]).isEmpty)
    }

    @Test
    func the_zmx_path_of_each_project_comes_from_projects_json() throws {
        let url = TestModel.folder("v1").appending(path: "projects.json")
        // A row with no path is skipped, and the others still count.
        let rows = #"[{"id":"\#(UUID())","name":"a","path":"box:~/api","zmxPath":" /opt/zmx "},"#
            + #"{"id":"\#(UUID())","name":"b","path":"web:/srv"},{"zmxPath":"/x"}]"#
        try Data(rows.utf8).write(to: url)
        #expect(V1HostSessions.zmxPaths(projectsURL: url) == ["box:~/api": "/opt/zmx"])
        #expect(V1HostSessions.zmxPaths(projectsURL: url.deletingLastPathComponent().appending(path: "none.json")).isEmpty)
    }

    /// A home folder with a fake `zmx` in `~/bin` (on the PATH that the
    /// script adds) and one in a folder with a space. Each logs its
    /// arguments.
    @MainActor
    private struct Home {
        let url: URL

        init() throws {
            let physical = try #require(realpath(TestModel.folder("v1host").path, nil))
            defer { free(physical) }
            url = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            for (folder, log) in [("bin", "path.log"), ("my tools", "custom.log")] {
                let dir = url.appending(path: folder, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let zmx = dir.appending(path: "zmx").path
                try "#!/bin/sh\necho \"$*\" >> \"$HOME/\(log)\"\n".write(toFile: zmx, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: zmx)
            }
        }

        func log(_ name: String) -> String {
            (try? String(contentsOf: url.appending(path: name), encoding: .utf8)) ?? ""
        }

        /// Runs `command` as sshd does with no server: through the login shell.
        func run(_ loginShell: String, _ command: String) throws -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: loginShell)
            process.arguments = ["-c", command]
            process.environment = ["HOME": url.path, "PATH": "/usr/bin:/bin", "TERM": "dumb"]
            process.currentDirectoryURL = url
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
    }

    /// The kills run in the background: wait for the lines of `log`.
    private func lines(_ home: Home, _ log: String, count: Int) async throws -> Set<String> {
        let deadline = Date().addingTimeInterval(5)
        var lines: [String] = []
        repeat {
            lines = home.log(log).split(separator: "\n").map(String.init)
            if lines.count >= count { break }
            try await Task.sleep(for: .milliseconds(20))
        } while Date() < deadline
        return Set(lines)
    }

    @Test(arguments: ["/bin/sh", "/bin/csh"])
    func the_end_command_kills_each_name_with_the_hosts_zmx(_ loginShell: String) async throws {
        let home = try Home()
        let onPath = try #require(V1HostSessions.endCommand(.init(destination: "box", names: ["macterm-a-1", "macterm-b-2"])))
        #expect(try home.run(loginShell, onPath) == 0)
        #expect(try await lines(home, "path.log", count: 2) == ["kill macterm-a-1", "kill macterm-b-2"])

        let custom = try #require(V1HostSessions.endCommand(.init(destination: "box", zmxPath: "~/my tools/zmx", names: ["macterm-c-3"])))
        #expect(try home.run(loginShell, custom) == 0)
        #expect(try await lines(home, "custom.log", count: 1) == ["kill macterm-c-3"])
    }

    @Test
    func the_end_command_succeeds_on_a_host_with_no_zmx() throws {
        let home = try Home()
        let command = try #require(V1HostSessions.endCommand(.init(
            destination: "box",
            zmxPath: "/nonexistent/zmx",
            names: ["macterm-a-1"]
        )))
        #expect(try home.run("/bin/sh", command) == 0)
    }

    @Test
    func an_unsafe_name_sends_nothing() {
        #expect(V1HostSessions.endCommand(.init(destination: "box", names: ["a'b"])) == nil)
    }

    @Test
    func only_a_name_that_v1_made_counts() {
        #expect(V1HostSessions.isV1Name("macterm-api-0a1b2c3d4e5f"))
        #expect(!V1HostSessions.isV1Name("-x"))
        #expect(!V1HostSessions.isV1Name("work"))
        #expect(!V1HostSessions.isV1Name("macterm-a b"))
    }

    @Test
    func each_host_runs_once_in_order_and_a_failure_does_not_stop_the_next() async {
        let calls = LockedBox<[String]>([])
        struct Refused: Error {}
        let failed = await V1HostSessions.end(
            [
                .init(destination: "box", names: ["macterm-a-1"]),
                .init(destination: "web", names: ["macterm-b-1"]),
                .init(destination: "db", names: ["macterm-c-1"]),
            ],
            run: { destination, _ in
                calls.mutate { $0.append(destination) }
                if destination == "box" { throw Refused() }
                return destination == "db" ? 255 : 0
            }
        )
        #expect(calls.value == ["box", "web", "db"])
        #expect(failed == ["box", "db"])
    }
}
