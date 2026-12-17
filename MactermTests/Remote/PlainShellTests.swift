import Foundation
@testable import Macterm
import Testing

@MainActor
struct PlainShellTests {
    /// The child has the size at its start, and hears of each change.
    @Test
    func the_child_gets_the_first_size_and_each_resize() async throws {
        let host = RecordingPaneHost(grid: PaneGrid(cols: 91, rows: 31))
        // perl never opens the tty by itself, as ssh does not. A shell opens
        // it, which makes it the controlling tty and hides a lost SIGWINCH.
        let script = "$| = 1; $SIG{WINCH} = sub { system('stty size') }; system('stty size'); print qq(ready\\n); sleep 1 while 1;"
        let shell = try #require(PlainShell(
            arguments: ["/usr/bin/perl", "-e", script], grid: host.paneGrid(), host: host
        ) { _ in })
        try await host.waitFor { $0.screen.contains("31 91") && $0.screen.contains("ready") }
        shell.sendSize(PaneGrid(cols: 77, rows: 22))
        try await host.waitFor { $0.screen.contains("22 77") }
        shell.terminate()
    }
}
