@testable import Macterm
import Testing

/// What an SF Symbol name is, on this Mac and on the oldest macOS.
@MainActor
struct SFSymbolNamesTests {
    @Test
    func a_name_exists_only_when_this_mac_has_the_symbol() {
        #expect(SFSymbolNames.exists("folder"))
        #expect(SFSymbolNames.exists("clock.arrow.circlepath"), "the old name of a renamed symbol")
        #expect(!SFSymbolNames.exists("foldr"))
        #expect(!SFSymbolNames.exists(""))
        #expect(SFSymbolNames.problem("folder") == nil)
        #expect(SFSymbolNames.problem("foldr") == "icon: foldr is not an SF Symbol on this Mac")
    }

    @Test
    func availability_comes_from_the_release_of_the_symbol() {
        #expect(SFSymbolNames.firstMacOSRelease(of: "folder") == "10.15")
        #expect(SFSymbolNames.isAvailable("folder", onMacOS: "14.0"))
        #expect(SFSymbolNames.isAvailable("clock.arrow.circlepath", onMacOS: "14.0"), "an old name keeps its release")
        #expect(SFSymbolNames.firstMacOSRelease(of: "chevron.up.2") == "15.0")
        #expect(!SFSymbolNames.isAvailable("chevron.up.2", onMacOS: "14.0"))
        #expect(SFSymbolNames.isAvailable("chevron.up.2", onMacOS: "15.0"))
        #expect(!SFSymbolNames.isAvailable("foldr", onMacOS: "15.0"), "a name with no release is never available")
    }
}
