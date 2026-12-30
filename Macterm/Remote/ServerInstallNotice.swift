import Foundation

/// Why the install of the server on a host failed, in the user's language,
/// for a notice. The subtitle of a toast has one line, so each text is one
/// short text. The log has the code or the text of the host
/// (`RemoteServers.Failure.description`).
enum ServerInstallNotice {
    /// The reasons that `server/host/install.sh` writes after
    /// `HostCheck.marker`. `ServerInstallNoticeTests` compares them with the
    /// script. The last three are the app's own.
    enum Code: String, CaseIterable {
        case noHome = "no-home"
        case badBuildKey = "bad build key"
        case copyFailed = "the copy failed"
        case checksum = "the checksum does not match"
        case build = "the build does not match"
        case moveFailed = "the move failed"
        /// The script said that it installed the server, and the next check
        /// found none that it can run.
        case notThere = "the server is not there after the install"
        /// The link or the script ended with no reason, or the time ran out.
        case stopped = "the install stopped"
        /// The app cannot read the build in its own bundle.
        case unreadableBuild = "the build in the app does not read"

        /// The codes that the script does not write.
        static let own: Set<Code> = [.notThere, .stopped, .unreadableBuild]

        var sentence: String {
            switch self {
            case .noHome: String(localized: "Macterm cannot make its folder in ~/.local on the host.")
            case .badBuildKey: ServerInstallNotice.noServerInApp
            case .copyFailed: String(localized: "The copy to the host failed.")
            case .checksum: String(localized: "The copy on the host is damaged. Try again.")
            case .build: String(localized: "The copied server does not run on the host.")
            case .moveFailed: String(localized: "The host cannot move the server into its folder.")
            case .notThere: String(localized: "The host has no server that it can run.")
            case .stopped: String(localized: "The install stopped before its end. Try again.")
            case .unreadableBuild: String(localized: "Macterm cannot read the server in its own app.")
            }
        }
    }

    private static var noServerInApp: String { String(localized: "This build of Macterm has no server for hosts.") }

    static func title(on destination: String) -> String {
        String(localized: "Macterm cannot install its server on \(destination)")
    }

    /// nil for an answer of the user (No to the install, Cancel in the
    /// login): that is not a failure (issue 1414).
    static func sentence(for error: Error) -> String? {
        switch error {
        case let failure as RemoteServers.Failure: sentence(for: failure)
        case let failure as SSHConnections.Failure: sentence(for: failure)
        default: Code.stopped.sentence
        }
    }

    private static func sentence(for failure: RemoteServers.Failure) -> String? {
        switch failure {
        case .declined: nil
        case .notBundled: noServerInApp
        case .notInstalled: Code.notThere.sentence
        case .noWritableHome: String(localized: "Macterm cannot write to the home folder on the host.")
        case let .unsupported(system, machine): String(localized: "Macterm has no server for \("\(system) \(machine)").")
        case let .noBuild(target): String(localized: "Macterm has no server for \(target).")
        case .attachFailed: String(localized: "The server on the host did not answer.")
        case .windowsHost: String(localized: "Macterm does not support Windows hosts.")
        case let .installFailed(reason):
            Code(rawValue: reason)?.sentence ?? String(localized: "The host answered: \(reason)")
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
        case .loginFailed: String(localized: "ssh cannot log in to the host.")
        case .notConnected: String(localized: "There is no connection to the host.")
        }
    }
}
