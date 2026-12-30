import Foundation
@testable import Macterm
import Testing

struct ServerInstallNoticeTests {
    typealias Code = ServerInstallNotice.Code

    @Test(arguments: [
        (Code.noHome, "Macterm cannot make its folder in ~/.local on the host."),
        (.badBuildKey, "This build of Macterm has no server for hosts."),
        (.copyFailed, "The copy to the host failed."),
        (.checksum, "The copy on the host is damaged. Try again."),
        (.build, "The copied server does not run on the host."),
        (.moveFailed, "The host cannot move the server into its folder."),
        (.notThere, "The host has no server that it can run."),
        (.stopped, "The install stopped before its end. Try again."),
        (.unreadableBuild, "Macterm cannot read the server in its own app."),
    ])
    func each_code_has_a_sentence_and_its_description_keeps_the_code(code: Code, sentence: String) {
        let failure = RemoteServers.Failure.installFailed(code.rawValue)
        #expect(ServerInstallNotice.sentence(for: failure) == sentence)
        #expect(failure.description.hasSuffix(code.rawValue))
    }

    /// A new reason in the script needs a case here.
    @Test
    func the_codes_are_the_reasons_of_the_install_script() throws {
        let script = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../server/host/install.sh").standardizedFileURL
        let reasons = try String(contentsOf: script, encoding: .utf8)
            .matches(of: /echo "macterm-host ([^"]+)" >&2/).map { String($0.1) }
        #expect(Set(reasons) == Set(Set(Code.allCases).subtracting(Code.own).map(\.rawValue)))
    }

    @Test(arguments: [
        (RemoteServers.Failure.noWritableHome, "Macterm cannot write to the home folder on the host."),
        (.notBundled, "This build of Macterm has no server for hosts."),
        (.unsupported(system: "FreeBSD", machine: "amd64"), "Macterm has no server for FreeBSD amd64."),
        (.noBuild("aarch64-linux-musl"), "Macterm has no server for aarch64-linux-musl."),
        (.attachFailed("x"), "The server on the host did not answer."),
        (.windowsHost, "Macterm does not support Windows hosts."),
        (.installFailed("sh: No command allowed"), "The host answered: sh: No command allowed"),
        (.appTooOld(needsLevel: 9), "The server on the host needs a newer version of Macterm."),
        (.serverTooOld(level: 1), "The server on the host is too old for this version of Macterm."),
    ])
    func each_other_failure_has_a_sentence(failure: RemoteServers.Failure, sentence: String) {
        #expect(ServerInstallNotice.sentence(for: failure) == sentence)
    }

    @Test
    func an_answer_of_the_user_is_no_failure() {
        #expect(ServerInstallNotice.sentence(for: RemoteServers.Failure.declined) == nil)
        #expect(ServerInstallNotice.sentence(for: SSHConnections.Failure.cancelled) == nil)
    }

    @Test(arguments: [
        (SSHConnections.Failure.loginFailed("Permission denied"), "ssh cannot log in to the host."),
        (.invalidDestination("-x"), "-x is not a valid ssh host."),
        (.controlPathTooLong("/x"), "Macterm cannot start ssh."),
        (.cannotStart("x"), "Macterm cannot start ssh."),
        (.configUnreadable("x"), "ssh cannot read its config file."),
        (.notConnected, "There is no connection to the host."),
    ])
    func each_failure_of_ssh_has_a_sentence(failure: SSHConnections.Failure, sentence: String) {
        #expect(ServerInstallNotice.sentence(for: failure) == sentence)
    }

    /// A lost link is no answer of the host, so the host does not count as
    /// one that runs plain shells.
    @Test
    func a_lost_link_stops_the_install() {
        #expect(RemoteServers.installReason(status: 255, text: "Connection closed") == Code.stopped.rawValue)
        #expect(RemoteServers.installReason(status: -1, text: "") == Code.stopped.rawValue)
        #expect(RemoteServers.installReason(status: 4, text: "no-home") == "no-home")
        #expect(!RemoteServers.Failure.installFailed(Code.stopped.rawValue).keepsLogin)
        #expect(!RemoteServers.Failure.attachFailed("").keepsLogin && !RemoteServers.Failure.windowsHost.keepsLogin)
        #expect(RemoteServers.Failure.installFailed("no-home").keepsLogin)
    }
}
