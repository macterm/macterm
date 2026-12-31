@testable import Macterm
import Testing

/// The permission policy as a pure function: no alert.
@MainActor
struct IntentPermissionTests {
    @Test
    func asks_once_then_replays_the_answer() {
        #expect(IntentPermission.decide(recorded: nil, isHarnessRun: false) == .ask)
        #expect(IntentPermission.decide(recorded: true, isHarnessRun: false) == .allow)
        #expect(IntentPermission.decide(recorded: false, isHarnessRun: false) == .deny)
    }

    /// Nobody is at the keyboard of a harness run, so the alert would block it.
    @Test
    func a_harness_run_allows_without_a_modal() {
        #expect(IntentPermission.decide(recorded: nil, isHarnessRun: true) == .allow)
    }
}

/// The gate's own bookkeeping: it asks once per launch and remembers.
///
/// Serialized because `IntentPermissionGate.shared` is a singleton and
/// swift-testing runs suites in parallel.
@Suite(.serialized)
@MainActor
struct IntentPermissionGateTests {
    @Test
    func an_ask_is_put_up_once_and_the_answer_is_reused() throws {
        let gate = IntentPermissionGate.shared
        defer { gate.resetForTesting() }
        gate.resetForTesting()
        var asked = 0
        gate.presentAlert = {
            asked += 1
            return true
        }

        try gate.authorize()
        try gate.authorize()

        #expect(asked == 1)
    }

    /// Ghostty remembers only an Allow. Macterm remembers both answers, so it
    /// does not ask again in the same launch.
    @Test
    func a_refused_ask_denies_every_later_intent_in_the_run() {
        let gate = IntentPermissionGate.shared
        defer { gate.resetForTesting() }
        gate.resetForTesting()
        var asked = 0
        gate.presentAlert = {
            asked += 1
            return false
        }

        #expect(throws: MactermIntentError.self) { try gate.authorize() }
        #expect(throws: MactermIntentError.self) { try gate.authorize() }
        #expect(asked == 1)
    }
}
