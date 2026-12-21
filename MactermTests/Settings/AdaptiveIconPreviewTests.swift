@testable import Macterm
import Testing

@MainActor
struct AdaptiveIconPreviewTests {
    typealias Picker = AdaptiveIconPreview.ThemePicker

    /// The arrow keys move one theme at a time and stop at each end of the
    /// row; they do not wrap.
    @Test
    func theArrowKeysMoveOneThemeAndStopAtTheEnds() {
        let row: [AppIconTheme] = [.original, .black, .white, .fromYourTheme]
        #expect(Picker.theme(after: .black, in: row, by: 1) == .white)
        #expect(Picker.theme(after: .black, in: row, by: -1) == .original)
        #expect(Picker.theme(after: .original, in: row, by: -1) == nil)
        #expect(Picker.theme(after: .fromYourTheme, in: row, by: 1) == nil)
        #expect(Picker.theme(after: .white, in: row, by: 0) == nil)
    }
}
