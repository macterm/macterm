import AppKit
@testable import Macterm
import Testing

@MainActor
struct CardRunGateTests {
    @Test
    func a_card_with_no_window_does_not_run() {
        #expect(!CardRunGate.isOpen(nil))
    }

    @Test
    func the_gate_opens_after_activation_or_an_occlusion_change() {
        #expect(CardRunGate.openingNotifications.contains(NSApplication.didBecomeActiveNotification))
        #expect(CardRunGate.openingNotifications.contains(NSWindow.didChangeOcclusionStateNotification))
    }
}
