import AppKit

/// The color theme of the Dock icon (Settings → Appearance → App Icon →
/// Color theme, design 020). The raw values are stored
/// (`Preferences.appIconTheme`).
///
/// - `original` is the bundled icon.
/// - `black` and `white` are images in the app (`Macterm/AppIconThemes`,
///   drawn by `scripts/app-icon/themes.sh`). Nothing draws them at run time.
/// - `fromYourTheme` is the adaptive icon: the icon in the colors of the
///   terminal theme, which the helper draws (`AdaptiveIconController`).
enum AppIconTheme: String, CaseIterable, Identifiable {
    case original
    case black
    case white
    case fromYourTheme

    static let `default` = AppIconTheme.fromYourTheme

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original: String(
                localized: "iconTheme.original",
                defaultValue: "Original",
                comment: "An app icon color theme: the icon as designed."
            )
        case .black: String(localized: "iconTheme.black", defaultValue: "Black", comment: "An app icon color theme.")
        case .white: String(localized: "iconTheme.white", defaultValue: "White", comment: "An app icon color theme.")
        case .fromYourTheme: String(
                localized: "iconTheme.fromYourTheme",
                defaultValue: "From Your Theme",
                comment: "An app icon color theme: the colors of the user's terminal theme."
            )
        }
    }

    /// The themes that this macOS can show. Only macOS 26 and later draw
    /// the icon in the terminal theme's colors.
    static func available(drawsGlass: Bool = AdaptiveIcon.systemDrawsGlassIcons) -> [AppIconTheme] {
        drawsGlass ? allCases : allCases.filter { $0 != .fromYourTheme }
    }

    /// The theme that shows for this stored one. Before macOS 26, From Your
    /// Theme shows the bundled icon, so the row selects Original.
    func shown(drawsGlass: Bool = AdaptiveIcon.systemDrawsGlassIcons) -> AppIconTheme {
        Self.available(drawsGlass: drawsGlass).contains(self) ? self : .original
    }

    /// The name of the image of a fixed theme in the bundle, nil for a theme
    /// that has no image.
    func imageName(_ appearance: AdaptiveIconRequest.Appearance) -> String? {
        switch self {
        case .black,
             .white: "app-icon-\(rawValue)-\(appearance.rawValue)"
        case .original,
             .fromYourTheme: nil
        }
    }

    /// The image of a fixed theme, nil for a theme that has none.
    @MainActor
    func image(_ appearance: AdaptiveIconRequest.Appearance) -> NSImage? {
        guard let name = imageName(appearance) else { return nil }
        if let image = Self.images[name] { return image }
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"), let image = NSImage(contentsOf: url) else {
            return nil
        }
        Self.images[name] = image
        return image
    }

    @MainActor private static var images: [String: NSImage] = [:]
}

/// Stored as its raw value (`Preferences.appIconTheme`).
extension AppIconTheme: PreferenceValue {}
