import AppKit
@testable import Macterm
import Testing

/// The view of a file on a host. The host is the bundled server in a folder
/// of its own on this Mac, reached with no ssh.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct MarkdownRemoteViewTests {
    @MainActor
    private final class Host {
        let root: URL
        let hosts: RemoteHosts
        let server: LocalServer
        /// The `prompts` of each connect.
        private(set) var connects: [Bool] = []
        var isPlain = false
        var fails = false
        /// A connect waits while this is true.
        var holds = false

        var host: RemoteHost { hosts.host("box") }

        init() throws {
            root = URL(filePath: "/tmp/mt-\(UInt32.random(in: 0 ... .max))", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            var server = try #require(LocalServer.bundled, "bin/macterm missing from the built bundle. Run `mise run setup`.")
            server.directory = root.appending(path: "run", directoryHint: .isDirectory)
            server.stateDirectory = root.appending(path: "state", directoryHint: .isDirectory)
            self.server = server
            var configuration = RemoteHosts.Configuration(key: "k", declines: .memory())
            configuration.hostDidConnect = { _ in }
            configuration.hostLost = { _ in }
            hosts = RemoteHosts(connections: .shared, servers: .shared, configuration: configuration)
            hosts.configuration.open = { [weak self] _, prompts, _ in
                guard let self else { throw CancellationError() }
                return try await open(prompts)
            }
        }

        private func open(_ prompts: Bool) async throws -> RemoteHost.Opened {
            connects.append(prompts)
            while holds {
                try await Task.sleep(for: .milliseconds(20))
            }
            if fails { throw RemoteServers.Failure.attachFailed("fake") }
            if isPlain { return .plain(.init(controlPath: "/nowhere", isUsersOwn: false)) }
            return try await .link(.init(connection: server.connect(), process: nil, installed: false, commands: 1))
        }

        func write(_ text: String, _ name: String = "a.md") throws -> URL {
            let url = root.appending(path: name)
            try Data(text.utf8).write(to: url)
            return remote(url)
        }

        func remote(_ url: URL) -> URL {
            RemoteFile(destination: "box", path: url.path(percentEncoded: false)).url
        }

        func stop() async {
            holds = false
            host.drop()
            if let connection = try? ServerConnection.connect(path: server.socketPath) {
                _ = try? await connection.call(MactermProtocol.ServerExit.self, .init())
                connection.close()
            }
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func withHost(_ body: (Host) async throws -> Void) async throws {
        let host = try Host()
        do {
            try await body(host)
        } catch {
            await host.stop()
            throw error
        }
        await host.stop()
    }

    private func until(_ condition: () -> Bool) async throws {
        #expect(try await MarkdownMediaTests.poll(condition))
    }

    private func text(_ view: MarkdownView) -> String? {
        if case let .text(text) = view.content { text } else { nil }
    }

    @Test
    func a_connected_host_gives_the_text() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            let view = try MarkdownView(url: host.write("# A"), hosts: host.hosts)
            await view.waitForLoad()
            #expect(text(view) == "# A")
            #expect(view.textView.string.contains("A"))
        }
    }

    /// As after a quit: the view never connects by itself, and reads when a
    /// pane of the host does.
    @Test
    func with_no_connection_it_waits_and_reads_when_the_host_connects() async throws {
        try await withHost { host in
            let view = try MarkdownView(url: host.write("# A"), hosts: host.hosts)
            #expect(view.content == .notConnected)
            try await Task.sleep(for: .milliseconds(100))
            #expect(host.connects.isEmpty)
            await host.host.connectAsking()
            try await until { text(view) == "# A" }
        }
    }

    @Test
    func connect_can_ask_and_a_failed_one_shows_the_state_again() async throws {
        try await withHost { host in
            let view = try MarkdownView(url: host.write("# A"), hosts: host.hosts)
            host.fails = true
            host.holds = true
            view.connect()
            try await until { view.showsSpinner }
            #expect(host.connects == [true])
            host.holds = false
            try await until { !view.showsSpinner }
            #expect(view.content == .notConnected)
            host.fails = false
            view.connect()
            try await until { text(view) == "# A" }
        }
    }

    @Test
    func a_host_with_no_server_says_so() async throws {
        try await withHost { host in
            host.isPlain = true
            await host.host.connectAsking()
            let view = try MarkdownView(url: host.write("# A"), hosts: host.hosts)
            #expect(view.content == .needsServer)
        }
    }

    @Test
    func a_change_shows_only_after_reload_and_keeps_the_place() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            let long = (0 ..< 300).map { "Paragraph \($0)." }.joined(separator: "\n\n")
            let view = try MarkdownView(url: host.write(long), hosts: host.hosts)
            await view.waitForLoad()
            let place = (view.textView.string as NSString).range(of: "Paragraph 200.").location
            view.textView.scroll(toCharacter: place, offset: 0)
            let shown = view.textView.firstVisible.index
            #expect(shown > 0)
            _ = try host.write(long + "\n\nEnd")
            try await Task.sleep(for: .milliseconds(300))
            #expect(text(view) == long)
            view.reload()
            await view.waitForLoad()
            #expect(text(view) == long + "\n\nEnd")
            #expect(view.textView.firstVisible.index == shown)
        }
    }

    @Test
    func reload_on_a_lost_host_keeps_the_text_and_its_place_while_macterm_tries() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            let long = (0 ..< 300).map { "Paragraph \($0)." }.joined(separator: "\n\n")
            let view = try MarkdownView(url: host.write(long), hosts: host.hosts)
            await view.waitForLoad()
            host.host.drop()
            try await Task.sleep(for: .milliseconds(100))
            #expect(text(view) == long)
            _ = try host.write(long + "\n\nEnd")

            host.fails = true
            host.holds = true
            view.reload()
            try await until { host.connects == [true, true] }
            // The pill reads this.
            #expect(host.host.isReconnectingFiles)
            // Longer than the delay of the spinner.
            try await Task.sleep(for: .milliseconds(400))
            #expect(text(view) == long && !view.showsSpinner)
            host.holds = false
            try await until { !host.host.state.isTrying }
            try await Task.sleep(for: .milliseconds(100))
            #expect(text(view) == long)
            #expect(host.host.connectionEnded)

            // The user reads on. The new text comes with the connection.
            let place = (view.textView.string as NSString).range(of: "Paragraph 200.").location
            view.textView.scroll(toCharacter: place, offset: 0)
            let shown = view.textView.firstVisible.index
            #expect(shown > 0)
            host.fails = false
            await host.host.connectAsking()
            try await until { text(view) == long + "\n\nEnd" }
            #expect(view.textView.firstVisible.index == shown)
        }
    }

    @Test
    func back_on_a_lost_host_keeps_the_page_and_back_until_the_other_page_is_read() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            let second = try host.write("# B", "b.md")
            let first = try host.write("[b](b.md)")
            let view = MarkdownView(url: first, hosts: host.hosts)
            await view.waitForLoad()
            view.follow(MarkdownLink("b.md", from: view.url))
            await view.waitForLoad()
            var visited: [URL] = []
            view.onNavigate = { visited.append(view.url) }
            host.host.drop()

            host.fails = true
            view.goBack()
            #expect(text(view) == "# B")
            try await until { host.connects == [true, true] && !host.host.state.isTrying }
            try await Task.sleep(for: .milliseconds(100))
            #expect(view.url == second && text(view) == "# B")
            #expect(view.canGoBack && !view.canGoForward && visited.isEmpty)

            host.fails = false
            await host.host.connectAsking()
            try await until { view.url == first }
            #expect(text(view) == "[b](b.md)")
            #expect(!view.canGoBack && view.canGoForward && visited == [first])

            host.host.drop()
            host.holds = true
            view.goForward()
            try await until { host.host.state.isTrying }
            #expect(view.url == first && view.canGoForward)
            host.holds = false
            try await until { view.url == second }
            #expect(text(view) == "# B" && view.canGoBack && !view.canGoForward)
        }
    }

    @Test
    func a_link_on_a_lost_host_keeps_the_page_and_reload_ends_the_wait() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            _ = try host.write("# B", "b.md")
            let first = try host.write("[b](b.md)")
            let view = MarkdownView(url: first, hosts: host.hosts)
            await view.waitForLoad()
            host.host.drop()
            host.fails = true
            view.follow(MarkdownLink("b.md", from: view.url))
            try await until { host.connects.count == 2 && !host.host.state.isTrying }
            #expect(view.url == first && text(view) == "[b](b.md)" && !view.canGoBack)
            _ = try host.write("# New")
            host.fails = false
            view.reload()
            try await until { text(view) == "# New" }
            #expect(view.url == first && !view.canGoBack)
        }
    }

    /// Another window or the CLI put the file in the pane: this view waits
    /// for the host and asks nothing.
    @Test
    func a_file_from_the_model_waits_for_a_lost_host_with_no_question() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            let second = try host.write("# B", "b.md")
            let first = try host.write("# A")
            let view = MarkdownView(url: first, hosts: host.hosts)
            await view.waitForLoad()
            host.host.drop()
            view.open(second)
            view.open(second)
            try await Task.sleep(for: .milliseconds(100))
            #expect(text(view) == "# A" && host.connects.count == 1)
            // The model says the first file again.
            view.open(first)
            await host.host.connectAsking()
            try await Task.sleep(for: .milliseconds(200))
            #expect(view.url == first && !view.canGoBack)

            host.host.drop()
            view.open(second)
            await host.host.connectAsking()
            try await until { view.url == second }
            #expect(text(view) == "# B" && view.canGoBack)
        }
    }

    @Test
    func only_a_pane_with_no_text_says_not_connected() async throws {
        try await withHost { host in
            let view = try MarkdownView(url: host.write("# A"), hosts: host.hosts)
            #expect(view.content == .notConnected)
            view.reload()
            #expect(view.content == .notConnected)
            view.connect()
            try await until { text(view) == "# A" }
            // A host that no longer has a server does not take the text.
            host.host.drop()
            host.isPlain = true
            view.reload()
            try await until { host.host.isPlain }
            try await Task.sleep(for: .milliseconds(100))
            #expect(text(view) == "# A")
            // The text of Reload comes when the server is back.
            _ = try host.write("# B")
            host.host.drop()
            host.isPlain = false
            await host.host.connectAsking()
            try await until { text(view) == "# B" }
        }
    }

    /// The state of a file that is not there is also a page to keep.
    @Test
    func back_from_a_missing_file_on_a_lost_host_keeps_back() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            let first = try host.write("[b](b.md)")
            let view = MarkdownView(url: first, hosts: host.hosts)
            await view.waitForLoad()
            view.follow(MarkdownLink("b.md", from: view.url))
            await view.waitForLoad()
            #expect(view.content == .unreadable && view.canGoBack)
            host.host.drop()
            host.fails = true
            host.holds = true
            view.goBack()
            try await until { view.showsSpinner }
            host.holds = false
            try await until { !view.showsSpinner }
            #expect(view.content == .unreadable && view.canGoBack)
            host.fails = false
            await host.host.connectAsking()
            try await until { view.url == first && text(view) != nil }
            #expect(!view.canGoBack)
        }
    }

    @Test
    func a_reload_while_the_host_connects_reads_the_file_after_it() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            let view = try MarkdownView(url: host.write("# A"), hosts: host.hosts)
            await view.waitForLoad()
            host.host.drop()
            host.holds = true
            let connect = Task { await host.host.connectAsking() }
            try await until { host.host.state.isTrying }
            _ = try host.write("# B")
            view.reload()
            #expect(text(view) == "# A")
            host.holds = false
            await connect.value
            try await until { text(view) == "# B" }
        }
    }

    @Test
    func a_file_that_is_not_there_cannot_be_opened() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            let view = MarkdownView(url: host.remote(host.root.appending(path: "no.md")), hosts: host.hosts)
            await view.waitForLoad()
            #expect(view.content == .unreadable)
        }
    }

    @Test
    func a_link_opens_a_file_of_the_host_and_back_returns() async throws {
        try await withHost { host in
            await host.host.connectAsking()
            _ = try host.write("# B", "b.md")
            let first = try host.write("[b](b.md)")
            let view = MarkdownView(url: first, hosts: host.hosts)
            await view.waitForLoad()
            view.follow(MarkdownLink("b.md", from: view.url))
            await view.waitForLoad()
            #expect(text(view) == "# B")
            view.goBack()
            await view.waitForLoad()
            #expect(view.url == first && text(view) == "[b](b.md)")
        }
    }

    @Test
    func images_and_videos_come_from_the_host_also_after_a_lost_connection() async throws {
        try await withHost { host in
            try MarkdownMediaTests.writePNG(host.root.appending(path: "a.png"), size: CGSize(width: 40, height: 20))
            _ = try await MarkdownMediaTests.makeClip(at: host.root.appending(path: "v.mp4"), size: CGSize(width: 64, height: 32))
            await host.host.connectAsking()
            let url = try host.write("![a](a.png)\n\n<video src=\"v.mp4\" loop autoplay></video>\n\n<video src=\"w.webm\"></video>")
            let view = MarkdownView(url: url, hosts: host.hosts)
            await view.waitForLoad()
            host.host.drop()

            let cells = view.textView.mediaCells
            #expect(cells.count == 3)
            @MainActor
            func place() {
                for cell in cells {
                    cell.place(NSRect(x: 0, y: 0, width: 64, height: 32), in: view.textView, isOnScreen: true, reduceMotion: false)
                }
            }
            place()
            try await Task.sleep(for: .milliseconds(200))
            #expect(cells[0].natural == nil && cells[1].natural == nil)
            // No browser can read a file of the host.
            let box = try #require(cells[2].view as? MarkdownVideoBox)
            let buttons = MarkdownMediaTests.parts(of: box).compactMap { $0 as? NSButton }
            #expect(!buttons.isEmpty && !buttons.contains { !$0.isHidden })

            await host.host.connectAsking()
            try await until {
                place()
                return cells[0].natural != nil && cells[1].natural != nil
            }
            #expect(cells[1].natural == CGSize(width: 64, height: 32))
            let player = try #require(cells[1].player)
            try await until {
                place()
                return player.player.currentTime().seconds > 0
            }
        }
    }

    @Test
    func a_host_file_has_no_open_with_default_app() {
        let hosts = RemoteHosts(connections: .shared, servers: .shared, configuration: .init(key: "k", declines: .memory()))
        func titles(_ url: URL) -> [String] {
            MarkdownPaneMenu.make(
                for: MarkdownView(url: url, hosts: hosts), isZoomed: false, onSplit: { _, _ in }, onZoom: {}
            ).items.map(\.title)
        }
        #expect(titles(URL(filePath: "/tmp/a.md")).contains("Open with Default App"))
        let remote = titles(RemoteFile(destination: "box", path: "/tmp/a.md").url)
        #expect(!remote.contains("Open with Default App"))
        #expect(remote.contains("Open in Editor") && remote.contains("Reload"))
    }
}
