@testable import Macterm
import Testing

/// What an SF Symbol name is, on this Mac and on the oldest macOS.
struct SFSymbolNamesTests {
    @Test
    func a_name_exists_only_when_this_macOS_has_the_symbol() {
        #expect(SFSymbolNames.exists("folder"))
        #expect(SFSymbolNames.exists("clock.arrow.circlepath"), "the old name of a renamed symbol")
        #expect(!SFSymbolNames.exists("foldr"))
        #expect(!SFSymbolNames.exists(""))
    }

    @Test
    func availability_comes_from_the_release_of_the_symbol() {
        #expect(SFSymbolNames.firstMacOSRelease(of: "folder") == "10.15")
        #expect(SFSymbolNames.isAvailable("folder", onMacOS: "14.0"))
        #expect(SFSymbolNames.isAvailable("clock.arrow.circlepath", onMacOS: "14.0"), "an old name keeps its release")
        #expect(SFSymbolNames.firstMacOSRelease(of: "shoe.arrow.trianglehead.up.and.down") == "26.0")
        #expect(!SFSymbolNames.isAvailable("shoe.arrow.trianglehead.up.and.down", onMacOS: "14.0"))
        #expect(SFSymbolNames.isAvailable("shoe.arrow.trianglehead.up.and.down", onMacOS: "26.0"))
        #expect(!SFSymbolNames.isAvailable("foldr", onMacOS: "26.0"), "a name with no release is never available")
    }
}
