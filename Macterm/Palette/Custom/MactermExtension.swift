import CryptoKit
import Foundation
import Yams

/// An extension: what a user installs. A folder named by its id, holding
/// `extension.yaml` (its name, description and authors — `ExtensionManifest`),
/// a `README.md`, and its capabilities: palettes, any number of them, each a
/// YAML file in `palettes/` with its own name and description, and cards,
/// the listings of those palettes that `cards:` of `extension.yaml` names.
/// Installed whole into `~/.config/macterm/extensions/<id>/`
/// (`PaletteRegistry`); its commands reach the folder's other files through
/// `MACTERM_EXTENSION_DIR`. A later capability is another folder beside
/// `palettes/`, or another key of `extension.yaml`.
enum MactermExtension {
    static let manifestName = "extension.yaml"
    /// The record of where an installed extension came from
    /// (`ExtensionSource`). Install writes it. A folder without it is the
    /// user's own.
    static let sourceName = ".source.json"
    static let palettesFolder = "palettes"
    static let readmeName = "README.md"
    /// Where an installed extension's commands find its folder.
    static let directoryVariable = "MACTERM_EXTENSION_DIR"
    static let maxFileSize = 500_000
    static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "webp"]
    static let defaultIcon = "puzzlepiece.extension"

    /// An id: lowercase words joined by `-`.
    static func isID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-z0-9]+(-[a-z0-9]+)*/#) != nil
    }

    static func isImage(_ path: String) -> Bool {
        imageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// The edge of an icon file, in pixels: a square PNG. The card in
    /// Settings, a pill and a palette row draw it at 16 to 20 points. At 2x,
    /// that is at most 40 pixels, so 128 leaves room for a larger glyph
    /// later. One exact size makes every bundled icon look the same.
    static let iconPixelSize = 128

    /// Whether an `icon` names a file in the extension's folder and not an
    /// SF Symbol: the value ends in `.png`. No SF Symbol name does. The same
    /// rule holds for the manifest and for the icons of a palette.
    static func isIconFile(_ icon: String) -> Bool {
        (icon as NSString).pathExtension.lowercased() == "png"
    }

    /// Whether an icon file's path stays inside the extension's folder:
    /// relative, with no `..` and no empty part.
    static func isIconPath(_ path: String) -> Bool {
        !path.hasPrefix("/") && !path.split(separator: "/", omittingEmptySubsequences: false)
            .contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    /// What an extension shows as its icon: its SF Symbol, its icon file, or
    /// the default. `file` reads a file of the extension by its path. A
    /// name that is not an SF Symbol on this Mac, and an icon file that is
    /// missing or not a PNG of exactly `iconPixelSize`, give the default icon
    /// and the reason.
    static func icon(of manifest: ExtensionManifest?, file: (String) -> Data?) -> (icon: PaletteIcon, problem: String?) {
        guard let name = manifest?.icon else { return (.symbol(defaultIcon), nil) }
        guard isIconFile(name) else {
            if let problem = SFSymbolNames.problem(name) { return (.symbol(defaultIcon), problem) }
            return (.symbol(name), nil)
        }
        guard let data = file(name) else { return (.symbol(defaultIcon), "icon: no file \(name)") }
        if let problem = iconFileProblem(name, data: data) { return (.symbol(defaultIcon), problem) }
        return (.image(data), nil)
    }

    /// Why the bytes of an icon file can't be drawn: they are not a PNG of
    /// exactly `iconPixelSize`. One rule for the icon of a manifest and the
    /// icons of a palette (`ExtensionIconFiles`).
    static func iconFileProblem(_ name: String, data: Data) -> String? {
        guard let size = pngSize(data), size.width == iconPixelSize, size.height == iconPixelSize else {
            return "icon: \(name) is not a PNG of \(iconPixelSize)×\(iconPixelSize) pixels"
        }
        return nil
    }

    /// Where an extension keeps its screenshots, and what they must be: PNGs
    /// of exactly `screenshotPixelSize`, at most `maxScreenshots` of them, so
    /// every extension's look the same size in the gallery whatever the theme
    /// behind them. The size is the command palette framed with room around
    /// it at 2x (`screenshotPointSize`) — what Capture Palette
    /// (`PaletteScreenshot`) writes, as Raycast's Window Capture writes its
    /// store's 2000×1250.
    static let screenshotsFolder = "screenshots"
    static let screenshotPointSize = CGSize(width: 800, height: 500)
    static let screenshotPixelSize = (width: 1600, height: 1000)
    static let maxScreenshots = 6
    /// The space above the palette (its breadcrumb row included) in a
    /// screenshot; the rest of the height falls below it.
    static let screenshotTopMargin: CGFloat = 36

    static func isScreenshot(_ path: String) -> Bool {
        path.hasPrefix(screenshotsFolder + "/") && (path as NSString).pathExtension.lowercased() == "png"
            && !path.dropFirst(screenshotsFolder.count + 1).contains("/")
    }

    /// The screenshots that the card of an extension shows, from the paths
    /// of its files: the order that its README shows them in, then the
    /// others by name, at most `maxScreenshots`. The README of each
    /// extension shows its main screen first, and a file name says nothing
    /// about the order (`branch.png` sorts before `branches.png`).
    static func screenshots(in paths: some Sequence<String>, readme: String?) -> [String] {
        let all = Set(paths.filter(isScreenshot))
        var ordered: [String] = []
        for match in (readme ?? "").matches(of: #/screenshots/[^\s)"'>]+/#) {
            let path = String(match.output)
            if all.contains(path), !ordered.contains(path) { ordered.append(path) }
        }
        ordered += all.subtracting(ordered).sorted()
        return Array(ordered.prefix(maxScreenshots))
    }

    /// The part of the screen a screenshot of a palette at `palette` shows,
    /// both in AppKit's screen coordinates: `screenshotPointSize`, centred on
    /// the palette across, `screenshotTopMargin` above it, and moved onto
    /// `screen` where it would run off an edge.
    static func screenshotRect(around palette: CGRect, in screen: CGRect) -> CGRect {
        let size = screenshotPointSize
        var rect = CGRect(
            x: palette.midX - size.width / 2,
            y: palette.maxY + screenshotTopMargin - size.height,
            width: size.width,
            height: size.height
        )
        rect.origin.x = min(max(rect.minX, screen.minX), screen.maxX - size.width)
        rect.origin.y = min(max(rect.minY, screen.minY), screen.maxY - size.height)
        return rect
    }

    /// A PNG's width and height, read from its header; nil when `data` isn't
    /// a PNG.
    static func pngSize(_ data: Data) -> (width: Int, height: Int)? {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let bytes = [UInt8](data.prefix(24))
        guard bytes.count == 24, Array(bytes[0 ..< 8]) == signature, bytes[12 ..< 16].elementsEqual("IHDR".utf8) else { return nil }
        let int = { (at: Int) in bytes[at ..< at + 4].reduce(0) { $0 << 8 | Int($1) } }
        return (int(16), int(20))
    }

    /// The first `screenshot-<n>.png` not taken in `folder`.
    static func nextScreenshotName(in folder: URL) -> String {
        var index = 1
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent("screenshot-\(index).png").path) {
            index += 1
        }
        return "screenshot-\(index).png"
    }

    /// Whether `path` (relative to the extension's folder) is one of its
    /// palettes: a `.yaml` or `.yml` directly in `palettes/`.
    static func isPalette(_ path: String) -> Bool {
        let prefix = palettesFolder + "/"
        guard path.hasPrefix(prefix) else { return false }
        let name = path.dropFirst(prefix.count)
        return !name.contains("/") && ["yaml", "yml"].contains((String(name) as NSString).pathExtension.lowercased())
    }

    /// The id a palette of extension `id` goes by — in bindings, the CLI and
    /// every lookup: `<extension>/<file stem>`, so the palettes of two
    /// extensions never share an id.
    static func paletteID(extensionID id: String, path: String) -> String {
        "\(id)/\(paletteStem(path: path))"
    }

    /// The name of a palette in its extension: its file name with no
    /// extension. A palette's id ends in it, and a card names a palette by it.
    static func paletteStem(path: String) -> String {
        ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    /// A README's first paragraph, for the gallery: the first block of text
    /// that isn't a heading, its lines joined.
    static func summary(readme: String) -> String? {
        let paragraphs = readme.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("![") }
        return paragraphs.first?.split(separator: "\n").joined(separator: " ")
    }
}

