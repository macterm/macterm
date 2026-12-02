import Foundation
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct ProjectPathTextTests {
    private let bold = Font.system(size: 13, weight: .semibold)

    /// The runs of `text`, each with whether it has the emphasized font.
    private func runs(_ text: AttributedString) -> [(String, Bool)] {
        text.runs.map { (String(text[$0.range].characters), $0.font == bold) }
    }

    @Test
    func the_matched_letters_are_emphasized() {
        let text = ProjectPathText.highlighted("Work", matched: [0, 2, 3], font: bold)
        #expect(runs(text).map(\.0) == ["W", "o", "rk"])
        #expect(runs(text).map(\.1) == [true, false, true])
    }

    @Test
    func the_offsets_count_from_the_start_of_the_name() {
        // "api" in "Work › api" starts at offset 7.
        let text = ProjectPathText.highlighted("api", from: 7, matched: [3, 7], font: bold)
        #expect(runs(text).map(\.0) == ["a", "pi"])
        #expect(runs(text).map(\.1) == [true, false])
    }

    @Test
    func with_no_match_or_no_font_nothing_is_emphasized() {
        #expect(runs(ProjectPathText.highlighted("api", matched: [], font: bold)).map(\.1) == [false])
        #expect(runs(ProjectPathText.highlighted("api", matched: [0], font: nil)).map(\.1) == [false])
    }
}
