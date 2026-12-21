import AppKit
@testable import Macterm
import Testing

@MainActor
struct CardRunGateTests {
    @Test
    func a_card_with_no_window_does_not_run() {
        #expect(!CardRunGate.isOpen(nil))
    }
}
