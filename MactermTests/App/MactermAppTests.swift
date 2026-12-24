import Foundation
@testable import Macterm
import Testing

/// The defaults that `MactermApp.init` registers. The test host runs the
/// app, so its registration domain is the app's.
struct MactermAppTests {
    private var registered: [String: Any] {
        UserDefaults.standard.volatileDomain(forName: UserDefaults.registrationDomain)
    }

    /// The app registers its defaults, so the next test reads the app's
    /// registration domain and not an empty one.
    @Test
    func turns_off_the_press_and_hold_accents() {
        #expect(registered["ApplePressAndHoldEnabled"] as? Bool == false)
    }

    /// A shorter tooltip delay, or none, made a `.help` text show at only
    /// every second pointing, or at none (issue 1198).
    @Test
    func registers_a_tooltip_delay_of_1500_ms() {
        #expect(registered["NSInitialToolTipDelay"] as? Int == 1500)
    }
}
