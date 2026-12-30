import Foundation
@testable import Macterm
import Testing

struct ServerInstallNoticeTests {
    typealias Code = ServerInstallNotice.Code

    @Test(arguments: [
        (Code.noHome, "Macterm cannot write to the home folder on the host."),
        (.badBuildKey, "This build of Macterm has no server for hosts."),
        (.copyFailed, "The copy failed. The disk of the host can be full."),
        (.checksum, "The copy on the host is damaged. Try again."),
        (.build, "The copied server does not run on the host."),
        (.moveFailed, "The host refused to put the server in its folder."),
        (.notThere, "The server is not on the host after the install."),
    ])
    func each_code_has_a_sentence_and_the_log_keeps_the_code(code: Code, sentence: String) {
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
        #expect(Set(reasons) == Set(Code.allCases.filter { $0 != .notThere }.map(\.rawValue)))
    }

    @Test(arguments: [
        (RemoteServers.Failure.noWritableHome, "Macterm cannot write to the home folder on the host."),
        (.notBundled, "This build of Macterm has no server for hosts."),
        (.unsupported(system: "FreeBSD", machine: "amd64"), "Macterm has no server for FreeBSD amd64."),
        (.noBuild("aarch64-linux-musl"), "Macterm has no server for aarch64-linux-musl."),
        (.attachFailed("x"), "The server on the host did not answer."),
        (.windowsHost, "Macterm does not support Windows hosts."),
        (.installFailed(""), "The install stopped before its end. Try again."),
        (.installFailed("sh: gunzip: not found"), "The host answered: sh: gunzip: not found"),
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
        #expect(ServerInstallNotice.sentence(for: SSHConnections.Failure.loginFailed("Permission denied")) == "The ssh login failed.")
    }
}
