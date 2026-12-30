import Foundation
@testable import Macterm
import Testing

@MainActor
struct PlainShellTests {
    /// The child has the size at its start, and hears of each change.
    @Test
    func the_child_gets_the_first_size_and_each_resize() async throws {
        let host = RecordingPaneHost(grid: PaneGrid(cols: 91, rows: 31))
        // perl never opens the tty by itself, as ssh does not, so only
        // `PlainShell` can make it the controlling tty, which gives SIGWINCH.
        let script = "$| = 1; $SIG{WINCH} = sub { system('stty size') }; system('stty size'); print qq(ready\\n); sleep 1 while 1;"
        let shell = try #require(PlainShell(
            arguments: ["/usr/bin/perl", "-e", script], grid: host.paneGrid(), host: host
        ) { _ in })
        try await host.waitFor { $0.screen.contains("31 91") && $0.screen.contains("ready") }
        shell.sendSize(PaneGrid(cols: 77, rows: 22))
        try await host.waitFor { $0.screen.contains("22 77") }
        shell.terminate()
    }

    /// Issue 1421. When the app ends, also in a crash, the kernel closes its
    /// end of the pty. That hangs up the child only when the pty is the
    /// child's controlling tty. Without it, the ssh stays, and its shell
    /// stays on the host. `stop` closes the app's end and sends no signal.
    @Test
    func the_child_ends_when_the_apps_end_of_the_pty_closes() async throws {
        let host = RecordingPaneHost(grid: PaneGrid(cols: 80, rows: 24))
        let shell = try #require(PlainShell(
            arguments: ["/usr/bin/perl", "-e", "$| = 1; print qq(pid=$$;); sleep 1 while 1;"], grid: host.paneGrid(), host: host
        ) { _ in })
        var screen = ""
        try await host.waitFor {
            screen = $0.screen
            return screen.contains(";")
        }
        let pid = try #require(screen.split(separator: "=").last.flatMap { pid_t($0.prefix { $0.isNumber }) })
        defer { kill(pid, SIGKILL) }
        shell.stop()
        var status: Int32 = 0
        for _ in 0 ..< 250 where waitpid(pid, &status, WNOHANG) == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(status & 0x7F == SIGHUP, "the hang-up ended the child")
    }

    @Test
    func a_program_that_is_not_there_gives_no_shell() {
        let host = RecordingPaneHost(grid: PaneGrid(cols: 80, rows: 24))
        #expect(PlainShell(arguments: ["/nonexistent/ssh"], grid: host.paneGrid(), host: host) { _ in } == nil)
    }

    /// The pty is in canonical mode until ssh sets raw mode, so the kernel
    /// makes a signal of Ctrl-C.
    @Test
    func ctrl_c_before_raw_mode_does_not_end_the_child() async throws {
        let host = RecordingPaneHost(grid: PaneGrid(cols: 80, rows: 24))
        let shell = try #require(PlainShell(
            arguments: ["/usr/bin/perl", "-e", "$| = 1; print qq(ready;); while (<STDIN>) { print qq(got $_) }"],
            grid: host.paneGrid(), host: host
        ) { _ in })
        defer { shell.terminate() }
        try await host.waitFor { $0.screen.contains("ready;") }
        shell.sendInput(Data([0x03, 0x1C]))
        shell.sendInput(Data("line\n".utf8))
        try await host.waitFor { $0.screen.contains("got line") }
    }

    @Test
    func a_signal_that_ends_ssh_is_a_lost_connection() {
        #expect(RemotePaneDriver.connectionStopped(SIGKILL))
        #expect(RemotePaneDriver.connectionStopped(255 << 8))
        #expect(!RemotePaneDriver.connectionStopped(0))
        #expect(!RemotePaneDriver.connectionStopped(130 << 8))
    }
}
