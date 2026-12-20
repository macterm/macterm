import CryptoKit
import Foundation
import ImageIO
import Testing

/// The images of the app icon's fixed color themes (`Macterm/AppIconThemes`),
/// which `scripts/app-icon/themes.sh` draws.
struct AppIconThemesTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static let images = ["black", "white"].flatMap { theme in
        ["light", "dark"].map { "app-icon-\(theme)-\($0)" }
    }

    /// The sources of the images, in the order of `sources` in
    /// `scripts/app-icon/themes.swift`.
    private static func sources() throws -> [String] {
        let assets = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Macterm/AppIcon.icon/Assets").path)
        return ["Macterm/AppIcon.icon/icon.json"]
            + assets.filter { $0.hasSuffix(".png") }.sorted().map { "Macterm/AppIcon.icon/Assets/\($0)" }
            + ["scripts/app-icon/themes.swift", "IconRenderer/main.swift"]
    }

    @Test
    func the_images_are_drawn_from_the_current_icon() throws {
        let stamp = try Self.sources().map { path in
            let data = try Data(contentsOf: Self.root.appending(path: path))
            return "\(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())  \(path)\n"
        }.joined()
        let saved = try String(contentsOf: Self.root.appending(path: "Macterm/AppIconThemes/sources.sha256"), encoding: .utf8)
        #expect(
            saved == stamp,
            "The app icon, its theme colors or the helper changed. Run scripts/app-icon/themes.sh and commit Macterm/AppIconThemes."
        )
    }

    @Test(arguments: images)
    func the_app_carries_each_image(_ name: String) throws {
        let url = try #require(Bundle.main.url(forResource: name, withExtension: "png"))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == 512 && image.height == 512)
    }
}
