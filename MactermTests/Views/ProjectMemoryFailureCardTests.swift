import AppKit
import Foundation
@testable import Macterm
import SwiftUI
import Testing

/// The failure card, drawn with `ImageRenderer`: no window, no app, no
/// Apple Intelligence.
@MainActor
struct ProjectMemoryFailureCardTests {
    /// The tails of the review: the `git pull` of feedback 2026-12-02, a
    /// long single error line, a short tail, and a long tail.
    static let fixtures: [(name: String, entry: MemoryEntry)] = [
        ("git-pull", entry("git pull", """
        remote: Enumerating objects: 15, done.
        remote: Counting objects: 100% (15/15), done.
        remote: Total 8 (delta 7), reused 8 (delta 7), pack-reused 0 (from 0)
        Unpacking objects: 100% (8/8), 2.10 KiB | 239.00 KiB/s, done.
        From github.com:macterm/macterm
         + 1a2b3c4...5d6e7f8 main       -> origin/main  (forced update)
         * [new tag]           v2.0.0-tip.5 -> v2.0.0-tip.5
        Your configuration specifies to merge with the ref 'refs/heads/fix/dialog-body-grow'
        from the remote, but no such ref was fetched.
        """)),
        ("long-error-line", entry("swift build", "Building for debugging...\n" + [
            "/Users/me/dev/app/Sources/App/Store.swift:214:37: error: cannot convert value of type",
            "'Result<[Project], StoreError>' to expected argument type 'Result<[Project], any Error>';",
            "arguments to generic parameter 'Failure' ('StoreError' and 'any Error') are expected to be equal,",
            "and the closure passed to 'load(completion:)' must return the same type that it was declared with",
        ].joined(separator: " "))),
        ("short-tail", entry("git checkout mian", """
        error: pathspec 'mian' did not match any file(s) known to git
        """)),
        ("long-tail", entry("make test", (1 ... 18).map { "PASS test_case_\($0) (0.0\($0 % 10)s)" }.joined(separator: "\n") + """

        FAIL test_case_19: expected 3, got 4
        make: *** [test] Error 1
        """)),
    ]

    private static func entry(_ command: String, _ tail: String) -> MemoryEntry {
        MemoryEntry(command: command, directory: "/Users/me/dev/app", exitCode: 1, finishedAt: Date(), duration: 2, failureTail: tail)
    }

    /// The card as the panel draws it: the panel's width less its padding.
    @available(macOS 26.0, *)
    private static func render(_ entry: MemoryEntry, scheme: ColorScheme, background: Color = .clear) -> NSImage? {
        let width = ProjectMemoryPanel.width - 2 * ProjectMemoryPanel.panelPadding
        let view = ProjectMemoryFailureCard(entry: entry)
            .frame(width: width)
            .padding(ProjectMemoryPanel.panelPadding)
            .background(background)
            .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.nsImage
    }

    @available(macOS 26.0, *)
    @Test
    func no_tail_makes_the_card_taller_than_a_tail_of_six_rows() throws {
        let sixRows = Self.entry("make", (1 ... ProjectMemoryFailureCard.tailRows).map { "line \($0)" }.joined(separator: "\n"))
        let limit = try #require(Self.render(sixRows, scheme: .dark)).size.height
        for fixture in Self.fixtures {
            let height = try #require(Self.render(fixture.entry, scheme: .dark)).size.height
            #expect(height <= limit, "\(fixture.name): \(height) > \(limit)")
        }
    }

