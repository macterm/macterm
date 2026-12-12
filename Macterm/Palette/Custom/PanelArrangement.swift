import Foundation

/// Where a panel shows (design 018 §4): the project screen or Project
/// Insights. An entry of `panels:` names one with `place:`; no `place:` is
/// both.
enum PanelPlace: String, CaseIterable, Codable {
    case screen
    case insights
}

/// The size of a panel on the project screen (design 018 §1), in cells of
/// `PanelLattice`.
enum PanelSize: String, CaseIterable, Codable {
    case small
    case medium
    case large

    var span: DesktopWidgetSpan {
        switch self {
        case .small: DesktopWidgetSpan(columns: 1, rows: 1)
        case .medium: DesktopWidgetSpan(columns: 2, rows: 1)
        case .large: DesktopWidgetSpan(columns: 2, rows: 2)
        }
    }
}

/// A panel that can go into the arrangement: Macterm's own or one of an
/// installed extension. Its id is the extension's id and the panel's name
/// (`ExtensionPanel.id`), or `macterm/<name>` for Macterm's own.
struct PanelOffer: Equatable {
    let id: String
    let places: Set<PanelPlace>
    /// The size that it gets on the project screen when Macterm adds it.
    let size: PanelSize

    /// The owner of Macterm's own panels. An extension with this id has
    /// no panels (`ExtensionPanel.read`).
    static let macterm = "macterm"
    static let title = PanelOffer(id: "macterm/title", places: [.screen], size: .medium)
    static let folder = PanelOffer(id: "macterm/folder", places: [.screen], size: .medium)
    static let shortcuts = PanelOffer(id: "macterm/shortcuts", places: [.screen], size: .medium)
    static let summary = PanelOffer(id: "macterm/summary", places: [.insights], size: .medium)
    static let suggested = PanelOffer(id: "macterm/suggested", places: [.insights], size: .medium)
    static let git = PanelOffer(id: "macterm/git", places: [.insights], size: .medium)
    static let recent = PanelOffer(id: "macterm/recent", places: [.insights], size: .medium)

    /// Macterm's own panels, in the order of the default arrangement.
    static let builtIn: [PanelOffer] = [title, folder, shortcuts, summary, suggested, git, recent]

    /// The extension of a panel id: the text before the first `/`.
    static func owner(of id: String) -> String {
        String(id.prefix { $0 != "/" })
    }
}

/// The arrangement of the panels (design 018): one for all projects. The
/// project screen has a stored cell and size for each panel on the lattice
/// (`PanelLattice`). Project Insights has an order. `seen` has each panel
/// that Macterm already added, so a panel that the user removed stays
/// removed. `~/.config/macterm/panels.yaml` stores it (`PanelLayoutStore`).
struct PanelArrangement: Equatable {
    struct Placed: Equatable {
        var panel: String
        var size: PanelSize
        var cell: PanelLattice.Cell

        var area: PanelLattice.Area { PanelLattice.Area(cell: cell, span: size.span) }
    }

    var screen: [Placed]
    var insights: [String]
    var seen: [String]

    /// The arrangement that Macterm uses while there is no file (design 018
    /// §7): Title and Folder, then each extension panel for the screen at
    /// its size, and Shortcuts only when no extension panel is there, each
    /// at the first free cell in reading order. Insights: Summary,
    /// Suggested, Git, the extension panels for Insights, then Recent.
    /// `extensionOffers` are in the order of `ExtensionPanel.all`.
    static func derived(extensionOffers: [PanelOffer]) -> PanelArrangement {
        let forScreen = extensionOffers.filter { $0.places.contains(.screen) }
        var arrangement = PanelArrangement(screen: [], insights: [], seen: [])
        for offer in [PanelOffer.title, .folder] + forScreen + (forScreen.isEmpty ? [.shortcuts] : []) {
            arrangement.addToScreen(offer)
        }
        arrangement.insights = ([PanelOffer.summary, .suggested, .git]
            + extensionOffers.filter { $0.places.contains(.insights) }
            + [PanelOffer.recent]).map(\.id)
        arrangement.seen = (PanelOffer.builtIn + extensionOffers).map(\.id)
        return arrangement
    }

    /// The arrangement for the panels that are there now (design 018 §6).
    /// `stored` is the file's arrangement, nil with no file: then it is
    /// `derived`. `settled` are the extensions that are installed and
    /// whose manifest and palettes read. Only for these does Macterm know
    /// which panels they have. Macterm's own panels are always settled.
    ///
    /// - An entry of an extension that is not settled stays and draws
    ///   nothing, so a reinstall brings it back at its place and size. Its
    ///   cells stay taken.
    /// - An entry whose panel a settled extension does not have is dropped,
    ///   and goes from `seen` too. So is an entry in a place that its panel
    ///   does not offer (`place:`).
    /// - A panel that is not in `seen` goes to the first free cell in
    ///   reading order (screen) or to the end (Insights), at its size, and
    ///   joins `seen`. A panel in `seen` and in no list was removed by the
    ///   user and stays removed. `seen` names a panel, not a place: a panel
    ///   that gets a second place later is not added to it.
    /// - A panel that is twice in one list is kept once, at its first place.
    static func resolve(stored: PanelArrangement?, extensionOffers: [PanelOffer], settled: Set<String>) -> PanelArrangement {
        guard let stored else { return derived(extensionOffers: extensionOffers) }
        let offers = PanelOffer.builtIn + extensionOffers
        let places = Dictionary(offers.map { ($0.id, $0.places) }) { first, _ in first }
        let settled = settled.union([PanelOffer.macterm])
        /// Whether an entry stays in `place` (nil: in `seen`).
        func keeps(_ id: String, in place: PanelPlace?) -> Bool {
            guard settled.contains(PanelOffer.owner(of: id)) else { return true }
            guard let offered = places[id] else { return false }
            return place.map(offered.contains) ?? true
        }
        var arrangement = PanelArrangement(screen: [], insights: [], seen: [])
        var onScreen = Set<String>()
        for placed in stored.screen where keeps(placed.panel, in: .screen) && onScreen.insert(placed.panel).inserted {
            arrangement.screen.append(placed)
        }
        var inInsights = Set<String>()
        for id in stored.insights where keeps(id, in: .insights) && inInsights.insert(id).inserted {
            arrangement.insights.append(id)
        }
        var seen = Set<String>()
        for id in stored.seen where keeps(id, in: nil) && seen.insert(id).inserted {
            arrangement.seen.append(id)
        }
        for offer in offers where !seen.contains(offer.id) {
            if offer.places.contains(.screen), !onScreen.contains(offer.id) { arrangement.addToScreen(offer) }
            if offer.places.contains(.insights), !inInsights.contains(offer.id) { arrangement.insights.append(offer.id) }
            arrangement.seen.append(offer.id)
            seen.insert(offer.id)
        }
        return arrangement
    }

    /// Puts `offer` on the screen at its size, at the first free cell in
    /// reading order of the full lattice.
    private mutating func addToScreen(_ offer: PanelOffer) {
        let cell = PanelLattice.firstFree(
            offer.size.span,
            columns: PanelLattice.maximumColumns,
            occupied: screen.map(\.area)
        )
        screen.append(Placed(panel: offer.id, size: offer.size, cell: cell))
    }
}
