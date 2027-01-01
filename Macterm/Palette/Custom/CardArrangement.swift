import Foundation

/// Where a card shows (design 018 §4): the project screen or Project
/// Insights. An entry of `cards:` names one with `place:`; no `place:` is
/// both.
enum CardPlace: String, CaseIterable, Codable {
    case screen
    case insights
}

/// How an extension card draws its rows (`template:`, design 017 §1).
/// `list` draws each row as the palette row. `stats` draws each row as a
/// stat: the row's `detail:` as a large number, and its `title:` as the
/// label under it. The command gives the number, so Macterm never counts
/// rows: a list that a command cuts (`gh pr list` gives 30) cannot give a
/// wrong number.
enum CardTemplate: String, CaseIterable, Codable {
    case list
    case stats
}

/// The size of a card on the project screen (design 018 §1), in columns
/// and half rows of `CardLattice`. `small`, `medium` and `large` are the
/// sizes of an extension card (`extensionSizes`). `wide` is the width of
/// the lattice and one cell high, for the project card and Shortcuts
/// (issue 1580). It was a strip of one half row before (UI review 0919).
enum CardSize: String, CaseIterable, Codable {
    case small
    case medium
    case large
    case wide

    /// The sizes that an extension's `size:` can name.
    static let extensionSizes: [CardSize] = [.small, .medium, .large]

    /// In lattice rows, always a whole number of cells: each size spans
    /// an even number of rows (`CardLattice.rowsPerCell`), so no card has
    /// a height of half a cell (Ethan, issue 1580: "no card should have a
    /// non-conforming dimension").
    var span: DesktopWidgetSpan {
        switch self {
        case .small: DesktopWidgetSpan(columns: 1, rows: 2)
        case .medium: DesktopWidgetSpan(columns: 2, rows: 2)
        case .large: DesktopWidgetSpan(columns: 2, rows: 4)
        case .wide: DesktopWidgetSpan(columns: 4, rows: 2)
        }
    }
}

/// An older card that a card takes the place of (`replaces:` of a manifest),
/// and the size that the card gets there. With no size, the stored size
/// stays.
struct CardReplacement: Equatable {
    let card: String
    var size: CardSize?
}

/// A card that can go into the arrangement: Macterm's own or one of an
/// installed extension. Its id is the extension's id and the card's name
/// (`ExtensionCard.id`), or `macterm/<name>` for Macterm's own.
struct CardOffer: Equatable {
    let id: String
    let places: Set<CardPlace>
    /// The size that the gallery picks first, and that the project card and
    /// Shortcuts get on the default screen.
    let size: CardSize
    /// The sizes that it can have. A stored entry with another size gets
    /// `size` (`CardArrangement.resolve`).
    let sizes: [CardSize]
    /// The older cards that it takes the place of (`CardArrangement.resolve`).
    let replaces: [CardReplacement]

    init(
        id: String,
        places: Set<CardPlace>,
        size: CardSize,
        sizes: [CardSize] = CardSize.extensionSizes,
        replaces: [CardReplacement] = []
    ) {
        self.id = id
        self.places = places
        self.size = size
        self.sizes = sizes
        self.replaces = replaces
    }

    /// The owner of Macterm's own cards. An extension with this id has
    /// no cards (`ExtensionCard.read`).
    static let macterm = "macterm"
    /// The project's name, and its folder under it.
    static let project = CardOffer(id: "macterm/project", places: [.screen], size: .wide, sizes: [.wide])
    static let shortcuts = CardOffer(id: "macterm/shortcuts", places: [.screen], size: .wide, sizes: [.wide])
    static let summary = CardOffer(id: "macterm/summary", places: [.insights], size: .medium)
    static let suggested = CardOffer(id: "macterm/suggested", places: [.insights], size: .medium)
    /// The Git card of Project Insights. The card of the project screen is
    /// the Status card of the Git extension, which takes the place of this
    /// one in a file that has it on the screen (`replaces:`, issue 1368).
    static let git = CardOffer(id: "macterm/git", places: [.insights], size: .medium)
    static let recent = CardOffer(id: "macterm/recent", places: [.insights], size: .medium)
    /// The CPU, memory and network of this Mac or of the host of a remote
    /// project, with a 2-minute chart
    /// (`SystemCards`, design 021 §1). Off by default: the user adds them
    /// from the gallery.
    static let cpu = CardOffer(id: "macterm/cpu", places: [.screen], size: .medium, sizes: [.small, .medium, .large])
    static let memory = CardOffer(
        id: "macterm/memory",
        places: [.screen],
        size: .medium,
        sizes: [.small, .medium, .large]
    )
    static let network = CardOffer(id: "macterm/network", places: [.screen], size: .medium, sizes: [.small, .medium])
    /// The free space of the volume of the project's folder (`DiskCard`), on
    /// the host for a remote project. Off by default.
    static let disk = CardOffer(id: "macterm/disk", places: [.screen], size: .small, sizes: [.small, .medium])
    /// The TCP ports that the processes in the project's panes listen on
    /// (`PortsCard`). Off by default.
    static let ports = CardOffer(id: "macterm/ports", places: [.screen], size: .small)

