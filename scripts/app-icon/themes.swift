// Draws the app icon in its fixed color themes, Black and White (design 020):
// Macterm/AppIconThemes/app-icon-<theme>-<light|dark>.png, and the stamp
// Macterm/AppIconThemes/sources.sha256.
//
// The colors of a fixed theme never change, so the app carries the images and
// draws nothing at run time. `macterm-icon-renderer` (the adaptive icon's
// helper) draws them from the compiled `AppIcon.icon` of a Debug build, with
// real Liquid Glass. The stamp has a hash of each source of the images
// (`sources`) and of each image. `AppIconThemesTests` computes it again and
// fails when a file is not as the stamp says.
//
// The script compiles with `Macterm/App/AdaptiveIconRequest.swift`, so the
// requests have the helper's own type and its indexes of the icon's parts.
// `scripts/app-icon/themes.sh` builds Debug and runs it.
//
// Usage: themes <repository root> <macterm-icon-renderer> <Assets.car>

import CryptoKit
import Foundation

typealias Color = AdaptiveIconRequest.Color
typealias Part = AdaptiveIconRequest.Part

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

/// The colors of one side of a theme. The two frames are gradients, top to
/// bottom. The other parts follow the rule of the adaptive icon
/// (`AdaptiveIcon.paint(for:)`). The panes and the top of the screen are the
/// lid. The cross's shade is black.
struct Side: Equatable {
    var background: String
    var lid: String
    var cross: String
    var characters: String
    var silverFrame: [String]
    var darkRing: [String]

    func request(_ appearance: AdaptiveIconRequest.Appearance, catalog: String) -> AdaptiveIconRequest {
        AdaptiveIconRequest(
            catalogPath: catalog,
            iconName: "AppIcon",
            appearance: appearance,
            backgroundTop: color(background),
            backgroundBottom: color(background),
            layers: [color(characters), color(lid), nil, nil],
            accents: [
                .init(group: Part.paneGroup, element: Part.crossElement, color: color(cross)),
                .init(group: Part.charactersGroup, element: Part.screenGradientElement, color: color(lid)),
                .init(group: Part.charactersGroup, element: Part.crossShadeElement, color: color("000000")),
            ],
            gradients: [
                .init(group: Part.silverFrameGroup, top: color(silverFrame[0]), bottom: color(silverFrame[1])),
                .init(group: Part.darkRingGroup, top: color(darkRing[0]), bottom: color(darkRing[1])),
            ],
            pixels: 512
        )
    }
}

/// Black: a black frame and screen, with a white cross. Its dark side is a
/// little darker. White: a white frame and a light gray screen, with a dark
/// cross, the same on both sides.
let white = Side(
    background: "F5F5F7", lid: "D1D1D6", cross: "3A3A3C", characters: "48484A",
    silverFrame: ["FFFFFF", "D1D1D6"], darkRing: ["EDEDF0", "B0B0B5"]
)
let themes: [(name: String, light: Side, dark: Side)] = [
    (
        "black",
        Side(
            background: "050505", lid: "2A2A2C", cross: "E5E5E7", characters: "C7C7CC",
            silverFrame: ["5A5A5F", "1A1A1C"], darkRing: ["1C1C1E", "000000"]
        ),
        Side(
            background: "000000", lid: "1C1C1E", cross: "D1D1D6", characters: "AEAEB2",
            silverFrame: ["48484C", "121214"], darkRing: ["161618", "000000"]
        )
    ),
    ("white", white, white),
]

/// The files that the images come from, relative to the repository root, in
/// the order of the stamp. `AppIconThemesTests` has the same list.
func sources(root: URL) -> [String] {
    let folder = "Macterm/AppIcon.icon/Assets"
    let assets: [String]
    do {
        assets = try FileManager.default.contentsOfDirectory(atPath: root.appending(path: folder).path)
    } catch {
        fail("cannot read \(folder): \(error)")
    }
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
}

/// The images, relative to the repository root, in the order of the stamp.
let images = themes.flatMap { theme in
    ["light", "dark"].map { "Macterm/AppIconThemes/app-icon-\(theme.name)-\($0).png" }
}

/// One line for each file, `<sha256>  <path>`, as `shasum -a 256` prints.
func stamp(root: URL) -> String {
    (sources(root: root) + images).map { path in
        guard let data = FileManager.default.contents(atPath: root.appending(path: path).path) else { fail("cannot read \(path)") }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "\(digest)  \(path)\n"
    }.joined()
}

func render(_ request: AdaptiveIconRequest, helper: String) -> Data {
    guard let json = try? String(decoding: JSONEncoder().encode(request), as: UTF8.self) else { fail("cannot encode a request") }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: helper)
    process.arguments = [json]
    let pipe = Pipe()
    process.standardOutput = pipe
    do { try process.run() } catch { fail("cannot run \(helper): \(error)") }
    let png = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { fail("the helper ended with \(process.terminationStatus) for \(request.appearance)") }
    return png
}

let arguments = CommandLine.arguments
guard arguments.count == 4 else { fail("usage: themes <repository root> <macterm-icon-renderer> <Assets.car>") }
let root = URL(fileURLWithPath: arguments[1])
let helper = arguments[2]
let catalog = arguments[3]

// Draw all the images before any write, so that a failed run changes nothing.
let drawn = themes.flatMap { theme in
    [(AdaptiveIconRequest.Appearance.light, theme.light), (.dark, theme.dark)].map { appearance, side in
        render(side.request(appearance, catalog: catalog), helper: helper)
    }
}
do {
    try FileManager.default.createDirectory(at: root.appending(path: "Macterm/AppIconThemes"), withIntermediateDirectories: true)
    for (path, png) in zip(images, drawn) {
        try png.write(to: root.appending(path: path))
        print("Wrote \(path)")
    }
    try stamp(root: root).write(to: root.appending(path: "Macterm/AppIconThemes/sources.sha256"), atomically: true, encoding: .utf8)
} catch {
    fail("cannot write the images: \(error)")
}
print("Wrote Macterm/AppIconThemes/sources.sha256")
