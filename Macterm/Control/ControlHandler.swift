import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "ControlHandler")

/// Answers the one request that `control.sock` still takes: `ssh.askpass`
/// from `macterm askpass`. The CLI's other verbs go to the server, and the
/// server relays the app actions to `AppActions` (design/011).
@MainActor
final class ControlHandler {
    /// Data-level entry point for `ControlSocketServer`: decode, dispatch,
    /// encode. It never throws: each failure is an error response.
    /// `peerPID`: the process that sent the request, from the socket
    /// (`ControlSocketServer.peerPID`).
    func handle(_ raw: Data, peerPID: pid_t? = nil) async -> Data {
        let request: ControlRequest
        do {
            request = try ControlProtocol.decodeRequest(raw)
        } catch {
            return ControlProtocol.encode(.failure(
                id: "",
                error: ControlError(code: .badRequest, message: "undecodable request: \(EnglishErrorText.describe(error))")
            ))
        }
        return await ControlProtocol.encode(handle(request, peerPID: peerPID))
    }

    func handle(_ request: ControlRequest, peerPID: pid_t? = nil) async -> ControlResponse {
        guard request.command == "ssh.askpass" else {
            return .failure(id: request.id, error: ControlError(
                code: .unknownCommand,
                message: "unknown command \"\(request.command)\"",
                action: "use `macterm api call` for the methods of the server"
            ))
        }
        do {
            return try await .success(id: request.id, data: sshAskpass(request.args ?? ControlArgs(), peerPID: peerPID))
        } catch let error as ControlError {
            return .failure(id: request.id, error: error)
        } catch {
            return .failure(id: request.id, error: ControlError(code: .internalError, message: EnglishErrorText.describe(error)))
        }
    }

    /// `macterm askpass`: ask the user what an ssh master's login asks. The
    /// answer goes only to a process under the ssh of a login of Macterm
    /// (`SSHConnections.askpassOwner(forPeer:)`, design/006 §4). Any other
    /// process of the user could otherwise pose as askpass and get a saved
    /// password.
    func sshAskpass(_ args: ControlArgs, peerPID: pid_t?) async throws -> ControlData {
        guard let peerPID, let owner = SSHConnections.shared.askpassOwner(forPeer: peerPID) else {
            logger.warning("askpass refused: pid \(peerPID ?? 0, privacy: .public) is not a child of an ssh of Macterm")
            throw ControlError(code: .denied, message: "this askpass was not started by an ssh of Macterm")
        }
        let prompt = args.prompt ?? ""
        let request = SSHPrompt.Request(
            host: owner.host,
            prompt: prompt,
            kind: .of(prompt: prompt, confirm: args.confirm == true),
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
            throw ControlError(code: .cancelled, message: "the login was cancelled")
        }
        return ControlData(askpass: ControlAskpassReply(answer: text))
    }
}
