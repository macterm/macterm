import AppKit

/// The one place the app icon is written. `AdaptiveIconController` decides
/// what the Dock shows (the bundled icon, the image of a fixed theme, or the
/// adaptive icon) and this installs it.
///
/// `NSApp.applicationIconImage` changes the Dock tile and the app switcher,
/// never the bundle's icon in Finder. Assigning nil restores the bundle icon.
@MainActor
enum AppIconPresenter {
    /// The image installed, nil for the bundled icon. Lets a refresh that
    /// keeps the icon skip the AppKit write.
    private static var installed: NSImage?

    static func applyBundled() {
        guard installed != nil else { return }
        NSApp.applicationIconImage = nil
        installed = nil
    }

    /// The image of a fixed theme, or the adaptive icon.
    static func apply(_ image: NSImage) {
        guard image !== installed else { return }
        NSApp.applicationIconImage = image
        installed = image
    }
}
