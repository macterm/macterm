// Draws the app icon in its fixed color themes, Black and White (design 020):
// Macterm/AppIconThemes/app-icon-<theme>-<light|dark>.png, and the stamp
// Macterm/AppIconThemes/sources.sha256.
//
// The colors of a fixed theme never change, so the app carries the images and
// draws nothing at run time. `macterm-icon-renderer` (the adaptive icon's
// helper) draws them from the compiled `AppIcon.icon` of a Debug build, with
// real Liquid Glass. The stamp is the hash of the sources of the images
// (`sources`). `AppIconThemesTests` computes it again and fails when the icon,
// these colors or the helper changed and the images did not.
//
// The script compiles with `Macterm/App/AdaptiveIconRequest.swift`, so the
// requests have the helper's own type. `scripts/app-icon/themes.sh` runs it.
//
// Usage: themes <repository root> <macterm-icon-renderer> <Assets.car>

import CryptoKit
import Foundation

typealias Color = AdaptiveIconRequest.Color

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("themes: \(message)\n".utf8))
    exit(1)
}

func color(_ hex: String) -> Color {
    let value = Int(hex, radix: 16)!
    return Color(
        red: Double(value >> 16 & 0xFF) / 255,
        green: Double(value >> 8 & 0xFF) / 255,
        blue: Double(value & 0xFF) / 255
    )
}

/// The colors of one side of a theme. The frames are gradients, top to
/// bottom. Every other part follows the rule of the adaptive icon
/// (`AdaptiveIcon.paint(for:)`): the panes and the top of the screen are
/// the lid, and the cross's shade is black.
struct Side {
    var background: String
    var lid: String
    var cross: String
    var characters: String
    var silverFrame: (top: String, bottom: String)
    var darkRing: (top: String, bottom: String)

    /// The groups of the icon, bottom to top, as `AdaptiveIconRequest.layers`.
    static let charactersGroup = 0, paneGroup = 1, darkRingGroup = 2, silverFrameGroup = 3

    func request(_ appearance: AdaptiveIconRequest.Appearance, catalog: String) -> AdaptiveIconRequest {
        AdaptiveIconRequest(
            catalogPath: catalog,
            iconName: "AppIcon",
            appearance: appearance,
            backgroundTop: color(background),
            backgroundBottom: color(background),
            layers: [color(characters), color(lid), nil, nil],
            accents: [
                .init(group: Self.paneGroup, element: 0, color: color(cross)),
                .init(group: Self.charactersGroup, element: 0, color: color(lid)),
                .init(group: Self.charactersGroup, element: 2, color: color("000000")),
            ],
            gradients: [
                .init(group: Self.silverFrameGroup, top: color(silverFrame.top), bottom: color(silverFrame.bottom)),
                .init(group: Self.darkRingGroup, top: color(darkRing.top), bottom: color(darkRing.bottom)),
            ],
            pixels: 512
        )
    }
}

/// The themes, as Ethan chose them from the renders of design 020. Black is a
/// black frame and screen with a white cross. White is a white frame and a
/// light gray screen with a dark cross, the same in light and dark.
let themes: [(name: String, light: Side, dark: Side)] = {
    let white = Side(
        background: "F5F5F7", lid: "D1D1D6", cross: "3A3A3C", characters: "48484A",
        silverFrame: ("FFFFFF", "D1D1D6"), darkRing: ("EDEDF0", "B0B0B5")
    )
    return [
        (
            "black",
            Side(
                background: "050505", lid: "2A2A2C", cross: "E5E5E7", characters: "C7C7CC",
                silverFrame: ("5A5A5F", "1A1A1C"), darkRing: ("1C1C1E", "000000")
            ),
            Side(
                background: "000000", lid: "1C1C1E", cross: "D1D1D6", characters: "AEAEB2",
                silverFrame: ("48484C", "121214"), darkRing: ("161618", "000000")
            )
        ),
        ("white", white, white),
    ]
}()

/// The files that the images come from, relative to the repository root, in
/// the order of the stamp. `AppIconThemesTests` has the same list.
func sources(root: URL) -> [String] {
    let assets = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Macterm/AppIcon.icon/Assets").path)) ?? []
    return ["Macterm/AppIcon.icon/icon.json"]
        + assets.filter { $0.hasSuffix(".png") }.sorted().map { "Macterm/AppIcon.icon/Assets/\($0)" }
        + ["scripts/app-icon/themes.swift", "IconRenderer/main.swift"]
}

/// One line for each source, `<sha256>  <path>`, as `shasum -a 256` prints.
func stamp(root: URL) -> String {
    sources(root: root).map { path in
        guard let data = FileManager.default.contents(atPath: root.appending(path: path).path) else { fail("cannot read \(path)") }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "\(digest)  \(path)\n"
    }.joined()
}

let arguments = CommandLine.arguments
guard arguments.count == 4 else { fail("usage: themes <repository root> <macterm-icon-renderer> <Assets.car>") }
let root = URL(fileURLWithPath: arguments[1])
let helper = arguments[2]
let catalog = arguments[3]
let output = root.appending(path: "Macterm/AppIconThemes")
try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

for theme in themes {
    for (appearance, side) in [(AdaptiveIconRequest.Appearance.light, theme.light), (.dark, theme.dark)] {
        let request = side.request(appearance, catalog: catalog)
        guard let json = try? String(decoding: JSONEncoder().encode(request), as: UTF8.self) else { fail("cannot encode a request") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper)
        process.arguments = [json]
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { fail("cannot run \(helper): \(error)") }
        let png = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { fail("the helper ended with \(process.terminationStatus) for \(theme.name) \(appearance)") }
        let file = output.appending(path: "app-icon-\(theme.name)-\(appearance.rawValue).png")
        do { try png.write(to: file) } catch { fail("cannot write \(file.path): \(error)") }
        print("Wrote \(file.path)")
    }
}

do {
    try stamp(root: root).write(to: output.appending(path: "sources.sha256"), atomically: true, encoding: .utf8)
} catch {
    fail("cannot write the stamp: \(error)")
}
print("Wrote the stamp")