    /// The card draws with system colors (TASTE: the terminal theme colors
    /// only the terminal): two terminal themes of one appearance give the
    /// same pixels, and the failure glyph is system red.
    @available(macOS 26.0, *)
    @Test
    func a_terminal_theme_does_not_recolor_the_card() throws {
        let saved = GhosttyApp.shared.resolvedColors
        defer { GhosttyApp.shared.resolvedColors = saved }
        let entry = try #require(Self.fixtures.first).entry
        let appearances: [(themes: [String], scheme: ColorScheme, appearance: NSAppearance.Name)] = [
            (["Atom One Light", "GitHub Light Default"], .light, .aqua),
            (["Dracula", "Gruvbox Dark"], .dark, .darkAqua),
        ]
        for appearance in appearances {
            // The first drawing of a scheme can lay out the text again.
            _ = Self.render(entry, scheme: appearance.scheme)
            var drawings: [NSBitmapImageRep] = []
            for theme in appearance.themes {
                try GhosttyApp.shared.adoptResolvedColors(Self.colors(ofTheme: theme))
                let rep = try Self.pixels(#require(Self.render(entry, scheme: appearance.scheme)))
                #expect(Self.containsSystemRed(rep, appearance: appearance.appearance), "\(theme)")
                drawings.append(rep)
            }
            #expect(Self.differentPixels(drawings[0], drawings[1]) == 0, "\(appearance.themes)")
        }
    }

    /// The pixels of `a` and `b` that differ by more than 2/255 in a
    /// channel; all of them when the sizes differ.
    private static func differentPixels(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Int {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return max(a.pixelsWide * a.pixelsHigh, 1) }
        var count = 0
        for y in 0 ..< a.pixelsHigh {
            for x in 0 ..< a.pixelsWide {
                guard let p = a.colorAt(x: x, y: y), let q = b.colorAt(x: x, y: y) else { count += 1
                    continue
                }
                let delta = max(
                    abs(p.redComponent - q.redComponent), abs(p.greenComponent - q.greenComponent),
                    abs(p.blueComponent - q.blueComponent), abs(p.alphaComponent - q.alphaComponent)
                )
                if delta > 2.0 / 255 { count += 1 }
            }
        }
        return count
    }

    private static func pixels(_ image: NSImage) throws -> NSBitmapImageRep {
        let rep = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        return try #require(rep.converting(to: .sRGB, renderingIntent: .default))
    }

    /// A pixel of the glyph: opaque and near system red of `appearance`.
    private static func containsSystemRed(_ rep: NSBitmapImageRep, appearance: NSAppearance.Name) -> Bool {
        var red = NSColor.red
        NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance {
            red = NSColor.systemRed.usingColorSpace(.sRGB) ?? .red
        }
        for y in 0 ..< rep.pixelsHigh {
            for x in 0 ..< rep.pixelsWide {
                guard let color = rep.colorAt(x: x, y: y), color.alphaComponent > 0.95 else { continue }
                if abs(color.redComponent - red.redComponent) < 0.08,
                   abs(color.greenComponent - red.greenComponent) < 0.08,
                   abs(color.blueComponent - red.blueComponent) < 0.08
                {
                    return true
                }
            }
        }
        return false
    }

    /// Writes each fixture in a light and a dark theme to
    /// `MACTERM_RENDER_DIR`, for a UI review. Runs only when it is set
    /// (`TEST_RUNNER_MACTERM_RENDER_DIR=<dir> mise run test`), because it
    /// sets the shared theme colors.
    @available(macOS 26.0, *)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACTERM_RENDER_DIR"] != nil))
    func render_the_fixtures_for_a_review() throws {
        let directory = try URL(fileURLWithPath: #require(ProcessInfo.processInfo.environment["MACTERM_RENDER_DIR"]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let themes: [(name: String, file: String, scheme: ColorScheme)] = [
            ("light", "Apple System Colors Light", .light),
            ("dark", "Apple System Colors", .dark),
        ]
        for theme in themes {
            let colors = try Self.colors(ofTheme: theme.file)
            GhosttyApp.shared.adoptResolvedColors(colors)
            // A tint that another test left would be the background that
            // the theme's foreground is checked against (`MactermTheme.nsFg`).
            let window = NSWindow()
            GhosttyApp.shared.adoptAdaptiveBackgroundColor(.black, for: window)
            GhosttyApp.shared.adoptAdaptiveBackgroundColor(nil, for: window)
            #expect(GhosttyApp.shared.adaptiveBackgroundColor == nil)
            let background = try Color(nsColor: Self.rgb(#require(colors.background)))
            for fixture in Self.fixtures {
                let image = try #require(Self.render(fixture.entry, scheme: theme.scheme, background: background))
                let data = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))?.representation(
                    using: .png,
                    properties: [:]
                ))
                try data.write(to: directory.appendingPathComponent("\(fixture.name)-\(theme.name).png"))
            }
        }
    }

    /// The background, the foreground and the palette of a theme that
    /// Ghostty bundles.
    private static func colors(ofTheme name: String) throws -> GhosttyApp.ResolvedColors {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Macterm/Resources/ghostty/themes/\(name)")
        var colors = GhosttyApp.ResolvedColors(palette: Array(repeating: nil, count: 256))
        for line in try String(contentsOf: url, encoding: .utf8).split(separator: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "background": colors.background = hex(parts[1])
            case "foreground": colors.foreground = hex(parts[1])
            case "palette":
                let entry = parts[1].split(separator: "=", maxSplits: 1)
                if entry.count == 2, let index = Int(entry[0]), (0 ..< 256).contains(index) {
                    colors.palette[index] = hex(String(entry[1]))
                }
            default: break
            }
        }
        return colors
    }

    private static func hex(_ text: String) -> GhosttyApp.ResolvedColors.RGB? {
        guard let value = UInt32(text.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else { return nil }
        return .init(r: UInt8(value >> 16 & 0xFF), g: UInt8(value >> 8 & 0xFF), b: UInt8(value & 0xFF))
    }

    private static func rgb(_ rgb: GhosttyApp.ResolvedColors.RGB) -> NSColor {
        NSColor(srgbRed: CGFloat(rgb.r) / 255, green: CGFloat(rgb.g) / 255, blue: CGFloat(rgb.b) / 255, alpha: 1)
    }
}
