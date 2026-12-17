import Foundation
@testable import Macterm
import Testing

struct V1ClientTests {
    /// Lines as `zmx list` of 0.8.1 prints them.
    private let list = """
      name=macterm-a-1\tpid=8867\tclients=1\tcreated=1797428062\tcwd=file://mac.local/tmp\tcmd=/bin/sh
    → name=macterm-a-12\tpid=42\tclients=0\tcreated=1797428062
      name=macterm-b\terr=ConnectionRefused\tstatus=cleaning up

    """

    @Test
    func the_list_gives_the_shell_of_a_live_session() {
        #expect(V1Client.presence(of: "macterm-a-1", inList: list) == .live(shellPID: 8867))
        #expect(V1Client.presence(of: "macterm-a-12", inList: list) == .live(shellPID: 42))
    }

    @Test
    func a_name_that_the_list_does_not_have_is_gone() {
        #expect(V1Client.presence(of: "macterm-a", inList: list) == .gone)
        #expect(V1Client.presence(of: "macterm-a-1", inList: "") == .gone)
    }

    @Test
    func a_session_that_does_not_answer_is_unknown() {
        #expect(V1Client.presence(of: "macterm-b", inList: list) == .unknown)
    }

    @Test
    func a_client_that_does_not_start_is_unknown() async {
        let client = V1Client(executable: "/nonexistent/macterm-v1", directory: "/tmp")
        #expect(await client.presence(of: "macterm-a") == .unknown)
    }

    @Test
    func the_environment_names_the_folder_and_no_session() {
        let environment = V1Client(executable: "/x", directory: "/tmp/z").environment
        #expect(environment.filter { $0.key.hasPrefix("ZMX_") } == ["ZMX_DIR": "/tmp/z"])
    }

    // MARK: - The foreground filter

    private let shell = SessionForeground(comm: "/bin/zsh", isIdle: true, isShell: true, command: "-zsh")
    private let hook = SessionForeground(comm: "/opt/starship", isIdle: false, isShell: false, command: "starship prompt")
    private let program = SessionForeground(comm: "/usr/bin/vim", isIdle: false, isShell: false, command: "vim")

    @Test
    func a_program_counts_after_two_reads_and_a_shell_at_once() {
        var filter = V1ForegroundFilter()
        #expect(filter.accept(shell) == shell)
        #expect(filter.accept(shell) == nil)
        #expect(filter.accept(program) == nil)
        #expect(filter.accept(program) == program)
        #expect(filter.accept(shell) == shell)
    }

    @Test
    func the_first_read_counts_at_once() {
        var filter = V1ForegroundFilter()
        #expect(filter.accept(program) == program)
    }

    @Test
    func a_prompt_hook_between_two_reads_of_the_shell_does_not_count() {
        var filter = V1ForegroundFilter()
        _ = filter.accept(shell)
        #expect(filter.accept(hook) == nil)
        #expect(filter.accept(shell) == nil)
        #expect(filter.accept(hook) == nil, "the reads must be in a row")
    }
}
