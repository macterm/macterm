import Foundation
@testable import Macterm
import Testing

struct AdaptiveIconTests {
    private typealias Color = AdaptiveIcon.Color

    private static func hex(_ value: Int) -> Color {
        Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    private static func theme(_ background: Int, _ palette: [Int]) -> AdaptiveIcon.ThemeColors {
        AdaptiveIcon.ThemeColors(background: hex(background), palette: palette.map(hex))
    }

    /// The theme the icon is drawn in, and the default theme.
    private static let eyesclosed = theme(0x111214, [
        0x383B4A, 0xFFABA2, 0x779BB0, 0xECD8AE, 0xB7C8CB, 0x9A9DAE, 0xD8D0D0, 0xBBBCC7,
        0x696D7D, 0xFFABA2, 0x779BB0, 0xECD8AE, 0xB7C8CB, 0x9A9DAE, 0xD8D0D0, 0xCDCFD1,
    ])
    private static let rosePine = theme(0x191724, [
        0x26233A, 0xEB6F92, 0x31748F, 0xF6C177, 0x9CCFD8, 0xC4A7E7, 0xEBBCBA, 0xE0DEF4,
        0x6E6A86, 0xEB6F92, 0x31748F, 0xF6C177, 0x9CCFD8, 0xC4A7E7, 0xEBBCBA, 0xE0DEF4,
    ])
    /// Palette 0 is the background itself.
    private static let gruvboxDark = theme(0x282828, [
        0x282828, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0xA89984,
        0x928374, 0xFB4934, 0xB8BB26, 0xFABD2F, 0x83A598, 0xD3869B, 0x8EC07C, 0xEBDBB2,
    ])
    /// A light theme: the black entries stand out from a white background.
    private static let gitHubLight = theme(0xFFFFFF, [
        0x24292F, 0xCF222E, 0x116329, 0x4D2D00, 0x0969DA, 0x8250DF, 0x1B7C83, 0x6E7781,
        0x57606A, 0xA40E26, 0x1A7F37, 0x633C01, 0x218BFF, 0xA475F9, 0x3192AA, 0x8C959F,
    ])
    /// Palette 15 is dimmer than palette 7 and than every color entry.
    private static let catppuccinMocha = theme(0x1E1E2E, [
        0x45475A, 0xF38BA8, 0xA6E3A1, 0xF9E2AF, 0x89B4FA, 0xF5C2E7, 0x94E2D5, 0xBAC2DE,
        0x585B70, 0xF7AEC2, 0xC2ECBF, 0xFCD682, 0xAECCFC, 0xF398DA, 0xB1EAE1, 0xA6ADC8,
    ])
    /// A mid-gray background. Palette 15 is the frame, and palette 0 is
    /// darker than the background: on the other side of it from the frame.
    private static let midGray = midGrayTheme(palette3: 0xDCCC94)

    private static func midGrayTheme(palette3: Int) -> AdaptiveIcon.ThemeColors {
        theme(0x7A7A7A, [
            0x606060, 0x2A0000, 0x002A00, palette3, 0x00002A, 0x2A002A, 0x003030, 0xA0A0A0,
            0xB4B4B4, 0x200000, 0x002000, 0x202000, 0x000020, 0x200020, 0x002020, 0xFFFFFF,
        ])
    }

    /// The bundled icon, as `AppIcon.icon/icon.json` in the repo (the source
    /// Xcode compiles) declares it: the background fill, and the fill of each
    /// layer that draws (a solid color, or a gradient's top and bottom), in IconRendering's order: groups bottom to top,
    /// the reverse of the file's `groups`, and in each group its layers in the
    /// reverse of the file's `layers`. A group with no visible layer drops out
    /// of the compiled icon, so it drops out here too.
    private typealias Fill = (top: Color, bottom: Color?)

    private static let bundled: (background: Color?, groups: [[Fill?]]) = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // App
            .deletingLastPathComponent() // MactermTests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Macterm/AppIcon.icon/icon.json")
        let data = (try? Data(contentsOf: url)) ?? Data()
        let document = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        func color(_ text: String?) -> Color? {
            let parts = text?.split(separator: ":").last?.split(separator: ",").compactMap { Double($0) } ?? []
            return parts.count >= 3 ? Color(red: parts[0], green: parts[1], blue: parts[2]) : nil
        }
        func fill(_ value: Any?) -> Fill? {
            let fill = value as? [String: Any]
            if let solid = color(fill?["solid"] as? String) { return (solid, nil) }
            let stops = (fill?["linear-gradient"] as? [String] ?? []).compactMap(color)
            return stops.count == 2 ? (stops[0], stops[1]) : nil
        }
        let groups: [[Fill?]] = (document["groups"] as? [[String: Any]] ?? []).reversed().compactMap { group in
            let layers = (group["layers"] as? [[String: Any]] ?? []).filter { $0["hidden"] as? Bool != true }
            guard group["hidden"] as? Bool != true, !layers.isEmpty else { return nil }
            return layers.reversed().map { fill($0["fill"]) }
        }
        return (fill(document["fill"])?.top, groups)
    }()

