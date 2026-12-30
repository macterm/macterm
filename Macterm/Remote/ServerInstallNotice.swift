import Foundation

/// Why the install of the server on a host failed, in the user's language,
/// for a notice. The subtitle of a toast has one line, so each text is one
/// short sentence. The log has the code or the text of the host
/// (`RemoteServers.Failure.description`).
enum ServerInstallNotice {
    /// The reasons that `server/host/install.sh` writes after
    /// `HostCheck.marker`. `ServerInstallNoticeTests` compares them with the
    /// script. `notThere` is the app's own: the script said that it installed
    /// the server, and the next check did not find it.
    enum Code: String, CaseIterable {
        case noHome = "no-home"
        case badBuildKey = "bad build key"
        case copyFailed = "the copy failed"
        case checksum = "the checksum does not match"
        case build = "the build does not match"
        case moveFailed = "the move failed"
        case notThere = "the server is not there after the install"

        var sentence: String {
            switch self {
            case .noHome: ServerInstallNotice.noHome
            case .badBuildKey: ServerInstallNotice.noServerInApp
            case .copyFailed: String(localized: "The copy failed. The disk of the host can be full.")
            case .checksum: String(localized: "The copy on the host is damaged. Try again.")
            case .build: String(localized: "The copied server does not run on the host.")
            case .moveFailed: String(localized: "The host refused to put the server in its folder.")
            case .notThere: String(localized: "The server is not on the host after the install.")
            }
        }
    }

    private static var noHome: String { String(localized: "Macterm cannot write to the home folder on the host.") }
    private static var noServerInApp: String { String(localized: "This build of Macterm has no server for hosts.") }

    /// nil for an answer of the user (No to the install, Cancel in the
    /// login): that is not a failure (issue 1414).
    static func sentence(for error: Error) -> String? {
        switch error {
        case let failure as RemoteServers.Failure: sentence(for: failure)
        case let failure as SSHConnections.Failure: sentence(for: failure)
        default: stopped
        }
    }

    private static var stopped: String { String(localized: "The install stopped before its end. Try again.") }

    private static func sentence(for failure: RemoteServers.Failure) -> String? {
        switch failure {
        case .declined: nil
        case .notBundled: noServerInApp
        case .notInstalled: Code.notThere.sentence
        case .noWritableHome: noHome
        case let .unsupported(system, machine): String(localized: "Macterm has no server for \("\(system) \(machine)").")
        case let .noBuild(target): String(localized: "Macterm has no server for \(target).")
        case .attachFailed: String(localized: "The server on the host did not answer.")
        case .windowsHost: String(localized: "Macterm does not support Windows hosts.")
        case let .installFailed(reason):
            if reason.isEmpty {
                stopped
            } else {
                Code(rawValue: reason)?.sentence ?? String(localized: "The host answered: \(reason)")
            }
        case .appTooOld: String(localized: "The server on the host needs a newer version of Macterm.")
        case .serverTooOld: String(localized: "The server on the host is too old for this version of Macterm.")
        }
    }

    private static func sentence(for failure: SSHConnections.Failure) -> String? {
        switch failure {
        case .cancelled: nil
        case let .invalidDestination(destination): String(localized: "\(destination) is not a valid ssh host.")
        case .controlPathTooLong,
             .cannotStart: String(localized: "Macterm cannot start ssh.")
        case .configUnreadable: String(localized: "ssh cannot read its config file.")
        case .loginFailed: String(localized: "The ssh login failed.")
        case .notConnected: String(localized: "There is no connection to the host.")
        }
    }
}
