@testable import Macterm
import Testing

/// `macos-option-as-alt` as libghostty uses it, for the server's `session.key`.
struct MacosOptionAsAltTests {
    @Test
    func a_set_value_is_the_value() {
        #expect(MacosOptionAsAlt.resolve(configValue: "true", layoutID: nil) == .true)
        #expect(MacosOptionAsAlt.resolve(configValue: "false", layoutID: "com.apple.keylayout.US") == .false)
        #expect(MacosOptionAsAlt.resolve(configValue: "left", layoutID: nil) == .left)
        #expect(MacosOptionAsAlt.resolve(configValue: "right", layoutID: nil) == .right)
    }

    @Test
    func unset_is_true_only_on_the_us_layouts_as_in_ghostty() {
        #expect(MacosOptionAsAlt.resolve(configValue: nil, layoutID: "com.apple.keylayout.US") == .true)
        #expect(MacosOptionAsAlt.resolve(configValue: nil, layoutID: "com.apple.keylayout.USInternational") == .true)
        #expect(MacosOptionAsAlt.resolve(configValue: nil, layoutID: "com.apple.keylayout.German") == .false)
        #expect(MacosOptionAsAlt.resolve(configValue: nil, layoutID: nil) == .false)
    }

    @Test
    func an_unknown_value_is_false() {
        #expect(MacosOptionAsAlt.resolve(configValue: "sometimes", layoutID: "com.apple.keylayout.US") == .false)
    }
}