    /// The cards of the screen while there is no file, and the only cards
    /// that Macterm puts on the screen by itself (Ethan, issue 1369). Every
    /// other card for the screen is in the gallery, and the user adds it.
    static let defaultScreen: [CardOffer] = [project, shortcuts]

    /// Macterm's own cards, in the order of the default arrangement.
    static let builtIn: [CardOffer] = [project, shortcuts, summary, suggested, git, recent, cpu, memory, network, disk, ports]

    /// The extension of a card id: the text before the first `/`.
    static func owner(of id: String) -> String {
        String(id.prefix { $0 != "/" })
    }
}

/// The arrangement of the cards (design 018): one for all projects. The
/// project screen has a stored cell and size for each card on the lattice
/// (`CardLattice`). Project Insights has an order. `seen` has each card
/// that Macterm already knows, so a card that the user removed stays
/// removed. `~/.config/macterm/cards.yaml` stores it (`CardLayoutStore`).
struct CardArrangement: Equatable {
    struct Placed: Equatable {
        var card: String
        var size: CardSize
        var cell: CardLattice.Cell

        var area: CardLattice.Area { CardLattice.Area(cell: cell, span: size.span) }
    }

    var screen: [Placed]
    var insights: [String]
    var seen: [String]

    /// `placed` on whole cells (issue 1580), for a file of a Macterm where
    /// a `wide` card was half a cell high. Nothing changes in a file on
    /// whole cells, so the read applies it at each read
    /// (`CardLayoutFile.arrangement`) and a file needs no mark of its
    /// version. An older Macterm that wrote the file again keeps its rows,
    /// so this also runs after it.
    ///
    /// 1. Under each `wide` card that a card starts right under (the old
    ///    strip of one row), every card lower than the strip moves down one
    ///    row. The strip then has its second row, and the cards keep their
    ///    order and their columns.
    /// 2. A card that starts on the second row of a cell moves down to the
    ///    next whole cell (`CardLattice.wholeCellRow`). Each size spans
    ///    whole cells now, so no two cards meet.
    static func onWholeCells(_ placed: [Placed]) -> [Placed] {
        var placed = placed
        while let strip = placed.filter({ $0.size == .wide }).map(\.area).sorted(by: { $0.cell.row < $1.cell.row }).first(where: { strip in
            placed.contains { $0.cell.row == strip.cell.row + 1 && $0.area.overlaps(strip) }
        }) {
            for index in placed.indices where placed[index].cell.row > strip.cell.row {
                placed[index].cell.row += 1
            }
        }
        for index in placed.indices {
            // The last row that a file can name is odd: stay under it.
            placed[index].cell.row = min(
                CardLattice.wholeCellRow(placed[index].cell.row),
                CardLayoutFile.ScreenEntry.lastRow / CardLattice.rowsPerCell * CardLattice.rowsPerCell
            )
        }
        return placed
    }

    /// The arrangement that Macterm uses while there is no file (design 018
    /// §7): the project card, then Shortcuts (`CardOffer.defaultScreen`), in
    /// every project. No extension card is on the screen (Ethan, issue
    /// 1369). Insights: Summary, Suggested, Git, the extension cards for
    /// Insights, then Recent. `extensionOffers` are in the order of
    /// `ExtensionCard.all`.
    static func derived(extensionOffers: [CardOffer]) -> CardArrangement {
        var arrangement = CardArrangement(screen: [], insights: [], seen: [])
        for offer in CardOffer.defaultScreen {
            arrangement.addToScreen(offer)
        }
        arrangement.insights = ([CardOffer.summary, .suggested, .git]
            + extensionOffers.filter { $0.places.contains(.insights) }
            + [CardOffer.recent]).map(\.id)
        arrangement.seen = (CardOffer.builtIn + extensionOffers).map(\.id)
        return arrangement
    }

