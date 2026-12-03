import Foundation

/// The wire types of `control.sock`, the app's socket for `macterm askpass`
/// (`ControlSocketServer`, `ControlHandler`). `server/src/cli/askpass.zig`
/// writes the same JSON, and `fixtures/askpass.json` holds the cases of the
/// two sides.
///
/// One request for each connection. The client writes one JSON
/// `ControlRequest` line that ends with a newline, and closes its write end.
/// The server writes one `ControlResponse` line and closes.
enum ControlProtocol {
    /// The version of the server's responses.
    static let version = 3

    /// The socket file in the app-support folder (one for each build flavor:
    /// `Macterm/` and `Macterm Debug/`).
    static let socketFilename = "control.sock"

    /// The session of the pane, in each pane's environment, so that
    /// `macterm` in a pane acts on its own pane. A session name stays the
    /// same after a restart; a pane UUID does not.
    static let sessionEnvVar = "MACTERM_SESSION"
}

// MARK: - Request

struct ControlRequest: Codable {
    /// The minimum server version that the request needs. A server refuses a
    /// newer one before it does anything.
    var v: Int
    /// The client makes it. The response has the same id.
    var id: String
    /// `ssh.askpass`.
    var command: String
    var args: ControlArgs?

    init(command: String, args: ControlArgs? = nil) {
        v = 1
        id = UUID().uuidString
        self.command = command
        self.args = args
    }
}

struct ControlArgs: Codable, Equatable {
    /// The text that ssh gave its askpass (`ssh.askpass`).
    var prompt: String?
    /// A yes or no question (`SSH_ASKPASS_PROMPT=confirm`): the answer is
    /// the exit status, not a line.
    var confirm: Bool?
}

// MARK: - Response

struct ControlResponse: Codable {
    var v: Int
    var id: String
    var ok: Bool
    var data: ControlData?
    var error: ControlError?

    static func success(id: String, data: ControlData? = nil) -> ControlResponse {
        ControlResponse(v: ControlProtocol.version, id: id, ok: true, data: data, error: nil)
    }

    static func failure(id: String, error: ControlError) -> ControlResponse {
        ControlResponse(v: ControlProtocol.version, id: id, ok: false, data: nil, error: error)
    }
}

struct ControlError: Codable, Equatable, Error {
    var code: ControlErrorCode
    var message: String
    /// What a person can do about it, for example "launch Macterm first".
    var action: String?
}

enum ControlErrorCode: String, Codable {
    /// The socket is up, but the handler is not attached yet (the app starts).
    case starting
    case unknownCommand = "unknown_command"
    case badRequest = "bad_request"
    /// The peer may not make this request (`ssh.askpass` from a process that
    /// no ssh of Macterm started).
    case denied
    /// The user closed the question with Cancel.
    case cancelled
    case internalError = "internal"
}

struct ControlData: Codable {
    /// The user's answer to an ssh prompt (`ssh.askpass`). It goes only to an
    /// askpass that an ssh of Macterm started.
    var askpass: ControlAskpassReply?
}

struct ControlAskpassReply: Codable, Equatable {
    /// The line that askpass prints. Empty for a `confirm` prompt, which ssh
    /// reads from the exit status.
    var answer: String
}

// MARK: - Codec

extension ControlProtocol {
    static func encode(_ request: ControlRequest) throws -> Data {
        var data = try JSONEncoder().encode(request)
        data.append(0x0A)
        return data
    }

    static func encode(_ response: ControlResponse) -> Data {
        // A response that does not encode is a bug. The client still gets
        // valid JSON.
        if var data = try? JSONEncoder().encode(response) {
            data.append(0x0A)
            return data
        }
        let fallback = #"{"v":1,"id":"","ok":false,"error":{"code":"internal","message":"response encoding failed"}}"#
        return Data((fallback + "\n").utf8)
    }

    static func decodeRequest(_ data: Data) throws -> ControlRequest {
        try JSONDecoder().decode(ControlRequest.self, from: trimmed(data))
    }

    static func decodeResponse(_ data: Data) throws -> ControlResponse {
        try JSONDecoder().decode(ControlResponse.self, from: trimmed(data))
    }

    /// Remove the newline at the end (and other white space) before decoding.
    private static func trimmed(_ data: Data) -> Data {
        var slice = data[...]
        while let last = slice.last, last == 0x0A || last == 0x0D || last == 0x20 {
            slice = slice.dropLast()
        }
        return Data(slice)
    }
}
