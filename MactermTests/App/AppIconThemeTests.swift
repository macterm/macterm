@testable import Macterm
import Testing

@MainActor
struct AppIconThemeTests {
    /// The stored values are names that later builds read: never rename one.
    @Test
    func theStoredNamesAreStable() {
        #expect(AppIconTheme.allCases.map(\.rawValue) == ["original", "black", "white", "fromYourTheme"])
        #expect(AppIconTheme.default == .fromYourTheme)
    }

    /// Before macOS 26 the row has no From Your Theme, and a stored From
    /// Your Theme selects Original, which the Dock shows.
    @Test
    func beforeMacOS26FromYourThemeIsOriginal() {
        #expect(AppIconTheme.available(drawsGlass: true) == [.original, .black, .white, .fromYourTheme])
        #expect(AppIconTheme.available(drawsGlass: false) == [.original, .black, .white])
        #expect(AppIconTheme.fromYourTheme.shown(drawsGlass: false) == .original)
        #expect(AppIconTheme.fromYourTheme.shown(drawsGlass: true) == .fromYourTheme)
        #expect(AppIconTheme.black.shown(drawsGlass: false) == .black)
    }

    /// Only the fixed themes have images, one for each side, and the app has
    /// each of them.
    @Test
    func theFixedThemesHaveAnImageForEachSide() {
        #expect(AppIconTheme.original.imageName(.light) == nil)
        #expect(AppIconTheme.fromYourTheme.imageName(.dark) == nil)
        #expect(AppIconTheme.black.imageName(.dark) == "app-icon-black-dark")
        #expect(AppIconTheme.white.imageName(.light) == "app-icon-white-light")
        for theme in [AppIconTheme.black, .white] {
            for side in [AdaptiveIconRequest.Appearance.light, .dark] {
                #expect(theme.image(side) != nil, "\(theme) \(side)")
            }
        }
    }
}