    /// The arrangement for the cards that are there now (design 018 §6).
    /// `stored` is the file's arrangement, nil with no file: then it is
    /// `derived`. `settled` are the extensions that are installed and
    /// whose manifest and palettes read. Only for these does Macterm know
    /// which cards they have. Macterm's own cards are always settled.
    ///
    /// - An entry of an extension that is not settled stays and draws
    ///   nothing, so a reinstall brings it back at its place and size. Its
    ///   cells stay taken.
    /// - An entry whose card a settled extension does not have is dropped,
    ///   and goes from `seen` too. So is an entry in a place that its card
    ///   does not offer (`place:`).
    /// - But such an entry becomes the card that replaces it
    ///   (`CardOffer.replaces`), at the same cell, or at the same place in
    ///   Insights. When that card is there too, it stays as it is and the
    ///   old entry goes. Only a card that nothing offers in the place any
    ///   more is replaced, so an extension cannot take a card that is still
    ///   there. An old card in `seen` is the new one there too, so a
    ///   card that the user removed stays removed under its new name.
    /// - A card that is not in `seen` goes to the end of Insights when it
    ///   has that place, and joins `seen`. On the screen, only a card of
    ///   `CardOffer.defaultScreen` goes to the first free cell in reading
    ///   order: a new card of an extension or of Macterm is only in the
    ///   gallery (Ethan, issue 1369). A card in `seen` and in no list was
    ///   removed by the user and stays removed. `seen` names a card, not a place: a card
    ///   that gets a second place later is not added to it.
    /// - A card that is twice in one list is kept once, at its first place.
    /// - A screen entry with a size that its card does not have gets the
    ///   card's size, at the same cell.
    static func resolve(stored: CardArrangement?, extensionOffers: [CardOffer], settled: Set<String>) -> CardArrangement {
        guard let stored else { return derived(extensionOffers: extensionOffers) }
        let offers = CardOffer.builtIn + extensionOffers
        let byID = Dictionary(offers.map { ($0.id, $0) }) { first, _ in first }
        let settled = settled.union([CardOffer.macterm])
        /// Whether an entry stays in `place` (nil: in `seen`).
        func keeps(_ id: String, in place: CardPlace?) -> Bool {
            guard settled.contains(CardOffer.owner(of: id)) else { return true }
            guard let offered = byID[id]?.places else { return false }
            return place.map(offered.contains) ?? true
        }
        /// The card that replaces `id` in `place`, and its size there.
        func replacement(of id: String, in place: CardPlace?) -> (id: String, size: CardSize?)? {
            guard !keeps(id, in: place) else { return nil }
            for offer in extensionOffers where place.map(offer.places.contains) ?? true {
                if let old = offer.replaces.first(where: { $0.card == id }) { return (offer.id, old.size) }
            }
            return nil
        }
        var arrangement = CardArrangement(screen: [], insights: [], seen: [])
        let storedOnScreen = Set(stored.screen.map(\.card))
        var onScreen = Set<String>()
        for var placed in stored.screen {
            if let new = replacement(of: placed.card, in: .screen), !storedOnScreen.contains(new.id) {
                placed.card = new.id
                placed.size = new.size ?? placed.size
            }
            guard keeps(placed.card, in: .screen), onScreen.insert(placed.card).inserted else { continue }
            if let offer = byID[placed.card], !offer.sizes.contains(placed.size) { placed.size = offer.size }
            arrangement.screen.append(placed)
        }
        var inInsights = Set<String>()
        for var id in stored.insights {
            if let new = replacement(of: id, in: .insights), !stored.insights.contains(new.id) { id = new.id }
            guard keeps(id, in: .insights), inInsights.insert(id).inserted else { continue }
            arrangement.insights.append(id)
        }
        var seen = Set<String>()
        for stored in stored.seen {
            let id = replacement(of: stored, in: nil)?.id ?? stored
            guard keeps(id, in: nil), seen.insert(id).inserted else { continue }
            arrangement.seen.append(id)
        }
        for offer in offers where !seen.contains(offer.id) {
            if CardOffer.defaultScreen.contains(offer), !onScreen.contains(offer.id) { arrangement.addToScreen(offer) }
            if offer.places.contains(.insights), !inInsights.contains(offer.id) { arrangement.insights.append(offer.id) }
            arrangement.seen.append(offer.id)
            seen.insert(offer.id)
        }
        return arrangement
    }

    /// Puts `offer` on the screen at its size, at the first free cell in
    /// reading order of the full lattice.
    private mutating func addToScreen(_ offer: CardOffer) {
        let cell = CardLattice.firstFree(
            offer.size.span,
            columns: CardLattice.maximumColumns,
            occupied: screen.map(\.area)
        )
        screen.append(Placed(card: offer.id, size: offer.size, cell: cell))
    }
}
