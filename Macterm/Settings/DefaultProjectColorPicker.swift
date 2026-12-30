import SwiftUI

/// The Default project color row of Settings → Appearance → Sidebar: a
/// segmented control with a swatch for each `DefaultProjectColor`, and the
/// name of the chosen one under the title.
///
/// It is not the row of circles of System Settings → Appearance: SwiftUI and
/// AppKit have no such control, and `.palette` is a segmented control outside
/// a menu.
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
                .labelStyle(.iconOnly)
                .tag(choice)
            }
        } label: {
            Text("Default project color")
            Text(verbatim: preferences.defaultProjectColor.displayName).settingsDescription()
        }
        .pickerStyle(.segmented)
        .id(systemColorChanges)
        .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in
            systemColorChanges += 1
        }
    }
}
