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

    /// The sources of the images, then the images, in the order of the stamp
    /// that `scripts/app-icon/themes.swift` writes.
    private static func stampedFiles() throws -> [String] {
        let folder = "Macterm/AppIcon.icon/Assets"
        let assets = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)
        return ["Macterm/AppIcon.icon/icon.json"]
            + assets.filter { !$0.hasPrefix(".") }.sorted().map { "\(folder)/\($0)" }
            + [
                "scripts/app-icon/themes.swift",
                "Macterm/App/AdaptiveIconRequest.swift",
                "IconRenderer/main.swift",
                "IconRenderer/RequiredSymbols.swift",
                "IconRenderer/PrivateInterfaces/IconRendering.swiftmodule/arm64-apple-macos.swiftinterface",
                "IconRenderer/PrivateInterfaces/CoreUIPrivate/CoreUIPrivate.h",
            ]
            + images.map { "Macterm/AppIconThemes/\($0).png" }
    }

    /// A changed source with old images, and an image that is not the one
    /// that the script drew, both fail.
    @Test
    func the_images_are_drawn_from_the_current_icon() throws {
        let stamp = try Self.stampedFiles().map { path in
            let data = try Data(contentsOf: Self.root.appending(path: path))
            return "\(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())  \(path)\n"
        }.joined()
        let saved = try String(contentsOf: Self.root.appending(path: "Macterm/AppIconThemes/sources.sha256"), encoding: .utf8)
        #expect(
            saved == stamp,
            "A source of the theme images, or an image, changed. Run scripts/app-icon/themes.sh and commit Macterm/AppIconThemes."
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
