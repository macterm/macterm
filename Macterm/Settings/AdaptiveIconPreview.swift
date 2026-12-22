import AppKit
import SwiftUI

/// The App Icon section of Settings → Appearance: the Color theme row
/// (`ThemePicker`) and the line that says why the Dock shows the bundled
/// icon (`Footnote`). The pictures of the row are the preview: the section
/// has no other picture of the icon.
enum AdaptiveIconPreview {
    /// The Color theme row, in the shape of the Appearance row of System
    /// Settings: the title on the leading side, a picture of each theme over
    /// its name on the trailing side, and the description on a line of its
    /// own under them. The pictures are in the system's appearance
    /// (`AdaptiveIconController.Preview.pictures`). A gray ring is around the
    /// chosen picture, and its name is bold. Each choice is a button with the
    /// selected trait.
    ///
    /// The choices are one focus stop that takes the focus as a button does
    /// (`focusable(interactions: .activate)`): through keyboard navigation
    /// only, so a click shows no focus ring. While the row has the focus, the
    /// Left and Right Arrow keys select the next theme. Before macOS 26 a
    /// stored From Your Theme selects Original (`AppIconTheme.shown`).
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
        /// The width of each choice. The four choices and the title fit in
        /// the narrowest Settings window, so a long name takes two lines
        /// ("From Your" over "Theme").
        static let choiceWidth: CGFloat = 74
        /// The space inside each choice above its picture and below its
        /// name. The focus ring of the row is drawn around the choices, so
        /// this is the space between the names and the ring.
        static let choiceInset = EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0)

        var body: some View {
            let selected = preferences.appIconTheme.shown()
            let themes = AppIconTheme.available()
            VStack(alignment: .leading, spacing: 2 + SettingsDescription.gap) {
                HStack(alignment: .top, spacing: 8) {
                    Text("Color theme")
                    Spacer(minLength: 0)
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(themes) { theme in
                            choice(theme, isSelected: theme == selected)
                        }
                    }
                    .focusable(interactions: .activate)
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
                Text("The Dock icon has these colors while Macterm runs. This has no effect in the Clear or Tinted icon style.")
                    .settingsSecondaryText()
            }
            .onAppear { controller.previewShown = true }
            .onDisappear { controller.previewShown = false }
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
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(Self.choiceInset)
                .frame(width: Self.choiceWidth)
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

    /// The last row of the section: why the Dock icon is not in the theme's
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
