import Foundation
import os

private let logger = Logger(subsystem: appBundleID, category: "TerminalThemeFiles")

/// The theme files that libghostty loads. Macterm gives it a copy with the
/// color lines only, in the app's data folder, by its absolute path:
///
/// - A theme file can set any key of ghostty, also `command`. The files in
///   `~/.config/macterm/themes/` can come from another Mac or from a site.
/// - For a name, libghostty looks first in the themes folder of Ghostty.
@MainActor
struct TerminalThemeFiles {
    static var shared: TerminalThemeFiles {
        TerminalThemeFiles(
            directories: TerminalThemeCatalog.directories,
            copies: FileStorage.appSupportDirectory().appendingPathComponent("themes", isDirectory: true)
        )
    }

    /// Where a theme name is looked up, first folder first.
    let directories: [String]
    let copies: URL
    /// The folder of the themes in the app.
    var bundled: String? = TerminalThemeCatalog.bundledDirectory

    /// Writes the copy of the theme `name`, and gives its path. Nil when no
    /// folder has the theme, or the copy cannot be written. `name` can also
    /// be a path: a value of a build before `settings.yaml`, which has no
    /// form for one.
    func path(of name: String) -> String? {
        guard let text = colorLines(of: name) else { return nil }
        let copy = copies.appendingPathComponent(name.replacingOccurrences(of: "/", with: "%"))
        // An unchanged copy stays: each load asks for it.
        if (try? String(contentsOf: copy, encoding: .utf8)) == text { return copy.path }
        do {
            try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: copy, options: .atomic)
        } catch {
            logger.error("cannot write the theme \(name, privacy: .public): \(EnglishErrorText.describe(error), privacy: .public)")
            return nil
        }
        return copy.path
    }

    /// The path of the copy, or of the bundled file of Macterm's theme when
    /// there is no copy. Never a name: libghostty would look for it in
    /// the folder of Ghostty too.
    func pathOrDefault(of name: String) -> String {
        path(of: name) ?? ((bundled ?? "/") as NSString).appendingPathComponent(TerminalSettings.defaults.darkTheme)
    }

    /// The color lines of the theme file `name`.
    func colorLines(of name: String) -> String? {
        let file = (name as NSString).expandingTildeInPath
        let isPath = file.hasPrefix("/")
        guard TerminalThemeCatalog.canWrite(name), isPath || !name.contains("/"), !name.hasPrefix(".") else { return nil }
        let paths = isPath ? [file] : directories.map { ($0 as NSString).appendingPathComponent(name) }
        for path in paths {
            guard let text = try? GhosttyConfigSource.readFile(path) else { continue }
            return GhosttyMoveThemes.text(of: GhosttyMoveLine.parse(text, file: path))
        }
        return nil
    }
}

extension TerminalSettings {
    /// These settings with the path of a file in place of each theme name.
    @MainActor
    func withThemeFiles(_ files: TerminalThemeFiles) -> TerminalSettings {
        var settings = self
        settings.lightTheme = files.pathOrDefault(of: lightTheme)
        settings.darkTheme = files.pathOrDefault(of: darkTheme)
        return settings
    }
}
