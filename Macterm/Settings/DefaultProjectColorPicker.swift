import SwiftUI

/// The Default project color row of Settings → Appearance → Sidebar: a pop-up
/// menu with the swatch and the name of each `DefaultProjectColor`.
///
/// It is not the row of circles of System Settings → Appearance: SwiftUI and
/// AppKit have no such control. In a segmented control, the chosen System
/// swatch is the accent color on the accent color (ui-review 1464).
struct DefaultProjectColorPicker: View {
    @Bindable var preferences: Preferences
    /// Goes up when the system colors change, so that the System swatch is
    /// drawn again in the new accent color.
    @State private var systemColorChanges = 0

    var body: some View {
        Picker(selection: $preferences.defaultProjectColor) {
            ForEach(DefaultProjectColor.allCases) { choice in
                Label {
                    Text(verbatim: choice.displayName)
                } icon: {
                    Image(nsImage: choice.swatch)
                }
                .tag(choice)
            }
        } label: {
            SettingsRowLabel(AppearanceEntries.projectColor)
        }
        .id(systemColorChanges)
        .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in
            systemColorChanges += 1
        }
    }
}