    private static func close(_ a: Color, _ b: Color) -> Bool {
        abs(a.red - b.red) < 1.5 / 255 && abs(a.green - b.green) < 1.5 / 255 && abs(a.blue - b.blue) < 1.5 / 255
    }

    // MARK: - Paint

    /// The rule and the design agree: in the theme the icon is drawn in, the
    /// adaptive icon is the bundled icon, layer by layer. A layer takes its
    /// accent's color or gradient, or else its group's color. A redesign that changes a fill,
    /// a layer or the number of groups fails here until `paint(for:)` follows.
    @Test
    func eyesclosedPaintsTheBundledIconsOwnColors() throws {
        let paint = try #require(AdaptiveIcon.paint(for: Self.eyesclosed))
        let groups = Self.bundled.groups
        #expect(groups.count == paint.layers.count, "AppIcon.icon draws \(groups.count) groups")
        for (group, fills) in groups.enumerated() where group < paint.layers.count {
            for (element, fill) in fills.enumerated() {
                let accent = paint.accents.first { $0.group == group && $0.element == element }
                // A group that keeps its bundled fills has nothing to compare.
                guard let painted = accent?.color ?? paint.layers[group] else { continue }
                let bundled = try #require(fill, "layer \(element) of group \(group) has no solid or gradient fill")
                #expect(Self.close(painted, bundled.top), "group \(group), layer \(element): painted \(painted), bundled \(bundled.top)")
                #expect(bundled.bottom == nil, "group \(group), layer \(element): painted a solid color over a bundled gradient")
            }
        }
        for accent in paint.accents {
            #expect(
                groups.indices.contains(accent.group) && groups[accent.group].indices.contains(accent.element),
                "no layer for \(accent)"
            )
        }
        let background = try #require(Self.bundled.background)
        #expect(Self.close(paint.backgroundTop, background), "painted \(paint.backgroundTop), bundled \(background)")
        // eyesclosed's background, and its lid, its own palette 0.
        #expect(Self.close(paint.backgroundTop, Self.hex(0x111214)))
        #expect(try Self.close(#require(paint.layers[1]), Self.hex(0x383B4A)))
    }

    /// The cross is the theme's white, palette 7, in every theme, a light one
    /// too. The cross's shade is black.
    @Test
    func theCrossIsTheThemesWhite() throws {
        for theme in [Self.eyesclosed, Self.rosePine, Self.gruvboxDark, Self.gitHubLight] {
            let paint = try #require(AdaptiveIcon.paint(for: theme))
            let cross = try #require(paint.accents.first { $0.group == AdaptiveIcon.crossGroup && $0.element == AdaptiveIcon.crossElement })
            #expect(cross.color == theme.palette[7])
            let shade = try #require(paint.accents
                .first { $0.group == AdaptiveIcon.charactersGroup && $0.element == AdaptiveIcon.crossShadeElement })
            #expect(shade.color == AdaptiveIcon.crossShade)
        }
    }

    /// The frames keep their bundled fills in every theme, a light one too.
    @Test
    func theFramesKeepTheBundledFills() throws {
        for theme in [Self.eyesclosed, Self.rosePine, Self.gruvboxDark, Self.gitHubLight, Self.catppuccinMocha, Self.midGray] {
            let paint = try #require(AdaptiveIcon.paint(for: theme))
            #expect(paint.layers[2] == nil)
            #expect(paint.layers[3] == nil)
            #expect(!paint.accents.contains { $0.group >= 2 })
        }
    }

    /// The screen fades from the theme's lid, palette 0 itself in
    /// eyesclosed, Rose Pine and Catppuccin Mocha, to its background. The
    /// glass pane over the characters is the lid.
    @Test
    func theScreenFadesFromPalette0ToTheBackground() throws {
        for theme in [Self.eyesclosed, Self.rosePine, Self.catppuccinMocha] {
            let paint = try #require(AdaptiveIcon.paint(for: theme))
            #expect(paint.backgroundTop == theme.background)
            #expect(paint.backgroundBottom == theme.background)
            #expect(paint.layers[1] == theme.palette[0])
            let gradient = try #require(paint.accents
                .first { $0.group == AdaptiveIcon.charactersGroup && $0.element == AdaptiveIcon.screenGradientElement })
            #expect(gradient.color == theme.palette[0])
        }
    }

    /// Gruvbox's palette 0 is its background, so its lid is palette 8.
    @Test
    func aPalette0AtTheBackgroundTakesTheNextGray() throws {
        let paint = try #require(AdaptiveIcon.paint(for: Self.gruvboxDark))
        #expect(paint.layers[1] == Self.gruvboxDark.palette[8])
    }

    /// The lid steps toward the side of the gray that stands out most: darker
    /// than GitHub Light's white, and lighter than the mid-gray background,
    /// whose palette 0 is on the other side.
    @Test
    func theLidStepsTowardTheFrontGray() throws {
        let light = try #require(AdaptiveIcon.paint(for: Self.gitHubLight)?.layers[1])
        #expect(AdaptiveIcon.lightness(light) < AdaptiveIcon.lightness(Self.gitHubLight.background))
        let mid = try #require(AdaptiveIcon.paint(for: Self.midGray)?.layers[1])
        #expect(AdaptiveIcon.lightness(mid) > AdaptiveIcon.lightness(Self.midGray.background))
    }

    /// The characters are one color, the theme's blue: no layer of their
    /// group has a color of its own but the screen's gradient and the cross's
    /// shade.
    @Test
    func theCharactersAreTheThemesBlue() throws {
        for theme in [Self.eyesclosed, Self.rosePine, Self.gruvboxDark, Self.gitHubLight, Self.catppuccinMocha, Self.midGray] {
            let paint = try #require(AdaptiveIcon.paint(for: theme))
            #expect(paint.layers[AdaptiveIcon.charactersGroup] == theme.palette[4])
            let accents = paint.accents.filter { $0.group == AdaptiveIcon.charactersGroup }
            #expect(accents.map(\.element) == [AdaptiveIcon.screenGradientElement, AdaptiveIcon.crossShadeElement])
        }
    }

    /// With no gray apart from the background there is no ramp, and no paint.
    @Test
    func aThemeWithNoContrastPaintsNothing() {
        let flat = AdaptiveIcon.ThemeColors(background: Self.hex(0x808080), palette: Array(repeating: Self.hex(0x808080), count: 16))
        #expect(AdaptiveIcon.paint(for: flat) == nil)
        #expect(AdaptiveIcon
            .paint(for: AdaptiveIcon.ThemeColors(background: Self.hex(0), palette: [])) == nil)
    }

    @Test
    func lightnessRunsFromBlackToWhite() {
        #expect(abs(AdaptiveIcon.lightness(Self.hex(0x000000))) < 1e-6)
        #expect(abs(AdaptiveIcon.lightness(Self.hex(0xFFFFFF)) - 1) < 1e-3)
        #expect(AdaptiveIcon.lightness(Self.hex(0x696D7D)) < AdaptiveIcon.lightness(Self.hex(0x9A9DAE)))
    }

    @Test
    func mixIsLinearPerComponent() {
        let mixed = AdaptiveIcon.mix(Color(red: 1, green: 0.5, blue: 0), into: Color(red: 0, green: 0.5, blue: 1), amount: 0.25)
        #expect(mixed == Color(red: 0.25, green: 0.5, blue: 0.75))
    }

    // MARK: - Icon style

    @Test
    func theRegularStyleFollowsTheSystemOrItsOwnSide() {
        #expect(AdaptiveIcon.appearance(iconStyle: nil, systemScheme: .dark) == .dark)
        #expect(AdaptiveIcon.appearance(iconStyle: nil, systemScheme: .light) == .light)
        #expect(AdaptiveIcon.appearance(iconStyle: "Regular", systemScheme: .dark) == .dark)
        #expect(AdaptiveIcon.appearance(iconStyle: "RegularAutomatic", systemScheme: .light) == .light)
        #expect(AdaptiveIcon.appearance(iconStyle: "RegularDark", systemScheme: .light) == .dark)
        #expect(AdaptiveIcon.appearance(iconStyle: "RegularLight", systemScheme: .dark) == .light)
    }

    /// The system draws the bundled icon in these styles itself.
    @Test
    func clearTintedAndUnknownStylesStepAside() {
        for style in ["Clear", "ClearDark", "ClearAutomatic", "Tinted", "TintedLight", "TintedAutomatic", "Something New"] {
            #expect(AdaptiveIcon.appearance(iconStyle: style, systemScheme: .dark) == nil, "\(style)")
        }
    }

    // MARK: - Decision

    private func decide(
        _ theme: AppIconTheme = .fromYourTheme,
        drawsGlass: Bool = true,
        renders: Bool = true,
        style: String? = nil,
        systemScheme: () -> ThemeResolver.Scheme = { .dark }
    ) -> AdaptiveIcon.Decision {
        AdaptiveIcon.decide(
            theme: theme,
            drawsGlass: drawsGlass,
            renders: renders,
            iconStyle: style,
            systemScheme: systemScheme
        )
    }

    @Test
    func fromYourThemeNeedsARenderAndARegularIconStyle() {
        #expect(decide() == .adaptive(.dark))
        #expect(decide(renders: false) == .bundled(.unavailable))
        #expect(decide(style: "TintedDark") == .bundled(.iconStyle))
        #expect(decide(style: "RegularLight") == .adaptive(.light))
    }

    /// Original is the bundled icon. A fixed theme is its image for the
    /// side, also after a render failed, and steps aside for Clear and Tinted.
    @Test
    func aFixedThemeShowsItsImage() {
        #expect(decide(.original) == .bundled(.original))
        #expect(decide(.black) == .image(.black, .dark))
        #expect(decide(.white, style: "RegularLight") == .image(.white, .light))
        #expect(decide(.black, renders: false) == .image(.black, .dark))
        #expect(decide(.white, style: "ClearDark") == .bundled(.iconStyle))
    }

    /// Before macOS 26 the system has no dark icon, and the helper cannot
    /// draw From Your Theme: it shows Original, and a fixed theme shows its
    /// light image.
    @Test
    func beforeMacOS26AFixedThemeIsLightAndFromYourThemeIsOriginal() {
        #expect(decide(.fromYourTheme, drawsGlass: false) == .bundled(.original))
        #expect(decide(.black, drawsGlass: false) == .image(.black, .light))
        #expect(decide(.white, drawsGlass: false, style: "TintedDark") == .image(.white, .light))
    }

    // MARK: - Preview

    /// The preview shows a line only for an exception that the row does
    /// not explain. A run that cannot render shows no error text.
    @Test
    func thePreviewExplainsOnlyTheExceptions() {
        #expect(AdaptiveIcon.StandIn.original.previewLine == nil)
        #expect(AdaptiveIcon.StandIn.unavailable.previewLine == nil)
        #expect(AdaptiveIcon.StandIn.iconStyle.previewLine == nil)
        #expect(AdaptiveIcon.StandIn.noLidGray.previewLine == "Your theme has no gray color to paint the icon with.")
    }

    /// Both sides show where the system draws both and the app can read the
    /// colors of both. Otherwise only the side that the Dock shows.
    @Test
    func thePreviewShowsBothSidesOnlyWhereTheSystemDrawsBoth() {
        for style in [nil, "Regular", "RegularAutomatic"] {
            #expect(AdaptiveIcon.previewAppearances(shown: .dark, iconStyle: style) == [.light, .dark])
        }
        #expect(AdaptiveIcon.previewAppearances(shown: .light, iconStyle: "RegularLight") == [.light])
        #expect(AdaptiveIcon.previewAppearances(shown: .dark, iconStyle: "RegularDark") == [.dark])
        #expect(AdaptiveIcon.previewAppearances(shown: .dark, iconStyle: "Something New") == [.dark])
    }

    @Test
    func theColorsOfAResolvedConfigPaintTheIcon() throws {
        typealias RGB = GhosttyApp.ResolvedColors.RGB
        var palette = [RGB?](repeating: RGB(r: 0, g: 0, b: 0), count: 256)
        palette[3] = RGB(r: 255, g: 0, b: 51)
        let resolved = GhosttyApp.ResolvedColors(background: RGB(r: 0, g: 255, b: 0), foreground: nil, palette: palette)
        let colors = try #require(AdaptiveIcon.ThemeColors(resolved))
        #expect(colors.background == .init(red: 0, green: 1, blue: 0))
        #expect(colors.palette.count == 16)
        #expect(colors.palette[3] == .init(red: 1, green: 0, blue: 0.2))

        var noPalette = resolved
        noPalette.palette[15] = nil
        #expect(AdaptiveIcon.ThemeColors(noPalette) == nil)
        var noBackground = resolved
        noBackground.background = nil
        #expect(AdaptiveIcon.ThemeColors(noBackground) == nil)
        // Only the first sixteen entries count.
        var noHighEntry = resolved
        noHighEntry.palette[16] = nil
        #expect(AdaptiveIcon.ThemeColors(noHighEntry) != nil)
    }

    /// The controller reads the system scheme from `GhosttyApp.shared`. For
    /// Original and before macOS 26, `decide` must not ask
    /// for it, so that a test that changes the setting never starts
    /// libghostty.
    @Test
    func theSystemSchemeIsReadOnlyForAThemedIcon() {
        var reads = 0
        let scheme: () -> ThemeResolver.Scheme = {
            reads += 1
            return .dark
        }
        _ = decide(.original, systemScheme: scheme)
        _ = decide(.white, drawsGlass: false, systemScheme: scheme)
        #expect(reads == 0)
        #expect(decide(.black, systemScheme: scheme) == .image(.black, .dark))
        #expect(reads == 1)
    }

    /// Tests keep the bundled icon: no helper, and no change to the Dock.
    @Test
    func runsAreHermetic() {
        #expect(AdaptiveIcon.isHermetic)
    }
}
