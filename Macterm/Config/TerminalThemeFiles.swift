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

    /// Writes the copy of the theme `name`, and gives its path. Nil when no
    /// folder has the theme, or the copy cannot be written.
    func path(of name: String) -> String? {
        guard let text = colorLines(of: name) else { return nil }
        let copy = copies.appendingPathComponent(name)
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

    /// The color lines of the theme file `name`.
    func colorLines(of name: String) -> String? {
        guard TerminalThemeCatalog.canWrite(name), !name.contains("/"), !name.hasPrefix(".") else { return nil }
        for directory in directories {
            let path = (directory as NSString).appendingPathComponent(name)
            guard let text = try? GhosttyConfigSource.readFile(path) else { continue }
            return GhosttyMoveThemes.text(of: GhosttyMoveLine.parse(text, file: path))
        }
        return nil
    }
}

extension TerminalSettings {
    /// These settings with the path of a file in place of each theme name.
    /// A theme with no file keeps its name, and libghostty then reports it.
    @MainActor
    func withThemeFiles(_ files: TerminalThemeFiles) -> TerminalSettings {
        var settings = self
        settings.lightTheme = files.path(of: lightTheme) ?? lightTheme
        settings.darkTheme = files.path(of: darkTheme) ?? darkTheme
        return settings
    }
}
