@testable import Macterm
import Testing

/// The arrangement of the cards (design 018 §6, §7): the default with no
/// file, and the rules of `seen`, an uninstall, a reinstall and a card that
/// an installed extension no longer has.
struct CardArrangementTests {
    private typealias Placed = CardArrangement.Placed

    private static let containers = CardOffer(id: "docker/Containers", places: [.screen, .insights], size: .large)
    private static let images = CardOffer(id: "docker/Images", places: [.screen], size: .small)
    private static let pulls = CardOffer(id: "github/Pull Requests", places: [.insights], size: .medium)

    private static func placed(_ id: String, _ size: CardSize, _ column: Int, _ row: Int) -> Placed {
        Placed(card: id, size: size, cell: CardLattice.Cell(column: column, row: row))
    }

    private static let builtInScreen = ["macterm/project", "macterm/shortcuts"]
    private static let builtInInsights = ["macterm/summary", "macterm/suggested", "macterm/git", "macterm/recent"]

    // MARK: - Whole cells (issue 1580)

    /// No size has a height or a width of part of a cell.
    @Test
    func every_size_is_whole_cells() {
        for size in CardSize.allCases {
            #expect(size.span.rows.isMultiple(of: CardLattice.rowsPerCell), "\(size)")
            #expect(size.span.rows > 0 && size.span.columns > 0, "\(size)")
            #expect(size.span.columns <= CardLattice.maximumColumns, "\(size)")
        }
        #expect(CardSize.wide.span == DesktopWidgetSpan(columns: 4, rows: 2))
    }

