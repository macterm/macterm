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

    /// The stored name differs from the shown one here, as it does in Korean
    /// or Chinese (the tests run in English). The project screen, the palette
    /// and the menus show the shown name. The CLI prints the stored one.
    @Test
    func the_gui_shows_the_localized_name_and_the_cli_prints_the_stored_name() {
        let store = TestModel.projectStore(TestModel.appState())
        for (hidden, shown) in [(PinnedTabs.newProject(), "Pinned"), (ScratchTabs.newProject(), "Scratch Tabs")] {
            var project = hidden
            project.name = "stored"
            #expect(project.displayName == shown)
            #expect(SidebarTree.names(of: project, in: store) == [shown])
            #expect(SidebarTree.pathName(of: project, in: store) == shown)
            #expect(SidebarTree.typedPathName(of: project, in: store) == "stored")
        }
    }

    @Test
    func a_project_of_the_tree_shows_the_name_that_the_user_gave_it() {
        #expect(Project.localizedName(alias: nil) == nil)
        #expect(Project(name: "Quick Terminal 2", path: "/tmp").displayName == "Quick Terminal 2")
    }
}
