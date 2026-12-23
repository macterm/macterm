import Foundation
@testable import Macterm
import Testing

struct MarkdownOutlineTests {
    private func outline(_ text: String) -> MarkdownOutline {
        MarkdownOutline(MarkdownParser.parse(text))
    }

    @Test
    func theHeadingsHaveTheirLevelsInOrder() {
        let headings = outline("# Title\n\ntext\n\n## Install\n\n### From  source\n\n## Install\n\n<h4 id=\"x\">Odd</h4>").headings
        #expect(headings.map(\.level) == [1, 2, 3, 2, 4])
        #expect(headings.map(\.title) == ["Title", "Install", "From source", "Install", "Odd"])
        #expect(headings.map(\.anchor) == ["title", "install", "from--source", "install-1", "odd"])
    }

    @Test
    func aHeadingWithNoTextIsNotInTheOutline() {
        let outline = outline("# ![logo](logo.png)\n\n## Install")
        #expect(outline.headings.map(\.title) == ["Install"])
    }

    @Test
    func aFileWithNoHeadingHasNone() {
        #expect(outline("Only text.\n\n- a list").headings.isEmpty)
        #expect(outline("").headings.isEmpty)
    }

    @Test
    func aHeadingInAClosedSectionIsInTheOutline() {
        let outline = outline("# A\n\n<details><summary>More</summary>\n\n## Deep\n\n</details>")
        #expect(outline.headings.map(\.title) == ["A", "Deep"])
        #expect(outline.sectionsOfAnchor["deep"] == ["0#More"])
    }

    @Test
    func theCurrentHeadingIsTheLastOneAtOrAboveThePlace() {
        let places: [Int?] = [0, 40, 100]
        #expect(MarkdownOutline.current(at: 0, places: places) == 0)
        #expect(MarkdownOutline.current(at: 39, places: places) == 0)
        #expect(MarkdownOutline.current(at: 40, places: places) == 1)
        #expect(MarkdownOutline.current(at: 5000, places: places) == 2)
    }

    @Test
    func nothingIsCurrentAboveTheFirstHeading() {
        #expect(MarkdownOutline.current(at: 9, places: [10, 50]) == nil)
        #expect(MarkdownOutline.current(at: 9, places: []) == nil)
    }

    @Test
    func aHeadingThatIsNotInTheTextIsNeverCurrent() {
        // The second heading is in a closed section.
        let places: [Int?] = [0, nil, 60]
        #expect(MarkdownOutline.current(at: 50, places: places) == 0)
        #expect(MarkdownOutline.current(at: 60, places: places) == 2)
    }
}
