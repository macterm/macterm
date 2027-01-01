import Foundation
@testable import Macterm
import Testing

/// The files of What's New in Macterm v2 and the rule of a launch (design 019
/// §6).
struct WhatsNewTests {
    private static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Macterm/WhatsNew", directoryHint: .isDirectory)

    private static func text(_ language: String) throws -> String {
        try String(contentsOf: folder.appending(path: "\(language)/WhatsNew.md"), encoding: .utf8)
    }

    /// The shape of a file: each heading level, list item and clip, in
    /// order, without the words.
    private static func shape(_ text: String) -> [String] {
        text.split(separator: "\n").compactMap { line in
            if line.hasPrefix("#") { return String(line.prefix { $0 == "#" }) }
            if let level = line.firstMatch(of: #/^<h([1-6])/#)?.1, let count = Int(level) {
                return String(repeating: "#", count: count)
            }
            if line.hasPrefix("- ") { return "-" }
            if let clip = line.firstMatch(of: #/src="([^"]+)"/#) { return String(clip.1) }
            return nil
        }
    }

    @Test(arguments: ["ko", "zh-Hans"])
    func each_translation_has_the_headings_items_and_clips_of_english_in_order(_ language: String) throws {
        let english = try Self.shape(Self.text("en"))
        #expect(!english.isEmpty)
        #expect(try Self.shape(Self.text(language)) == english)
    }

    /// A line of words that is the same as an English line was not
    /// translated. The markup (the title block, the clips) is the same in
    /// each file.
    @Test(arguments: ["ko", "zh-Hans"])
    func no_line_of_a_translation_is_still_english(_ language: String) throws {
        let english = try Set(Self.words(Self.text("en")))
        let words = try Self.words(Self.text(language))
        #expect(!words.contains { english.contains($0) })
        #expect(!words.contains { $0.allSatisfy(\.isASCII) })
    }

    /// The lines with words: not empty and not only a tag.
    /// The text of each line, with no HTML tags, so that a title in a tag
    /// line counts and a tag alone does not.
    private static func words(_ text: String) -> [String] {
        text.split(separator: "\n")
            .map { $0.replacing(#/<[^>]*>/#, with: "").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The title block of each file is the README's: the app icon, the
    /// title and one line, centered (Ethan, UI review of issue 1010). The
    /// icon is a paragraph of its own, so that the paragraph space is
    /// between it and the title (UI review 1108).
    @Test(arguments: WhatsNew.languages)
    func each_file_starts_with_the_centered_icon_and_title(_ language: String) throws {
        let lines = try Self.text(language).split(separator: "\n", omittingEmptySubsequences: false)
        #expect(Array(lines.prefix(3)) == [#"<p align="center">"#, #"  <img src="../icon.png" width="80" alt="" />"#, "</p>"])
        let title = try #require(lines.dropFirst(3).first { !$0.isEmpty })
        #expect(title.hasPrefix(#"<h1 align="center">"#) && title.hasSuffix("</h1>"))
        #expect(lines.dropFirst(4).contains(#"<p align="center">"#))
    }

    @Test
    func each_language_of_the_app_has_a_file() {
        for language in WhatsNew.languages {
            #expect(FileManager.default.fileExists(atPath: Self.folder.appending(path: "\(language)/WhatsNew.md").path))
        }
        #expect(WhatsNew.languages.first == "en")
    }

    @Test
    func the_language_is_the_first_of_the_users_languages_with_a_file() {
        #expect(WhatsNew.language(preferences: ["ko-KR", "en"]) == "ko")
        #expect(WhatsNew.language(preferences: ["zh-Hans-CN"]) == "zh-Hans")
        #expect(WhatsNew.language(preferences: ["fr-FR", "zh-Hans"]) == "zh-Hans")
        #expect(WhatsNew.language(preferences: ["fr-FR"]) == "en")
    }

    @Test
    func the_app_has_the_file_and_its_clips() throws {
        let url = try #require(WhatsNew.fileURL(language: "en"))
        #expect(FileManager.default.fileExists(atPath: url.path))
        let clip = url.deletingLastPathComponent().appending(path: "../clips/01-nested-projects.mp4").standardizedFileURL
        #expect(FileManager.default.fileExists(atPath: clip.path))
        let icon = url.deletingLastPathComponent().appending(path: "../icon.png").standardizedFileURL
        #expect(FileManager.default.fileExists(atPath: icon.path))
    }

    @Test
    func no_record_opens_it_and_a_fresh_install_does_not() {
        #expect(WhatsNew.launchAction(seen: nil, freshInstall: false) == .open)
        #expect(WhatsNew.launchAction(seen: nil, freshInstall: true) == .record)
    }

    /// It opens by itself one time only (issue 1577): a record of any
    /// version, also one that a v2 tip wrote, shows nothing. Only an open
    /// that failed is tried again.
    @Test
    func any_record_but_a_failed_open_shows_nothing() {
        #expect(WhatsNew.launchAction(seen: WhatsNew.seenMark, freshInstall: false) == .nothing)
        #expect(WhatsNew.launchAction(seen: WhatsNew.seenMark, freshInstall: true) == .nothing)
        #expect(WhatsNew.launchAction(seen: 2, freshInstall: false) == .nothing)
        #expect(WhatsNew.launchAction(seen: -1, freshInstall: false) == .nothing)
        #expect(WhatsNew.launchAction(seen: WhatsNew.notShownMark, freshInstall: false) == .open)
        // The values that v2 builds before issue 1577 wrote: 1 after they
        // showed the file, 0 after an open that failed.
        #expect(WhatsNew.launchAction(seen: 1, freshInstall: false) == .nothing)
        #expect(WhatsNew.launchAction(seen: 0, freshInstall: false) == .open)
    }
}
