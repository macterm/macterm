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

    /// The Color theme row: a picture of each theme over its name, in the
    /// system's appearance (`AdaptiveIconController.Preview.pictures`). A
    /// gray ring is around the chosen picture, and its name is bold. Each
    /// choice is a button with the selected trait. The row takes the focus
    /// as one control, and the Left and Right Arrow keys select the next
    /// theme. Before macOS 26 a stored From Your Theme selects Original
    /// (`AppIconTheme.shown`).
    struct ThemePicker: View {
        private let controller = AdaptiveIconController.shared
        @Bindable var preferences: Preferences

        /// A picture's side on screen, in points.
        static let pictureSize: CGFloat = 64
        /// The part of a picture that the icon's body fills, as macOS draws
        /// every app icon (`opaqueBody` in `IconRenderer/main.swift`).
        static let bodyFraction: CGFloat = 824 / 1024
        /// The corner radius of the icon's body, as a part of its side.
        static let cornerFraction: CGFloat = 0.2615
        static let bodySize = pictureSize * bodyFraction
        static let ringWidth: CGFloat = 4
        static let ringGap: CGFloat = 1
        /// The space inside each choice around its picture and name. The
        /// focus ring of the row is drawn around the choices, not around
        /// the row, so this is the space between the names and the ring.
        static let choiceInset = EdgeInsets(top: 4, leading: 8, bottom: 8, trailing: 8)

        var body: some View {
            let selected = preferences.appIconTheme.shown()
            let themes = AppIconTheme.available()
            VStack(alignment: .leading, spacing: 2 + SettingsDescription.gap) {
                Text("Color theme")
                Text("The Dock icon has these colors while Macterm runs. This has no effect in the Clear or Tinted icon style.")
                    .settingsSecondaryText()
                HStack(alignment: .top, spacing: 0) {
                    ForEach(themes) { theme in
                        choice(theme, isSelected: theme == selected)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .focusable()
                .onMoveCommand { direction in
                    let step = switch direction {
                    case .left: -1
                    case .right: 1
                    default: 0
                    }
                    if let next = Self.theme(after: selected, in: themes, by: step) {
                        preferences.appIconTheme = next
                    }
                }
                .accessibilityElement(children: .contain)
            }
        }

        private func choice(_ theme: AppIconTheme, isSelected: Bool) -> some View {
            Button {
                preferences.appIconTheme = theme
            } label: {
                VStack(spacing: 6) {
                    picture(of: theme)
                        .overlay {
                            if isSelected {
                                let inset = Self.ringGap + Self.ringWidth
                                RoundedRectangle(cornerRadius: Self.bodySize * Self.cornerFraction + inset, style: .continuous)
                                    .strokeBorder(.secondary, lineWidth: Self.ringWidth)
                                    .frame(width: Self.bodySize + 2 * inset, height: Self.bodySize + 2 * inset)
                            }
                        }
                    Text(theme.displayName)
                        .fontWeight(isSelected ? .bold : .regular)
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                .padding(Self.choiceInset)
                .frame(minWidth: 84)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityLabel(Text(theme.displayName))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }

        private func picture(of theme: AppIconTheme) -> some View {
            Group {
                if let image = controller.preview.pictures[theme] {
                    Image(nsImage: image).resizable().interpolation(.high).accessibilityHidden(true)
                } else {
                    Color.clear
                }
            }
            .frame(width: Self.pictureSize, height: Self.pictureSize)
        }

        /// The theme `step` places from `theme` in `themes`, or nil at an end
        /// or for a step of 0.
        static func theme(after theme: AppIconTheme, in themes: [AppIconTheme], by step: Int) -> AppIconTheme? {
            guard step != 0, let index = themes.firstIndex(of: theme) else { return nil }
            return themes.indices.contains(index + step) ? themes[index + step] : nil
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
