@testable import Macterm
import Testing

/// The arrangement of the panels (design 018 §6, §7): the default with no
/// file, and the rules of `seen`, an uninstall, a reinstall and a panel that
/// an installed extension no longer has.
struct PanelArrangementTests {
    private typealias Placed = PanelArrangement.Placed

    private static let containers = PanelOffer(id: "docker/Containers", places: [.screen, .insights], size: .large)
    private static let images = PanelOffer(id: "docker/Images", places: [.screen], size: .small)
    private static let pulls = PanelOffer(id: "github/Pull Requests", places: [.insights], size: .medium)

    private static func placed(_ id: String, _ size: PanelSize, _ column: Int, _ row: Int) -> Placed {
        Placed(panel: id, size: size, cell: PanelLattice.Cell(column: column, row: row))
    }

    private static let builtInScreen = ["macterm/project", "macterm/shortcuts"]
    private static let builtInInsights = ["macterm/summary", "macterm/suggested", "macterm/git", "macterm/recent"]

    // MARK: - No file

    @Test
    func with_no_extension_panel_the_default_has_the_shortcuts() {
        let derived = PanelArrangement.derived(extensionOffers: [])
        // A wide panel is 4 columns and 1 row: the second goes under it.
        #expect(derived.screen == [
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("macterm/shortcuts", .wide, 0, 1),
        ])
        #expect(derived.insights == Self.builtInInsights)
        #expect(derived.seen == Self.builtInScreen + Self.builtInInsights)
    }

    @Test
    func with_extension_panels_the_default_has_them_in_order_and_no_shortcuts() {
        let derived = PanelArrangement.derived(extensionOffers: [Self.containers, Self.images, Self.pulls])
        #expect(derived.screen == [
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("docker/Containers", .large, 0, 1),
            Self.placed("docker/Images", .small, 2, 1),
        ])
        #expect(derived.insights == [
            "macterm/summary",
            "macterm/suggested",
            "macterm/git",
            "docker/Containers",
            "github/Pull Requests",
            "macterm/recent",
        ])
        #expect(Set(derived.seen) == Set(Self.builtInScreen + Self.builtInInsights + [
            "docker/Containers",
            "docker/Images",
            "github/Pull Requests",
        ]))
    }

    @Test
    func with_no_file_the_arrangement_is_the_default() {
        let offers = [Self.containers]
        #expect(PanelArrangement.resolve(stored: nil, extensionOffers: offers, settled: ["docker"])
            == PanelArrangement.derived(extensionOffers: offers))
    }

    // MARK: - A file

    /// The user's arrangement: Shortcuts removed, Containers moved down, a gap.
    private static let stored = PanelArrangement(
        screen: [placed("macterm/project", .wide, 0, 0), placed("docker/Containers", .large, 3, 2)],
        insights: ["docker/Containers", "macterm/git"],
        seen: builtInScreen + builtInInsights + ["docker/Containers"]
    )

    @Test
    func a_stored_arrangement_stays_as_the_user_left_it() {
        let resolved = PanelArrangement.resolve(stored: Self.stored, extensionOffers: [Self.containers], settled: ["docker"])
        #expect(resolved == Self.stored, "removed panels stay removed; places and gaps stay")
    }

    @Test
    func a_new_panel_goes_to_the_first_free_cell_and_the_end_of_insights() {
        let resolved = PanelArrangement.resolve(
            stored: Self.stored,
            extensionOffers: [Self.containers, Self.images, Self.pulls],
            settled: ["docker", "github"]
        )
        // The strip fills row 0 of the 4 columns.
        #expect(resolved.screen == Self.stored.screen + [Self.placed("docker/Images", .small, 0, 1)])
        #expect(resolved.insights == Self.stored.insights + ["github/Pull Requests"])
        #expect(resolved.seen == Self.stored.seen + ["docker/Images", "github/Pull Requests"])
        // At the next resolve the new panels are seen: nothing more moves.
        let again = PanelArrangement.resolve(
            stored: resolved,
            extensionOffers: [Self.containers, Self.images, Self.pulls],
            settled: ["docker", "github"]
        )
        #expect(again == resolved)
    }

    @Test
    func a_panel_that_the_user_removed_stays_removed() {
        var stored = Self.stored
        stored.seen.append("docker/Images")
        let resolved = PanelArrangement.resolve(stored: stored, extensionOffers: [Self.containers, Self.images], settled: ["docker"])
        #expect(!resolved.screen.contains { $0.panel == "docker/Images" })
        #expect(resolved.seen.contains("docker/Images"))
    }

    @Test
    func an_uninstalled_extension_keeps_its_entries_and_its_cells() {
        let resolved = PanelArrangement.resolve(stored: Self.stored, extensionOffers: [Self.pulls], settled: ["github"])
        #expect(resolved.screen.contains(Self.placed("docker/Containers", .large, 3, 2)))
        #expect(resolved.insights.starts(with: ["docker/Containers"]))
        #expect(resolved.seen.contains("docker/Containers"))
        // A reinstall brings the panel back at its place and size.
        let reinstalled = PanelArrangement.resolve(
            stored: resolved,
            extensionOffers: [Self.containers, Self.pulls],
            settled: ["docker", "github"]
        )
        #expect(reinstalled.screen.contains(Self.placed("docker/Containers", .large, 3, 2)))
        #expect(reinstalled.insights == ["docker/Containers", "macterm/git", "github/Pull Requests"])
    }

    @Test
    func a_panel_removed_while_its_extension_was_not_installed_stays_removed() {
        var stored = Self.stored
        stored.screen.removeAll { $0.panel == "docker/Containers" }
        stored.insights.removeAll { $0 == "docker/Containers" }
        let uninstalled = PanelArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(uninstalled.seen.contains("docker/Containers"))
        let reinstalled = PanelArrangement.resolve(stored: uninstalled, extensionOffers: [Self.containers], settled: ["docker"])
        #expect(!reinstalled.screen.contains { $0.panel == "docker/Containers" })
        #expect(!reinstalled.insights.contains("docker/Containers"))
    }

    @Test
    func an_extension_that_does_not_read_keeps_its_entries() {
        // Installed, but its manifest or a palette does not read: not settled.
        let resolved = PanelArrangement.resolve(stored: Self.stored, extensionOffers: [], settled: [])
        #expect(resolved == Self.stored)
    }

    @Test
    func a_panel_that_an_installed_extension_no_longer_has_is_dropped() {
        // A newer docker extension renamed Containers to Services.
        let services = PanelOffer(id: "docker/Services", places: [.screen, .insights], size: .medium)
        let resolved = PanelArrangement.resolve(stored: Self.stored, extensionOffers: [services], settled: ["docker"])
        #expect(!resolved.screen.contains { $0.panel == "docker/Containers" })
        #expect(!resolved.insights.contains("docker/Containers"))
        #expect(!resolved.seen.contains("docker/Containers"))
        // The renamed panel is new: at the first free cell, at the end.
        #expect(resolved.screen.last == Self.placed("docker/Services", .medium, 0, 1))
        #expect(resolved.insights == ["macterm/git", "docker/Services"])
    }

    @Test
    func an_entry_in_a_place_that_its_panel_does_not_offer_is_dropped() {
        let stored = PanelArrangement(
            screen: [Self.placed("github/Pull Requests", .medium, 0, 0), Self.placed("macterm/summary", .medium, 2, 0)],
            insights: ["macterm/project", "github/Pull Requests"],
            seen: Self.builtInScreen + Self.builtInInsights + ["github/Pull Requests"]
        )
        let resolved = PanelArrangement.resolve(stored: stored, extensionOffers: [Self.pulls], settled: ["github"])
        #expect(resolved.screen.isEmpty)
        #expect(resolved.insights == ["github/Pull Requests"])
    }

    @Test
    func an_unknown_panel_of_macterm_is_dropped() {
        let stored = PanelArrangement(
            screen: [Self.placed("macterm/clock", .small, 0, 0)],
            insights: [],
            seen: Self.builtInScreen + Self.builtInInsights + ["macterm/clock"]
        )
        let resolved = PanelArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(resolved.screen.isEmpty && !resolved.seen.contains("macterm/clock"))
    }

    @Test
    func a_panel_twice_in_a_list_is_kept_once_at_its_first_place() {
        let stored = PanelArrangement(
            screen: [Self.placed("macterm/project", .wide, 0, 0), Self.placed("macterm/project", .wide, 2, 4)],
            insights: ["macterm/git", "macterm/git"],
            seen: Self.builtInScreen + Self.builtInInsights + ["macterm/git"]
        )
        let resolved = PanelArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(resolved.screen == [Self.placed("macterm/project", .wide, 0, 0)])
        #expect(resolved.insights == ["macterm/git"])
        #expect(resolved.seen == Self.builtInScreen + Self.builtInInsights)
    }

    @Test
    func a_built_in_panel_that_is_not_seen_is_added() {
        // A file from before a new panel of Macterm, or written by hand.
        let stored = PanelArrangement(screen: [Self.placed("macterm/project", .wide, 0, 0)], insights: [], seen: ["macterm/project"])
        let resolved = PanelArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(resolved.screen.map(\.panel) == Self.builtInScreen)
        #expect(resolved.insights == Self.builtInInsights)
        #expect(resolved.seen == Self.builtInScreen + Self.builtInInsights)
    }

    @Test
    func a_size_that_a_panel_does_not_have_gets_its_own_size() {
        let stored = PanelArrangement(
            screen: [Self.placed("macterm/project", .medium, 2, 3), Self.placed("docker/Images", .wide, 0, 0)],
            insights: [],
            seen: Self.builtInScreen + Self.builtInInsights + ["docker/Images"]
        )
        let resolved = PanelArrangement.resolve(stored: stored, extensionOffers: [Self.images], settled: ["docker"])
        #expect(resolved.screen == [Self.placed("macterm/project", .wide, 2, 3), Self.placed("docker/Images", .small, 0, 0)])
    }

    @Test
    func the_old_title_and_folder_become_the_project_panel() {
        // A file from before the two panels were one (UI review 0919).
        let stored = PanelArrangement(
            screen: [Self.placed("macterm/title", .medium, 0, 0), Self.placed("macterm/folder", .medium, 2, 0)],
            insights: [],
            seen: ["macterm/title", "macterm/folder", "macterm/shortcuts"] + Self.builtInInsights
        )
        let resolved = PanelArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(resolved.screen == [Self.placed("macterm/project", .wide, 0, 0)])
        #expect(resolved.seen == ["macterm/shortcuts"] + Self.builtInInsights + ["macterm/project"])
    }
}
