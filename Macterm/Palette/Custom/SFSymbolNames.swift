import AppKit

/// Whether an icon name of an extension is an SF Symbol. A name that is not
/// one draws an empty icon with no error, so the validator refuses it.
enum SFSymbolNames {
    /// Whether this Mac has a symbol of that name. AppKit answers for the
    /// running macOS only, and accepts the old name of a renamed symbol. A
    /// name of a newer macOS is therefore refused here too: it would draw
    /// nothing on this Mac.
    static func exists(_ name: String) -> Bool {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil
    }

    /// The first macOS release that has the symbol (`"14.0"`), from the
    /// system's `name_availability.plist`, which lists each symbol and the
    /// old name of each renamed one. Nil when the file does not list the
    /// name, or cannot be read. The file of this Mac lists only the symbols
    /// up to this macOS, so it cannot answer whether an older macOS lacks a
    /// name that this Mac also lacks: use it only for a name that `exists`.
    static func firstMacOSRelease(of name: String) -> String? {
        guard let availability, let year = availability.symbols[name] else { return nil }
        return availability.releases[year]
    }

    /// Whether macOS `release` has the symbol, so that an extension that
    /// names it draws its icon on every macOS from that release on.
    static func isAvailable(_ name: String, onMacOS release: String) -> Bool {
        guard let first = firstMacOSRelease(of: name) else { return false }
        return first.compare(release, options: .numeric) != .orderedDescending
    }

    private static let availabilityURL = URL(
        fileURLWithPath: "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist"
    )

    /// The symbol names with the year of their release, and the macOS
    /// release of each year.
    private static let availability: (symbols: [String: String], releases: [String: String])? = {
        guard let data = try? Data(contentsOf: availabilityURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let symbols = plist["symbols"] as? [String: String],
              let years = plist["year_to_release"] as? [String: [String: String]]
        else { return nil }
        return (symbols, years.compactMapValues { $0["macOS"] })
    }()
}