/// Where an installed extension came from: the repository, and each of its
/// files as Install wrote it, by path, as a Git blob SHA. Install writes it
/// to `MactermExtension.sourceName` in the folder of the extension. With it,
/// Macterm can tell two things without Git: whether the user changed the
/// copy (the files on disk differ from `files`), and whether the repository
/// changed it (the tree of `main` differs from `files`). Uninstall moves it
/// to the Trash with the folder. A user who deletes it makes the copy their
/// own.
struct ExtensionSource: Codable, Equatable {
    var repository: String
    var ref: String
    var files: [String: String]

    static func read(in folder: URL) -> ExtensionSource? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(MactermExtension.sourceName)) else { return nil }
        return try? JSONDecoder().decode(ExtensionSource.self, from: data)
    }

    func write(in folder: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: folder.appendingPathComponent(MactermExtension.sourceName))
    }

    /// Whether the user changed the copy in `folder`, whose files are now
    /// `current`. An extension with no record has nothing to differ from.
    ///
    /// A file can differ from the record with no change of the user: a
    /// Macterm before the SHA check could write an old file and record the
    /// new SHA. Install writes the record after every file. So Macterm wrote
    /// a differing file when neither its modification time nor its status
    /// change time is after those of the record. An edit moves the first. A
    /// file that is moved or copied in can keep its modification time, but
    /// not its status change time. A folder that is moved in gets a new
    /// status change time and its files do not, so each folder between the
    /// file and `folder` counts too. A file that is added or removed is a
    /// change of the user. When in doubt, the answer is yes.
    func isModified(_ current: [String: String], in folder: URL) -> Bool {
        if current == files { return false }
        guard Set(current.keys) == Set(files.keys),
              let record = FileTimes(folder.appendingPathComponent(MactermExtension.sourceName))
        else { return true }
        return current.contains { path, sha in
            guard sha != files[path] else { return false }
            var relative = path
            while !relative.isEmpty {
                guard let times = FileTimes(folder.appendingPathComponent(relative)) else { return true }
                if times.modified > record.modified || times.statusChanged > record.statusChanged { return true }
                relative = (relative as NSString).deletingLastPathComponent
            }
            return false
        }
    }

    /// The two times of a file that `stat` gives.
    private struct FileTimes {
        let modified: (Int, Int)
        let statusChanged: (Int, Int)

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            modified = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
            statusChanged = (info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec)
        }
    }

    /// The Git blob SHA of `data`, as the Git Trees API reports it for a file:
    /// SHA-1 of `blob <size>\0` and the bytes.
    static func blobSHA(_ data: Data) -> String {
        var hash = Insecure.SHA1()
        hash.update(data: Data("blob \(data.count)\0".utf8))
        hash.update(data: data)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Every file in `folder` that is not hidden, by path, as a Git blob SHA.
    /// Hidden files (the source record, `.DS_Store`) are not part of an
    /// extension.
    static func files(in folder: URL) -> [String: String] {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        var files: [String: String] = [:]
        let enumerator = FileManager.default.enumerator(
            at: folder.resolvingSymlinksInPath(),
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        while let url = enumerator?.nextObject() as? URL {
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let data = try? Data(contentsOf: url)
            else { continue }
            files[String(url.standardizedFileURL.path.dropFirst(root.count))] = blobSHA(data)
        }
        return files
    }
}

/// The icon files of an extension: each PNG in its folder that is not a
/// screenshot, read when the store loads the extension. A node, an item or
/// a listing row of a palette names one by its path in the folder, the rule
/// of the manifest's `icon` (`MactermExtension.icon(of:file:)`). A listing
/// row resolves its `icon:` path for each row, so a row picks its image by
/// its data. A view never reads a file.
struct ExtensionIconFiles: Equatable {
    /// The PNGs of exactly `MactermExtension.iconPixelSize`, by path.
    private(set) var images: [String: Data] = [:]
    /// Each other PNG, by path: why it can't be drawn.
    private(set) var problems: [String: String] = [:]

    static let none = ExtensionIconFiles()

    init() {}

    /// `read` gives the bytes of a file by its path in the folder.
    init(paths: some Sequence<String>, read: (String) -> Data?) {
        for path in paths where MactermExtension.isIconFile(path) && !MactermExtension.isScreenshot(path) {
            guard let data = read(path) else { continue }
            if let problem = MactermExtension.iconFileProblem(path, data: data) {
                problems[path] = problem
            } else {
                images[path] = data
            }
        }
    }

    /// What a palette draws for an `icon:` value: an SF Symbol, an icon
    /// file, or nothing for a file that the extension has no good copy of.
    /// A wrong glyph is worse than none, so a missing file gets no stand-in.
    func icon(_ name: String) -> PaletteIcon? {
        guard MactermExtension.isIconFile(name) else { return .symbol(name) }
        return images[name].map(PaletteIcon.image)
    }

    /// Why an `icon:` value draws no glyph: a name that is not an SF Symbol
    /// on this Mac, or a file that is outside the folder, missing, or not a
    /// PNG of `MactermExtension.iconPixelSize`.
    func problem(_ name: String) -> String? {
        guard MactermExtension.isIconFile(name) else { return SFSymbolNames.problem(name) }
        guard MactermExtension.isIconPath(name) else { return "icon: \(name) is not a path inside the extension folder" }
        if images[name] != nil { return nil }
        return problems[name] ?? "icon: no file \(name)"
    }
}

/// `extension.yaml`: the extension as a whole, as opposed to its
/// capabilities — what the gallery shows (name, description, icon) and who
/// maintains it, by GitHub username. The icon is an SF Symbol name, or the
/// path of a PNG in the extension's folder (`MactermExtension.icon(of:file:)`).
/// The card and every palette of the extension show it.
struct ExtensionManifest: Codable, Equatable {
    var name: String
    var description: String
    var icon: String?
    /// The GitHub usernames of the maintainers. Optional for an extension
    /// that you write for yourself. `CustomPaletteFileTests` requires it for
    /// each extension in the repository.
    var authors: [String]
    /// The cards of the extension (design 017): each one shows the rows of
    /// one listing node of one of its palettes. `parse` checks each entry
    /// alone. `cardProblem(palettes:)` checks it against the palettes.
    var cards: [Card]

    /// One entry of `cards:`. `palette` is the stem of a file in
    /// `palettes/`, `node` a node of it with a `list:` (the palette's root
    /// when absent), and `every` how often the rows run again. `place` is
    /// where it can show (both places when absent), `size` the size that
    /// it gets on the project screen when Macterm adds it (design 018),
    /// `sizes` the sizes that it can have (all when absent), and
    /// `template` how it draws the rows (a list when absent). `at` is what
    /// differs at a size, and `replaces` the older cards that it takes the
    /// place of (issue 1365).
    struct Card: Codable, Equatable {
        var name: String
        var palette: String
        var node: String?
        var every: String?
        var place: String?
        var size: String?
        var sizes: [String]?
        var template: String?
        var at: [String: AtSize]?
        var replaces: [Replaced]?

        static let keys: Set<String> = ["name", "palette", "node", "every", "place", "size", "sizes", "template", "at", "replaces"]

        /// An entry of `at:`: the node and the template at one size. What it
        /// leaves out is that of the card.
        struct AtSize: Codable, Equatable {
            var node: String?
            var template: String?

            static let keys: Set<String> = ["node", "template"]
        }

        /// An entry of `replaces:`: the id of an older card, of this
        /// extension or not (`<extension id>/<name>`), and the size that
        /// this card gets in its place (the stored size when absent).
        struct Replaced: Codable, Equatable {
            var card: String
            var size: String?

            static let keys: Set<String> = ["card", "size"]
        }

        /// The card with the node and the template of `at:` for `size`.
        /// Itself when `at:` does not name the size.
        func shown(at size: String) -> Card {
            guard let view = at?[size] else { return self }
            var card = self
            card.node = view.node ?? node
            card.template = view.template ?? template
            return card
        }

        /// The first key of an entry of `cards:` that Macterm does not
        /// know, with the path to it.
        static func strayKey(in card: [String: Any]) -> String? {
            func stray(_ map: Any?, _ keys: Set<String>) -> String? {
                (map as? [String: Any])?.keys.filter { !keys.contains($0) && $0 != "<<" }.min()
            }
            if let key = stray(card, keys) { return key }
            for (size, view) in (card["at"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }) {
                if let key = stray(view, AtSize.keys) { return "at: \(size): \(key)" }
            }
            for (index, old) in (card["replaces"] as? [Any] ?? []).enumerated() {
                if let key = stray(old, Replaced.keys) { return "replaces[\(index)]: \(key)" }
            }
            return nil
        }

        /// `place:`: both places when absent. `parse` refused any other value.
        var places: Set<CardPlace> {
            place.flatMap(CardPlace.init(rawValue:)).map { [$0] } ?? Set(CardPlace.allCases)
        }

        /// `size:`: medium when absent. `parse` refused any other value.
        var cardSize: CardSize {
            size.flatMap(CardSize.init(rawValue:)) ?? .medium
        }

        /// `sizes:`, from small to large: every size of an extension card
        /// when absent. `parse` refused any other value.
        var cardSizes: [CardSize] {
            guard let sizes else { return CardSize.extensionSizes }
            return CardSize.extensionSizes.filter { sizes.contains($0.rawValue) }
        }

        /// `template:`: a list when absent. `parse` refused any other value.
        var cardTemplate: CardTemplate {
            template.flatMap(CardTemplate.init(rawValue:)) ?? .list
        }

        /// When a card runs again with no `every:`, in seconds.
        static let defaultInterval: TimeInterval = 60
        /// The shortest `every:`: the interval at which Project Insights
        /// reads git.
        static let shortestInterval: TimeInterval = 15

        /// `every:` in seconds: the default when absent. `parse` refused
        /// any other value than a whole number of `s` or `m`.
        var interval: TimeInterval {
            every.flatMap(Self.seconds(of:)) ?? Self.defaultInterval
        }

        /// A duration as `<n>s` or `<n>m`; nil for any other text.
        static func seconds(of text: String) -> TimeInterval? {
            guard let match = text.wholeMatch(of: #/([0-9]+)(s|m)/#), let count = Int(match.output.1) else { return nil }
            return TimeInterval(count) * (match.output.2 == "m" ? 60 : 1)
        }
    }

    init(name: String, description: String, icon: String? = nil, authors: [String] = [], cards: [Card] = []) {
        self.name = name
        self.description = description
        self.icon = icon
        self.authors = authors
        self.cards = cards
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        description = try container.decode(String.self, forKey: .description)
        icon = try container.decodeIfPresent(String.self, forKey: .icon)
        authors = try container.decodeIfPresent([String].self, forKey: .authors) ?? []
        cards = try container.decodeIfPresent([Card].self, forKey: .cards) ?? []
    }

    static let keys: Set<String> = ["name", "description", "icon", "authors", "cards"]

    static func parse(yaml: String) throws -> ExtensionManifest {
        let manifest: ExtensionManifest
        do {
            manifest = try YAMLDecoder().decode(ExtensionManifest.self, from: yaml)
        } catch {
            throw CustomPaletteError.parse(underlying: error)
        }
        let file = MactermExtension.manifestName
        if let root = (try? Yams.load(yaml: yaml, Resolver.basic.appending(.merge))) as? [String: Any] {
            if let stray = root.keys.filter({ !keys.contains($0) && $0 != "<<" }).min() {
                throw CustomPaletteError.invalid("\(file): \(stray): no such key")
            }
            for (index, value) in (root["cards"] as? [Any] ?? []).enumerated() {
                guard let card = value as? [String: Any], let stray = Card.strayKey(in: card) else { continue }
                throw CustomPaletteError.invalid("\(file): cards[\(index)]: \(stray): no such key")
            }
        }
        if manifest.name.trimmingCharacters(in: .whitespaces).isEmpty { throw CustomPaletteError.invalid("\(file): name: is empty") }
        if manifest.description.trimmingCharacters(in: .whitespaces).isEmpty {
            throw CustomPaletteError.invalid("\(file): description: is empty")
        }
        if let icon = manifest.icon, MactermExtension.isIconFile(icon), !MactermExtension.isIconPath(icon) {
            throw CustomPaletteError.invalid("\(file): icon: \(icon) is not a path inside the extension folder")
        }
        for author in manifest.authors where !isGitHubUsername(author) {
            throw CustomPaletteError.invalid("\(file): authors: \(author) is not a GitHub username")
        }
        for (index, card) in manifest.cards.enumerated() {
            let place = "\(file): cards[\(index)]"
            if card.name.trimmingCharacters(in: .whitespaces).isEmpty { throw CustomPaletteError.invalid("\(place): name: is empty") }
            // The name is part of the card's id (`ExtensionCard.id`).
            if let first = manifest.cards.firstIndex(where: { $0.name == card.name }), first < index {
                throw CustomPaletteError.invalid("\(place): name: \(card.name) is also the name of cards[\(first)]")
            }
            if let value = card.place, CardPlace(rawValue: value) == nil {
                throw CustomPaletteError.invalid("\(place): place: must be screen or insights")
            }
            if let value = card.size, !isCardSize(value) {
                throw CustomPaletteError.invalid("\(place): size: must be small, medium or large")
            }
            if let sizes = card.sizes, sizes.isEmpty || !sizes.allSatisfy(isCardSize) {
                throw CustomPaletteError.invalid("\(place): sizes: must be one or more of small, medium and large")
            }
            // `size:` is medium when absent.
            if !card.cardSizes.contains(card.cardSize) {
                throw CustomPaletteError.invalid("\(place): size: \(card.cardSize.rawValue) is not in sizes:")
            }
            if let value = card.template, CardTemplate(rawValue: value) == nil {
                throw CustomPaletteError.invalid("\(place): template: must be list or stats")
            }
            for (size, view) in (card.at ?? [:]).sorted(by: { $0.key < $1.key }) {
                guard isCardSize(size) else {
                    throw CustomPaletteError.invalid("\(place): at: \(size): must be small, medium or large")
                }
                if let value = view.template, CardTemplate(rawValue: value) == nil {
                    throw CustomPaletteError.invalid("\(place): at: \(size): template: must be list or stats")
                }
            }
            for (number, old) in (card.replaces ?? []).enumerated() {
                let entry = "\(place): replaces[\(number)]"
                let parts = old.card.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty }) else {
                    throw CustomPaletteError.invalid("\(entry): card: \(old.card) is not <extension id>/<name>")
                }
                if let value = old.size, !isCardSize(value) {
                    throw CustomPaletteError.invalid("\(entry): size: must be small, medium or large")
                }
            }
            if let every = card.every {
                guard let seconds = Card.seconds(of: every) else {
                    throw CustomPaletteError.invalid("\(place): every: \(every) is not a time such as 60s or 5m")
                }
                if seconds < Card.shortestInterval {
                    throw CustomPaletteError.invalid("\(place): every: \(every) is shorter than \(Int(Card.shortestInterval))s")
                }
            }
        }
        return manifest
    }

    /// Whether a manifest can name `value` as a size.
    private static func isCardSize(_ value: String) -> Bool {
        CardSize(rawValue: value).map(CardSize.extensionSizes.contains) == true
    }

    /// The first card that does not point at a listing node of this
    /// extension, or a stats card whose node gives no number (no
    /// `detail:`), also at a size of its `at:`. `palettes` are its palettes by file stem. The callers ask
    /// only when every palette read, because a palette that did not read is
    /// the problem of its own file.
    func cardProblem(palettes: [String: CustomPalette]) -> String? {
        for (index, card) in cards.enumerated() {
            let place = "\(MactermExtension.manifestName): cards[\(index)]"
            guard let palette = palettes[card.palette] else {
                return "\(place): no palette \"\(card.palette)\" in this extension"
            }
            let views = [(place, card)] + (card.at ?? [:]).keys.sorted().map { ("\(place): at: \($0)", card.shown(at: $0)) }
            for (place, card) in views {
                if let problem = Self.nodeProblem(of: card, in: palette) { return "\(place): \(problem)" }
            }
        }
        return nil
    }

    /// Why the node of `card` cannot give its rows.
    private static func nodeProblem(of card: Card, in palette: CustomPalette) -> String? {
        let name = card.node ?? palette.root
        guard let node = palette.nodes[name] else { return "node \"\(name)\" is not in palette \"\(card.palette)\"" }
        guard let listing = node.listing else { return "node \"\(name)\" has no list:" }
        if card.cardTemplate == .stats, listing.detail == nil {
            return "node \"\(name)\" has no detail: for the number of a stat"
        }
        return nil
    }

    /// GitHub's rule: letters, digits and single hyphens, not at either end,
    /// at most 39 characters.
    static func isGitHubUsername(_ name: String) -> Bool {
        name.count <= 39 && name.wholeMatch(of: #/[A-Za-z0-9]+(-[A-Za-z0-9]+)*/#) != nil
    }
}
