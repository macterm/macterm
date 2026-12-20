import AppKit
import SwiftUI

/// The first row of Settings → Appearance → App Icon, above the Color theme
/// row: the icon that the Dock shows for the current setting, theme and
/// system state.
///
/// The images are the ones the app gives the Dock (`AdaptiveIconController`),
/// never a copy drawn here. While a side renders, its tile keeps its last
/// image, with no spinner. `AdaptiveIconPreview.Footnote` is the line that
/// says why the icon is not in the theme's colors.
struct AdaptiveIconPreview: View {
    private let controller = AdaptiveIconController.shared

    /// The icon's side on screen, in points.
    static let iconSize: CGFloat = 96

    var body: some View {
        let preview = controller.preview
        HStack(spacing: 24) {
            ForEach(Array(preview.icons.enumerated()), id: \.offset) { _, icon in
                VStack(spacing: 4) {
                    Group {
                        if let image = icon.image {
                            Image(nsImage: image).resizable().interpolation(.high).accessibilityHidden(true)
                        } else {
                            Color.clear
                        }
                    }
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    if preview.icons.count > 1, let appearance = icon.appearance {
                        label(for: appearance).settingsSecondaryText()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("App icon preview"))
        .onAppear { controller.previewShown = true }
        .onDisappear { controller.previewShown = false }
    }

    private func label(for appearance: AdaptiveIconRequest.Appearance) -> Text {
        switch appearance {
        case .light: Text("Light", comment: "Under the light version of the app icon in Settings → Appearance.")
        case .dark: Text("Dark", comment: "Under the dark version of the app icon in Settings → Appearance.")
        }
    }

    /// The Color theme row: one picture of each theme, in the system's
    /// appearance (`AdaptiveIconController.Preview.pictures`). It is a native
    /// radio group, which gives the arrow keys and VoiceOver. Before macOS
    /// 26 it has no From Your Theme, and a stored From Your Theme selects
    /// Original, the icon that the Dock shows (`AppIconTheme.shown`).
    struct ThemePicker: View {
        private let controller = AdaptiveIconController.shared
        @Bindable var preferences: Preferences

        /// A picture's side on screen, in points.
        static let pictureSize: CGFloat = 64

        var body: some View {
            VStack(alignment: .leading, spacing: 2 + SettingsDescription.gap) {
                Text("Color theme")
                Text("The Dock icon has these colors while Macterm runs. This has no effect in the Clear or Tinted icon style.")
                    .settingsSecondaryText()
                Picker(selection: selection) {
                    ForEach(AppIconTheme.available()) { theme in
                        VStack(spacing: 4) {
                            Group {
                                if let image = controller.preview.pictures[theme] {
                                    Image(nsImage: image).resizable().interpolation(.high).accessibilityHidden(true)
                                } else {
                                    Color.clear
                                }
                            }
                            .frame(width: Self.pictureSize, height: Self.pictureSize)
                            Text(theme.displayName)
                        }
                        .frame(minWidth: 90)
                        .tag(theme)
                    }
                } label: {
                    Text("Color theme")
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
            }
        }

        private var selection: Binding<AppIconTheme> {
            Binding(get: { preferences.appIconTheme.shown() }, set: { preferences.appIconTheme = $0 })
        }
    }

    /// The last row of the section: why the preview is not in the theme's
    /// colors (`AdaptiveIcon.StandIn.previewLine`), or nothing.
    struct Footnote: View {
        private let controller = AdaptiveIconController.shared

        var body: some View {
            if let line = controller.preview.standIn?.previewLine {
                Text(line).settingsSecondaryText()
            }
        }
    }
}
