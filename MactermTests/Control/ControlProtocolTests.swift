import Foundation
@testable import Macterm
import Testing

/// The JSON of `control.sock`, which only `macterm askpass` sends.
struct ControlProtocolTests {
    @Test
    func request_roundtrips_with_newline_framing() throws {
        let request = ControlRequest(command: "ssh.askpass", args: ControlArgs(prompt: "Password: ", confirm: true))
        let encoded = try ControlProtocol.encode(request)
        #expect(encoded.last == 0x0A)
        let decoded = try ControlProtocol.decodeRequest(encoded)
        #expect(decoded.id == request.id)
        #expect(decoded.command == "ssh.askpass")
        #expect(decoded.args == ControlArgs(prompt: "Password: ", confirm: true))
        #expect(decoded.v == 1)
    }

    @Test
    func response_roundtrips_success_and_failure() throws {
        let success = ControlResponse.success(id: "abc", data: ControlData(askpass: ControlAskpassReply(answer: "42")))
        let decodedSuccess = try ControlProtocol.decodeResponse(ControlProtocol.encode(success))
        #expect(decodedSuccess.ok)
        #expect(decodedSuccess.id == "abc")
        #expect(decodedSuccess.data?.askpass?.answer == "42")
        #expect(decodedSuccess.error == nil)

        let failure = ControlResponse.failure(id: "def", error: ControlError(code: .denied, message: "nope", action: "look elsewhere"))
        let decodedFailure = try ControlProtocol.decodeResponse(ControlProtocol.encode(failure))
        #expect(!decodedFailure.ok)
        #expect(decodedFailure.error?.code == .denied)
        #expect(decodedFailure.error?.action == "look elsewhere")
    }

    /// Unknown keys are ignored: a newer client against an older app.
    @Test
    func unknown_args_fields_are_ignored() throws {
        let json = #"{"v":1,"id":"x2","command":"ssh.askpass","args":{"future_flag":"yes"}}"#
        let decoded = try ControlProtocol.decodeRequest(Data((json + "\n").utf8))
        #expect(decoded.command == "ssh.askpass")
        #expect(decoded.args == ControlArgs())
    }

    @Test
    func error_codes_use_snake_case_raw_values() {
        #expect(ControlErrorCode.unknownCommand.rawValue == "unknown_command")
        #expect(ControlErrorCode.badRequest.rawValue == "bad_request")
        #expect(ControlErrorCode.internalError.rawValue == "internal")
    }

    @Test
    func decode_tolerates_trailing_whitespace_and_crlf() throws {
        let json = #"{"v":1,"id":"x3","command":"ssh.askpass"}"#
        let decoded = try ControlProtocol.decodeRequest(Data((json + "\r\n").utf8))
        #expect(decoded.command == "ssh.askpass")
    }

    private struct AskpassFixture: Decodable {
        var name: String
        var prompt: String
        var mode: String?
        var response: String?
        var stdout: String
        var stderr: String
        var exit: Int
    }

    @Test
    func askpass_requests_and_replies_match_the_shared_fixtures() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Control
            .deletingLastPathComponent() // MactermTests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("server/src/cli/fixtures/askpass.json")
        let data = try Data(contentsOf: url)
        let cases = try JSONDecoder().decode([AskpassFixture].self, from: data)
        let requests = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]]).map { $0["request"] as? [String: Any] }
        #expect(cases.contains { $0.response != nil })
        for (c, want) in zip(cases, requests) {
            let confirm = c.mode == "confirm"
            if let want {
                // The request of the v1 CLI (`AskpassCommand`), without its id.
                var args = ControlArgs()
                args.prompt = c.prompt
                args.confirm = confirm ? true : nil
                let line = try ControlProtocol.encode(ControlRequest(command: "ssh.askpass", args: args))
                var sent = try #require(JSONSerialization.jsonObject(with: line) as? [String: Any])
                sent["id"] = nil
                #expect(NSDictionary(dictionary: sent).isEqual(to: want), "\(c.name)")
            }
            guard let raw = c.response else { continue }
            let response = try ControlProtocol.decodeResponse(Data(raw.replacingOccurrences(of: "$ID", with: "x").utf8))
            #expect(response.id == "x")
            if c.exit == 0 {
                let answer = try #require(response.data?.askpass?.answer, "\(c.name)")
                #expect(c.stdout == (confirm ? "" : answer + "\n"), "\(c.name)")
            } else {
                #expect(!response.ok, "\(c.name)")
                #expect(c.stderr == "macterm: \(response.error?.message ?? "")\n", "\(c.name)")
            }
        }
    }
}
