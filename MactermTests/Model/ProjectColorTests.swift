import AppKit
import Foundation
@testable import Macterm
import Testing

@MainActor
struct ProjectColorTests {
    @Test
    func an_absent_tag_reads_as_no_color() {
        let project = Project(name: "p", path: "/tmp")

        #expect(project.colorName == nil)
        #expect(project.color == nil)
    }

    @Test
    func an_unknown_stored_value_reads_as_no_color() {
        // A hand-edited projects.json — or a tag written by a newer build —
        // must degrade to "untagged", never fail the row's decode or resolve
        // to some other color.
        let project = Project(name: "p", path: "/tmp", colorName: "chartreuse")

        #expect(project.color == nil)
    }

    @Test
    func a_project_decodes_from_json_written_before_color_tags_existed() throws {
        // The colorName key is simply absent in an older projects.json.
        let json = """
        {"id":"\(UUID().uuidString)","name":"legacy","path":"/tmp","sortOrder":0,\
        "createdAt":0}
        """
        let project = try JSONDecoder().decode(Project.self, from: Data(json.utf8))

        #expect(project.name == "legacy")
        #expect(project.color == nil)
    }

    @Test
    func the_tag_round_trips_through_json() throws {
        let project = Project(name: "p", path: "/tmp", colorName: ProjectColor.purple.rawValue)
        let data = try JSONEncoder().encode(project)
        let decoded = try JSONDecoder().decode(Project.self, from: data)

        #expect(decoded.color == .purple)
    }

    @Test
    func every_case_renders_a_distinct_color() {
        // The guard that matters, and the one the palette-derived version
        // failed while its test passed: two tags must never RESOLVE to the
        // same color. Checking that the cases mapped to distinct ANSI slots
        // proved nothing — Rose Pine aliases slot 9 onto 1 and 13 onto 5, so
        // "Orange" drew exactly "Red". Compare the resolved values, in a
        // single color space so the comparison is meaningful.
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let values = ProjectColor.allCases.compactMap { rgb($0, in: appearance) }
            #expect(values.count == ProjectColor.allCases.count)
            #expect(Set(values).count == values.count)
        }
    }

    @Test
    func a_color_is_the_accent_color_of_the_appearance_that_draws_it() {
        #expect(rgb(.purple, in: .aqua) == [0x95, 0x3D, 0x96])
        #expect(rgb(.purple, in: .darkAqua) == [0xA5, 0x50, 0xA7])
    }

    /// The color that a view with this appearance draws.
    private func rgb(_ color: ProjectColor, in name: NSAppearance.Name) -> [Int]? {
        var resolved: NSColor?
        NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
            resolved = NSColor(color.color).usingColorSpace(.sRGB)
        }
        return resolved.map { [$0.redComponent, $0.greenComponent, $0.blueComponent].map { Int(($0 * 255).rounded()) } }
    }

    @Test
    func least_used_hands_out_every_color_before_repeating_one() {
        // "Next free, else least used" is one rule, not two: with each color
        // used once the count is flat, so the tie-break returns to the front
        // of `choices` and the ninth project reuses the first color.
        var assigned: [ProjectColor?] = []
        for _ in ProjectColor.choices {
            assigned.append(ProjectColor.leastUsed(among: assigned))
        }

        #expect(Set(assigned.compactMap(\.self)).count == ProjectColor.choices.count)
        #expect(ProjectColor.leastUsed(among: assigned) == ProjectColor.choices[0])
    }

    @Test
    func least_used_skips_colors_already_in_use() {
        let existing: [ProjectColor?] = [.blue, .purple, nil, .pink]

        #expect(ProjectColor.leastUsed(among: existing) == .red)
    }

    @Test
    func least_used_breaks_a_tie_deterministically() {
        // Every color used twice except .green, which is used once.
        var existing: [ProjectColor?] = ProjectColor.choices.flatMap { [$0, $0] }
        existing.removeAll { $0 == .green }
        existing.append(.green)

        #expect(ProjectColor.leastUsed(among: existing) == .green)
        // The answer follows the counts, not the order they arrived in —
        // nothing rides on dictionary iteration order.
        #expect(ProjectColor.leastUsed(among: existing.reversed()) == .green)
        #expect(ProjectColor.leastUsed(among: existing.shuffled()) == .green)
    }

    @Test
    func the_choices_are_the_accent_colors_of_macOS_in_its_order() {
        #expect(ProjectColor.choices == [.blue, .purple, .pink, .red, .orange, .yellow, .green, .graphite])
    }

    @Test
    func a_stored_cyan_stays_and_is_never_given_to_a_new_project() {
        #expect(Project(name: "p", path: "/tmp", colorName: "cyan").color == .cyan)
        let existing: [ProjectColor?] = ProjectColor.choices
        #expect(ProjectColor.leastUsed(among: existing) == .blue)
    }

    @Test
    func display_names_are_title_case_and_unique() {
        let names = ProjectColor.allCases.map(\.displayName)

        #expect(Set(names).count == names.count)
        #expect(names.allSatisfy { $0.first?.isUppercase == true })
    }
}