    /// The old default: Shortcuts right under the project card.
    @Test
    func the_old_default_moves_shortcuts_one_row_down() {
        let old = [Self.placed("macterm/project", .wide, 0, 0), Self.placed("macterm/shortcuts", .wide, 0, 1)]
        #expect(CardArrangement.onWholeCells(old) == [
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("macterm/shortcuts", .wide, 0, 2),
        ])
    }

    /// The project card need not be at the top: only the cards under it
    /// move, and the order stays.
    @Test
    func a_strip_lower_on_the_screen_moves_only_the_cards_under_it() {
        let old = [
            Self.placed("macterm/cpu", .small, 0, 0),
            Self.placed("macterm/memory", .medium, 1, 0),
            Self.placed("macterm/project", .wide, 0, 2),
            Self.placed("macterm/network", .small, 3, 3),
            Self.placed("macterm/shortcuts", .wide, 0, 5),
            Self.placed("docker/Images", .small, 0, 6),
        ]
        let moved = CardArrangement.onWholeCells(old)
        #expect(moved == [
            Self.placed("macterm/cpu", .small, 0, 0),
            Self.placed("macterm/memory", .medium, 1, 0),
            Self.placed("macterm/project", .wide, 0, 2),
            Self.placed("macterm/network", .small, 3, 4),
            Self.placed("macterm/shortcuts", .wide, 0, 6),
            Self.placed("docker/Images", .small, 0, 8),
        ])
        #expect(CardArrangement.closingEmptyRows(moved) == moved, "no gap")
        #expect(Self.noOverlap(moved))
    }

    /// A card on the second row of a cell with no strip above it goes
    /// down to the next whole cell.
    @Test
    func the_last_row_of_a_file_stays_in_the_file() {
        let moved = CardArrangement.onWholeCells([Self.placed("a/Low", .small, 0, CardLayoutFile.ScreenEntry.lastRow)])
        #expect(moved.map(\.cell.row) == [998])
    }

    @Test
    func an_odd_row_goes_to_the_next_whole_cell() {
        let old = [Self.placed("macterm/cpu", .small, 0, 0), Self.placed("docker/Images", .small, 1, 1)]
        #expect(CardArrangement.onWholeCells(old) == [
            Self.placed("macterm/cpu", .small, 0, 0),
            Self.placed("docker/Images", .small, 1, 2),
        ])
    }

    /// A layout on whole cells does not change, so the read can apply the
    /// move at each read with no mark of a version.
    @Test
    func a_layout_on_whole_cells_does_not_change() {
        let new = [
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("macterm/cpu", .small, 0, 2),
            Self.placed("macterm/shortcuts", .wide, 0, 4),
            Self.placed("docker/Containers", .large, 2, 6),
        ]
        #expect(CardArrangement.onWholeCells(new) == new)
        let old = [
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("macterm/cpu", .small, 0, 1),
            Self.placed("macterm/shortcuts", .wide, 0, 3),
            Self.placed("docker/Containers", .large, 2, 4),
        ]
        let once = CardArrangement.onWholeCells(old)
        #expect(CardArrangement.onWholeCells(once) == once)
        #expect(Self.noOverlap(once))
    }

    private static func noOverlap(_ placed: [Placed]) -> Bool {
        placed.indices.allSatisfy { i in
            placed.indices.allSatisfy { j in i == j || !placed[i].area.overlaps(placed[j].area) }
        }
    }

    // MARK: - No file

    @Test
    func with_no_extension_the_default_is_the_project_card_and_shortcuts() {
        let derived = CardArrangement.derived(extensionOffers: [])
        // A wide card is 4 columns and one cell: the second goes under it.
        #expect(derived.screen == [
            Self.placed("macterm/project", .wide, 0, 0),
            Self.placed("macterm/shortcuts", .wide, 0, 2),
        ])
        #expect(derived.insights == Self.builtInInsights)
        #expect(derived.seen == Self.builtInScreen + Self.builtInInsights + Self.systemCards)
    }

    @Test
    func with_extension_cards_the_default_is_the_project_card_and_shortcuts() {
        // No extension card goes on the screen by itself (Ethan, issue
        // 1369). Insights still gets the extension cards for it.
        let derived = CardArrangement.derived(extensionOffers: [Self.containers, Self.images, Self.pulls])
        #expect(derived.screen == CardArrangement.derived(extensionOffers: []).screen)
        #expect(derived.insights == [
            "macterm/summary",
            "macterm/suggested",
            "macterm/git",
            "docker/Containers",
            "github/Pull Requests",
            "macterm/recent",
        ])
        #expect(Set(derived.seen) == Set(Self.builtInScreen + Self.builtInInsights + Self.systemCards + [
            "docker/Containers",
            "docker/Images",
            "github/Pull Requests",
        ]))
    }

    @Test
    func with_no_file_the_arrangement_is_the_default() {
        let offers = [Self.containers]
        #expect(CardArrangement.resolve(stored: nil, extensionOffers: offers, settled: ["docker"])
            == CardArrangement.derived(extensionOffers: offers))
    }

    // MARK: - A file

    /// The user's arrangement: Shortcuts removed, Containers moved down, a gap.
    private static let stored = CardArrangement(
        screen: [placed("macterm/project", .wide, 0, 0), placed("docker/Containers", .large, 3, 2)],
        insights: ["docker/Containers", "macterm/git"],
        seen: builtInScreen + builtInInsights + systemCards + ["docker/Containers"]
    )

    @Test
    func a_stored_arrangement_stays_as_the_user_left_it() {
        let resolved = CardArrangement.resolve(stored: Self.stored, extensionOffers: [Self.containers], settled: ["docker"])
        #expect(resolved == Self.stored, "removed cards stay removed; places and gaps stay")
    }

    /// An extension that is installed after the file exists, and an
    /// extension that gets a new card: the new cards go to the end of
    /// Insights, and only to the gallery for the screen (issue 1369).
    @Test
    func a_new_card_goes_to_the_end_of_insights_and_not_to_the_screen() {
        let resolved = CardArrangement.resolve(
            stored: Self.stored,
            extensionOffers: [Self.containers, Self.images, Self.pulls],
            settled: ["docker", "github"]
        )
        #expect(resolved.screen == Self.stored.screen)
        #expect(resolved.insights == Self.stored.insights + ["github/Pull Requests"])
        #expect(resolved.seen == Self.stored.seen + ["docker/Images", "github/Pull Requests"])
        // At the next resolve the new cards are seen: nothing more moves.
        let again = CardArrangement.resolve(
            stored: resolved,
            extensionOffers: [Self.containers, Self.images, Self.pulls],
            settled: ["docker", "github"]
        )
        #expect(again == resolved)
    }

    /// An extension with a card that the user placed gets a new card in an
    /// update: the placed card stays, and the new one goes on no screen.
    @Test
    func an_updated_extension_adds_no_card_to_the_screen() {
        let images = CardOffer(id: "docker/Images", places: [.screen, .insights], size: .small)
        let resolved = CardArrangement.resolve(stored: Self.stored, extensionOffers: [Self.containers, images], settled: ["docker"])
        #expect(resolved.screen == Self.stored.screen)
        #expect(resolved.insights == Self.stored.insights + ["docker/Images"])
        #expect(resolved.seen.contains("docker/Images"))
    }

    /// The project card and Shortcuts are the only cards that go on the
    /// screen by themselves: a file that never saw Shortcuts gets it.
    @Test
    func a_file_that_never_saw_the_shortcuts_gets_them() {
        var stored = Self.stored
        stored.seen.removeAll { $0 == "macterm/shortcuts" }
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [Self.containers], settled: ["docker"])
        // The first free place of 4 columns: under the large card.
        #expect(resolved.screen == Self.stored.screen + [Self.placed("macterm/shortcuts", .wide, 0, 6)])
    }

    // MARK: - A card that replaces an older one (issue 1365)

    private static let merged = CardOffer(
        id: "github/Pull Requests", places: [.screen, .insights], size: .large,
        replaces: [CardReplacement(card: "github/Open PRs", size: .small)]
    )

    /// An arrangement with `ids` on the screen (each medium, side by side)
    /// and in Insights, all of them in `seen` with Macterm's own cards.
    private static func arrangement(_ ids: [String], seen: [String] = []) -> CardArrangement {
        CardArrangement(
            screen: ids.enumerated().map { placed($0.element, .medium, 2 * $0.offset, 3) },
            insights: ids,
            seen: builtInScreen + builtInInsights + systemCards + ids + seen
        )
    }

    private static func resolveMerged(_ stored: CardArrangement) -> CardArrangement {
        CardArrangement.resolve(stored: stored, extensionOffers: [merged], settled: ["github"])
    }

    @Test
    func an_old_card_becomes_the_card_that_replaces_it_at_its_place() {
        let resolved = Self.resolveMerged(Self.arrangement(["github/Open PRs"], seen: ["github/Pull Requests"]))
        #expect(resolved.screen == [Self.placed("github/Pull Requests", .small, 0, 3)])
        #expect(resolved.insights == ["github/Pull Requests"])
        #expect(resolved.seen.count(where: { $0 == "github/Pull Requests" }) == 1)
        #expect(!resolved.seen.contains("github/Open PRs"))
        #expect(Self.resolveMerged(resolved) == resolved)
    }

    @Test(arguments: [
        ["github/Open PRs", "github/Pull Requests"],
        ["github/Pull Requests", "github/Open PRs"],
    ])
    func with_both_cards_the_new_one_stays_and_the_old_one_goes(ids: [String]) {
        let stored = Self.arrangement(ids)
        let resolved = Self.resolveMerged(stored)
        #expect(resolved.screen == stored.screen.filter { $0.card == "github/Pull Requests" })
        #expect(resolved.insights == ["github/Pull Requests"])
    }

    @Test
    func an_old_card_that_the_user_removed_stays_removed_under_the_new_name() {
        let resolved = Self.resolveMerged(Self.arrangement([], seen: ["github/Open PRs"]))
        #expect(resolved.screen.isEmpty && resolved.insights.isEmpty)
        #expect(resolved.seen.contains("github/Pull Requests"))
    }

    @Test
    func an_old_card_stays_while_its_extension_does_not_read() {
        let stored = Self.arrangement(["github/Open PRs"], seen: ["github/Pull Requests"])
        #expect(CardArrangement.resolve(stored: stored, extensionOffers: [Self.merged], settled: []) == stored)
    }

    /// An extension takes the place only of a card that nothing offers
    /// there: never of a card that is still there, or of an extension that
    /// is not installed. With no size, the stored size stays.
    @Test
    func a_card_that_still_exists_is_never_replaced() {
        func offer(replacing id: String) -> CardOffer {
            CardOffer(id: "x/New", places: [.screen, .insights], size: .large, replaces: [CardReplacement(card: id)])
        }
        let stored = Self.arrangement(["docker/Images", "macterm/disk"], seen: ["x/New"])
        for id in ["docker/Images", "macterm/disk"] {
            let resolved = CardArrangement.resolve(
                stored: stored, extensionOffers: [Self.images, offer(replacing: id)], settled: ["docker", "x"]
            )
            #expect(resolved.screen == stored.screen)
        }
        let notInstalled = CardArrangement.resolve(
            stored: stored, extensionOffers: [offer(replacing: "docker/Images")], settled: ["x"]
        )
        #expect(notInstalled.screen == stored.screen)
        // Summary is a card of Insights only, so its place on the screen is
        // free to take, and it stays in Insights.
        let summary = CardArrangement.resolve(
            stored: Self.arrangement(["macterm/summary"], seen: ["x/New"]),
            extensionOffers: [offer(replacing: "macterm/summary")], settled: ["x"]
        )
        #expect(summary.screen == [Self.placed("x/New", .medium, 0, 3)])
        #expect(summary.insights == ["macterm/summary"])
        #expect(summary.seen.contains("macterm/summary"))
    }

    @Test
    func a_card_that_the_user_removed_stays_removed() {
        var stored = Self.stored
        stored.seen.append("docker/Images")
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [Self.containers, Self.images], settled: ["docker"])
        #expect(!resolved.screen.contains { $0.card == "docker/Images" })
        #expect(resolved.seen.contains("docker/Images"))
    }

    @Test
    func an_uninstalled_extension_keeps_its_entries_and_its_cells() {
        let resolved = CardArrangement.resolve(stored: Self.stored, extensionOffers: [Self.pulls], settled: ["github"])
        #expect(resolved.screen.contains(Self.placed("docker/Containers", .large, 3, 2)))
        #expect(resolved.insights.starts(with: ["docker/Containers"]))
        #expect(resolved.seen.contains("docker/Containers"))
        // A reinstall brings the card back at its place and size.
        let reinstalled = CardArrangement.resolve(
            stored: resolved,
            extensionOffers: [Self.containers, Self.pulls],
            settled: ["docker", "github"]
        )
        #expect(reinstalled.screen.contains(Self.placed("docker/Containers", .large, 3, 2)))
        #expect(reinstalled.insights == ["docker/Containers", "macterm/git", "github/Pull Requests"])
    }

    @Test
    func a_card_removed_while_its_extension_was_not_installed_stays_removed() {
        var stored = Self.stored
        stored.screen.removeAll { $0.card == "docker/Containers" }
        stored.insights.removeAll { $0 == "docker/Containers" }
        let uninstalled = CardArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(uninstalled.seen.contains("docker/Containers"))
        let reinstalled = CardArrangement.resolve(stored: uninstalled, extensionOffers: [Self.containers], settled: ["docker"])
        #expect(!reinstalled.screen.contains { $0.card == "docker/Containers" })
        #expect(!reinstalled.insights.contains("docker/Containers"))
    }

    @Test
    func an_extension_that_does_not_read_keeps_its_entries() {
        // Installed, but its manifest or a palette does not read: not settled.
        let resolved = CardArrangement.resolve(stored: Self.stored, extensionOffers: [], settled: [])
        #expect(resolved == Self.stored)
    }

    @Test
    func a_card_that_an_installed_extension_no_longer_has_is_dropped() {
        // A newer docker extension renamed Containers to Services.
        let services = CardOffer(id: "docker/Services", places: [.screen, .insights], size: .medium)
        let resolved = CardArrangement.resolve(stored: Self.stored, extensionOffers: [services], settled: ["docker"])
        #expect(!resolved.screen.contains { $0.card == "docker/Containers" })
        #expect(!resolved.insights.contains("docker/Containers"))
        #expect(!resolved.seen.contains("docker/Containers"))
        // The renamed card is new: at the end of Insights, and on the screen
        // only through `replaces:` (issue 1369).
        #expect(!resolved.screen.contains { $0.card == "docker/Services" })
        #expect(resolved.insights == ["macterm/git", "docker/Services"])
    }

    @Test
    func an_entry_in_a_place_that_its_card_does_not_offer_is_dropped() {
        let stored = CardArrangement(
            screen: [Self.placed("github/Pull Requests", .medium, 0, 0), Self.placed("macterm/summary", .medium, 2, 0)],
            insights: ["macterm/project", "github/Pull Requests"],
            seen: Self.builtInScreen + Self.builtInInsights + Self.systemCards + ["github/Pull Requests"]
        )
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [Self.pulls], settled: ["github"])
        #expect(resolved.screen.isEmpty)
        #expect(resolved.insights == ["github/Pull Requests"])
    }

    @Test
    func an_unknown_card_of_macterm_is_dropped() {
        let stored = CardArrangement(
            screen: [Self.placed("macterm/clock", .small, 0, 0)],
            insights: [],
            seen: Self.builtInScreen + Self.builtInInsights + Self.systemCards + ["macterm/clock"]
        )
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(resolved.screen.isEmpty && !resolved.seen.contains("macterm/clock"))
    }

    @Test
    func a_card_twice_in_a_list_is_kept_once_at_its_first_place() {
        let stored = CardArrangement(
            screen: [Self.placed("macterm/project", .wide, 0, 0), Self.placed("macterm/project", .wide, 2, 4)],
            insights: ["macterm/git", "macterm/git"],
            seen: Self.builtInScreen + Self.builtInInsights + Self.systemCards + ["macterm/git"]
        )
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(resolved.screen == [Self.placed("macterm/project", .wide, 0, 0)])
        #expect(resolved.insights == ["macterm/git"])
        #expect(resolved.seen == Self.builtInScreen + Self.builtInInsights + Self.systemCards)
    }

    @Test
    func a_built_in_card_that_is_not_seen_is_added() {
        // A file from before a new card of Macterm, or written by hand.
        let stored = CardArrangement(screen: [Self.placed("macterm/project", .wide, 0, 0)], insights: [], seen: ["macterm/project"])
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(resolved.screen.map(\.card) == Self.builtInScreen)
        #expect(resolved.insights == Self.builtInInsights)
        #expect(resolved.seen == Self.builtInScreen + Self.builtInInsights + Self.systemCards)
    }

    @Test
    func a_size_that_a_card_does_not_have_gets_its_own_size() {
        let stored = CardArrangement(
            screen: [Self.placed("macterm/project", .medium, 2, 3), Self.placed("docker/Images", .wide, 0, 0)],
            insights: [],
            seen: Self.builtInScreen + Self.builtInInsights + Self.systemCards + ["docker/Images"]
        )
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [Self.images], settled: ["docker"])
        #expect(resolved.screen == [Self.placed("macterm/project", .wide, 2, 3), Self.placed("docker/Images", .small, 0, 0)])
    }

    @Test
    func the_old_title_and_folder_become_the_project_card() {
        // A file from before the two cards were one (UI review 0919).
        let stored = CardArrangement(
            screen: [Self.placed("macterm/title", .medium, 0, 0), Self.placed("macterm/folder", .medium, 2, 0)],
            insights: [],
            seen: ["macterm/title", "macterm/folder", "macterm/shortcuts"] + Self.builtInInsights
        )
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [], settled: [])
        #expect(resolved.screen == [Self.placed("macterm/project", .wide, 0, 0)])
        #expect(resolved.seen == ["macterm/shortcuts"] + Self.builtInInsights + ["macterm/project"] + Self.systemCards)
    }

    // MARK: - The system cards (issue 1075)

    static let systemCards = ["macterm/cpu", "macterm/memory", "macterm/network", "macterm/disk", "macterm/ports"]

    @Test
    func the_system_cards_are_for_the_screen_and_off_by_default() {
        #expect([CardOffer.cpu, .memory, .network].allSatisfy {
            $0.places == [.screen] && !CardOffer.defaultScreen.contains($0) && $0.size == .medium
        })
        #expect(CardOffer.defaultScreen == [.project, .shortcuts])
        #expect(CardOffer.cpu.sizes == [.small, .medium, .large])
        #expect(CardOffer.memory.sizes == [.small, .medium, .large])
        #expect(CardOffer.network.sizes == [.small, .medium])
        #expect(Self.systemCards.allSatisfy { id in CardOffer.builtIn.contains { $0.id == id } })
    }

    @Test
    func the_disk_card_is_for_the_screen_small_and_off_by_default() {
        #expect(CardOffer.disk.places == [.screen])
        #expect(CardOffer.disk.size == .small)
        #expect(CardOffer.disk.sizes == [.small, .medium])
        #expect(!CardOffer.defaultScreen.contains(.disk))
    }

    @Test
    func the_ports_card_is_for_the_screen_small_and_off_by_default() {
        #expect(CardOffer.ports.places == [.screen])
        #expect(CardOffer.ports.size == .small)
        #expect(CardOffer.ports.sizes == [.small, .medium, .large])
        #expect(!CardOffer.defaultScreen.contains(.ports))
    }

    @Test
    func a_file_does_not_get_the_system_cards() {
        var stored = Self.stored
        stored.seen.removeAll { Self.systemCards.contains($0) }
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [Self.containers], settled: ["docker"])
        #expect(resolved.screen == stored.screen)
        #expect(Self.systemCards.allSatisfy { resolved.seen.contains($0) })
    }

    @Test
    func no_file_has_no_system_card() {
        for offers in [[], [Self.containers, Self.images, Self.pulls]] {
            let derived = CardArrangement.derived(extensionOffers: offers)
            #expect(!derived.screen.contains { Self.systemCards.contains($0.card) })
            #expect(Self.systemCards.allSatisfy { derived.seen.contains($0) })
        }
    }

    @Test
    func a_system_card_that_the_user_added_stays_and_one_that_they_removed_stays_removed() {
        var stored = Self.stored
        stored.screen.append(Self.placed("macterm/cpu", .large, 0, 4))
        let added = CardArrangement.resolve(stored: stored, extensionOffers: [Self.containers], settled: ["docker"])
        #expect(added.screen.contains(Self.placed("macterm/cpu", .large, 0, 4)))

        stored.screen.removeAll { $0.card == "macterm/cpu" }
        if !stored.seen.contains("macterm/cpu") { stored.seen.append("macterm/cpu") }
        let removed = CardArrangement.resolve(stored: stored, extensionOffers: [Self.containers], settled: ["docker"])
        #expect(!removed.screen.contains { $0.card == "macterm/cpu" })
    }

    @Test
    func a_network_card_stored_large_gets_its_own_size() {
        var stored = Self.stored
        stored.screen.append(Self.placed("macterm/network", .large, 0, 4))
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [Self.containers], settled: ["docker"])
        #expect(resolved.screen.contains(Self.placed("macterm/network", .medium, 0, 4)))
    }

    // MARK: - The Status card of the Git extension (issue 1368)

    private static let gitStatus = CardOffer(
        id: "git/Status",
        places: [.screen],
        size: .small,
        sizes: [.small, .medium],
        replaces: [CardReplacement(card: "macterm/git")]
    )

    /// The Git card of an older file becomes the Status card, at the same
    /// cell and size. The Git card of Project Insights stays.
    @Test(arguments: [CardSize.small, .medium])
    func a_git_card_on_the_screen_becomes_the_status_card(size: CardSize) {
        var stored = Self.stored
        stored.screen.append(Self.placed("macterm/git", size, 0, 4))
        let resolved = CardArrangement.resolve(
            stored: stored, extensionOffers: [Self.containers, Self.gitStatus], settled: ["docker", "git"]
        )
        #expect(resolved.screen == Self.stored.screen + [Self.placed("git/Status", size, 0, 4)])
        #expect(resolved.insights == Self.stored.insights)
        #expect(resolved.seen.contains("macterm/git") && resolved.seen.contains("git/Status"))
        let again = CardArrangement.resolve(
            stored: resolved, extensionOffers: [Self.containers, Self.gitStatus], settled: ["docker", "git"]
        )
        #expect(again == resolved)
    }

    /// A size that the new card does not have (a file from before UI review
    /// 1167) becomes the size of the card.
    @Test
    func a_large_git_card_becomes_a_small_status_card() {
        var stored = Self.stored
        stored.screen.append(Self.placed("macterm/git", .large, 0, 4))
        let resolved = CardArrangement.resolve(
            stored: stored, extensionOffers: [Self.containers, Self.gitStatus], settled: ["docker", "git"]
        )
        #expect(resolved.screen.last == Self.placed("git/Status", .small, 0, 4))
    }

    @Test
    func a_git_card_on_the_screen_goes_without_the_extension() {
        var stored = Self.stored
        stored.screen.append(Self.placed("macterm/git", .small, 0, 4))
        let resolved = CardArrangement.resolve(stored: stored, extensionOffers: [Self.containers], settled: ["docker"])
        #expect(resolved == Self.stored)
    }

    /// The Status card goes on a screen only in the place of an old
    /// `macterm/git`, or from the gallery (issue 1369): a file with no Git
    /// card on its screen, and a file whose user removed it, do not get it.
    @Test
    func the_status_card_goes_on_no_screen_by_itself() {
        var removed = Self.stored
        removed.seen.append("macterm/git")
        for stored in [Self.stored, removed] {
            let resolved = CardArrangement.resolve(
                stored: stored, extensionOffers: [Self.containers, Self.gitStatus], settled: ["docker", "git"]
            )
            #expect(resolved.screen == stored.screen)
            #expect(resolved.seen.contains("git/Status"))
        }
    }

    @Test
    func macterm_has_its_git_card_in_insights_only() {
        #expect(CardOffer.git.places == [.insights])
        #expect(CardArrangement.derived(extensionOffers: []).insights.contains("macterm/git"))
    }
}
