import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "AppActions+Askpass")

/// `ssh.askpass`: `macterm _internal askpass` asks the user what an ssh master's login
/// asks, through the local server.
extension AppActions {
    /// The answer goes only to a process under the ssh of a login of Macterm
    /// (`SSHConnections.askpassOwner(forPeer:)`, design/006 §4). Any other
    /// process of the user could otherwise pose as askpass and get a saved
    /// password. `pid` comes from the server, which reads it from its socket
    /// (`app_relay.forwardAskpass`), never from the client.
    func askpass(_ args: MactermProtocol.SshAskpass.Args) async throws -> String {
        let peerPID = args.pid.flatMap { pid_t(exactly: $0) }
        guard let peerPID, let owner = SSHConnections.shared.askpassOwner(forPeer: peerPID) else {
            logger.warning("askpass refused: pid \(peerPID ?? 0, privacy: .public) is not a child of an ssh of Macterm")
            throw Failure(code: "forbidden", message: "this askpass was not started by an ssh of Macterm")
        }
        let request = SSHPrompt.Request(
            host: owner.host,
            prompt: args.prompt,
            kind: .of(prompt: args.prompt, confirm: args.confirm),
            sshPID: owner.pid,
            askerPID: ProcessInspector.parentPID(of: peerPID)
        )
        let answer = await SSHConnections.shared.asking(connectionPID: owner.pid) {
            await SSHLoginPrompts.shared.ask(request)
        }
        guard case let .text(text) = answer else {
            // One Cancel ends the login. Otherwise ssh asks again: the next
            // password try, then the next method.
            SSHConnections.shared.cancelLogin(connectionPID: owner.pid)
            throw Failure(code: "refused", message: "the login was cancelled")
        }
        return text
    }
}
