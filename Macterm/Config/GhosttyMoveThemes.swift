import Foundation

/// The theme files that the move of the Ghostty config reads and makes
/// (`GhosttyMove`, design 022, "Themes are colors"). It only reads.
@MainActor
struct GhosttyMoveThemes {
    struct Source {
        let path: String
        let lines: [GhosttyMoveLine]
        /// A file of the user, not of the bundle.
        let isUsers: Bool
        /// It is in the folder of Macterm's own themes already.
        let isOwn: Bool
    }

    /// Where libghostty finds a theme by its name, in its order.
    let userDirectory: String
    let bundledDirectory: String?
    /// The folder of Macterm's own themes.
    let ownDirectory: String
    var read: (String) -> String? = { try? GhosttyConfigSource.readFile($0) }
    var rejectedLines: (String) -> Set<Int>

    /// The new files, by name.
    private(set) var made: [String: String] = [:]

    /// `name` is a name, or a path when it is absolute.
    func source(of name: String) -> Source? {
        let path = (name as NSString).expandingTildeInPath
        var places: [(path: String, isUsers: Bool)] = []
        if path.hasPrefix("/") {
            places = [(path, true)]
        } else if !name.contains("/") {
            // Macterm's own folder too: a tip can have the theme there.
            places = [userDirectory, ownDirectory].map { (($0 as NSString).appendingPathComponent(name), true) }
            if let bundledDirectory { places.append(((bundledDirectory as NSString).appendingPathComponent(name), false)) }
        }
        for place in places {
            guard let text = read(place.path) else { continue }
            let rejected = place.isUsers ? rejectedLines(place.path) : []
            let lines = GhosttyMoveLine.parse(text, file: place.path, rejected: rejected)
            return Source(path: place.path, lines: lines, isUsers: place.isUsers, isOwn: place.path.hasPrefix(ownDirectory + "/"))
        }
        return nil
    }

    /// The background that 1.33.2 gave the window in light mode from a theme
    /// file. Nil when it took the `background` of libghostty.
    ///
    /// The window paints the background, not libghostty. 1.33.2 took the color
    /// that a surface reported, and a surface reports only after a change of
    /// its scheme or its config. A surface starts as light, so in dark mode it
    /// reported at once, and in light mode it did not. Then 1.33.2 read the
    /// color itself (`GhosttyApp.computeResolvedThemeColors` there): from the
    /// theme file of the light side, when the last `theme` line of the root
    /// files is a `light:` and `dark:` pair. So a `background` line did not
    /// show. With one theme, with no theme line, or with a file or a color
    /// that it could not read, it took the color of libghostty, where the line
    /// wins. The terminal took all its other colors from libghostty, in both
    /// modes.
    ///
    /// The look is that of a start. After a switch of macOS from dark to
    /// light, or a reload of the config, 1.33.2 showed the line until it quit.
    func lightWindowBackground(rootLines: [GhosttyMoveLine]) -> String? {
        guard let value = rootLines.last(where: { $0.key == "theme" && $0.value?.isEmpty == false })?.value else { return nil }
        var sides: [String: String] = [:]
        for part in value.split(separator: ",") {
            let pair = part.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2, !pair[1].isEmpty { sides[pair[0].lowercased()] = pair[1] }
        }
        guard let side = sides["light"] ?? sides["dark"] else { return nil }
        // Never the user's themes folder: 1.33.2 looked in the bundle only.
        let path: String? = side.hasPrefix("/") || side.hasPrefix("~")
            ? (side as NSString).expandingTildeInPath
            : bundledDirectory.map { "\($0)/\(side)" }
        guard let path, let text = read(path) else { return nil }
        return Self.background(of: GhosttyMoveLine.parse(text, file: path))
    }

    /// The last `background` of the lines, as `#rrggbb`. Nil for a color in
    /// another form, which 1.33.2 did not read.
    static func background(of lines: [GhosttyMoveLine]) -> String? {
        guard let value = lines.last(where: { $0.key == "background" && !$0.isRejected })?.value else { return nil }
        let hex = value.hasPrefix("#") ? String(value.dropFirst()) : value
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else { return nil }
        return "#\(hex.lowercased())"
    }

    /// The text of a theme file: the lines that are colors.
    static func text(of lines: [GhosttyMoveLine]) -> String {
        lines.filter { !$0.isRejected && GhosttyMoveKeys.colors.contains($0.key) }.map { $0.text + "\n" }.joined()
    }

    /// Adds a file, and returns its name. A file that is there already stays
    /// as it is: with the same text it is used again, else the new file gets
    /// a number.
    mutating func add(_ text: String, name: String) -> String {
        let base = Self.fileName(name)
        var number = 1
        while true {
            let candidate = number == 1 ? base : "\(base) \(number)"
            let path = (ownDirectory as NSString).appendingPathComponent(candidate)
            let isThere = FileManager.default.fileExists(atPath: path)
            guard let old = made[candidate] ?? (isThere ? read(path) ?? "" : nil) else {
                made[candidate] = text
                return candidate
            }
            if old == text { return candidate }
            number += 1
        }
    }

    /// A name that the setting and the theme menus take: no path, no comma,
    /// no quote and no dot at the start.
    private static func fileName(_ name: String) -> String {
        let wrong = CharacterSet(charactersIn: "/,\"").union(.controlCharacters).union(.newlines)
        let clean = (name as NSString).lastPathComponent.components(separatedBy: wrong).joined(separator: "-")
        let trimmed = String(clean.drop { $0 == "." }).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Theme" : trimmed
    }
}
