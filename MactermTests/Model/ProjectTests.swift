import Foundation
@testable import Macterm
import Testing

/// The names of a project: the stored one, and the one that the GUI shows.
@MainActor
struct ProjectTests {
    @Test(arguments: [
        ("ko", "고정된 탭", "스크래치 탭", "빠른 터미널"),
        ("zh-Hans", "固定的标签页", "草稿标签页", "快速终端"),
        ("en", "Pinned", "Scratch Tabs", "Quick Terminal"),
    ])
    func a_hidden_project_shows_a_localized_name(language: String, pinned: String, scratch: String, quick: String) throws {
        let hidden = [
            (PinnedTabs.newProject(), pinned),
            (ScratchTabs.newProject(), scratch),
            (QuickTerminalService.newProject(), quick),
        ]
        for (project, expected) in hidden {
            var name = try #require(Project.localizedName(alias: project.alias))
            name.locale = Locale(identifier: language)
            #expect(String(localized: name) == expected)
        }
    }

    /// The tests run in English, where the shown name is the stored name.
    @Test
    func the_stored_name_of_a_hidden_project_is_its_english_name() {
        for project in [PinnedTabs.newProject(), ScratchTabs.newProject(), QuickTerminalService.newProject()] {
            #expect(project.displayName == project.name)
        }
    }

    @Test
    func a_project_of_the_tree_shows_the_name_that_the_user_gave_it() {
        #expect(Project.localizedName(alias: nil) == nil)
        #expect(Project(name: "Quick Terminal 2", path: "/tmp").displayName == "Quick Terminal 2")
    }
}
