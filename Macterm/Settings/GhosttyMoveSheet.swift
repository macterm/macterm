import SwiftUI

/// What the one-time move of the Ghostty config did (`GhosttyMoveRun`), and
/// the list of what could not come over. It shows one time after the move,
/// and Settings → General → Settings File opens it again.
struct GhosttyMoveSheet: View {
    let record: GhosttyMoveRecord
    let openSettingsFile: () -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isDoneFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Macterm now keeps its own settings")
                    .font(.headline)
                Text(GhosttyMoveText.summary(of: record))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let themes = GhosttyMoveText.colorThemes(of: record) {
                    Text(themes)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(20)

            if !record.items.isEmpty {
                List {
                    ForEach(files, id: \.self) { file in
                        Section {
                            ForEach(Array(record.items.filter { $0.file == file }.enumerated()), id: \.offset) { _, item in
                                GhosttyMoveRow(item: item)
                            }
                        } header: {
                            Text(verbatim: (file as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .appKitHelp(verbatim: file)
                        }
                    }
                }
                .frame(height: 320)
            }

            HStack {
                Button("Open Settings File") {
                    dismiss()
                    openSettingsFile()
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .focused($isDoneFocused)
            }
            .padding(20)
        }
        .frame(width: 560)
        // With Keyboard navigation on, the first button would have the focus
        // ring beside the blue Done, and Space would press it. AppKit gives
        // the focus to the first button after `onAppear`, so the change waits
        // for the next turn. A sheet ignores `defaultFocus` and
        // `prefersDefaultFocus` for a button (macOS 27.2).
        .onAppear {
            DispatchQueue.main.async { isDoneFocused = true }
        }
        // Escape too.
        .onExitCommand { dismiss() }
    }

    /// In the order of the list.
    private var files: [String] {
        record.items.reduce(into: []) { files, item in
            if !files.contains(item.file) { files.append(item.file) }
        }
    }
}

private struct GhosttyMoveRow: View {
    let item: GhosttyMoveItem

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = GhosttyMoveText.title(of: item) {
                HStack(alignment: .firstTextBaseline) {
                    Text(verbatim: title)
                        .font(.body.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    if let line = item.line {
                        Text("Line \(line)", comment: "The number of a line in a config file")
                            .settingsSecondaryText()
                            .fixedSize()
                    }
                }
            }
            Text(GhosttyMoveText.reason(of: item))
                .settingsSecondaryText()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// The words of the sheet, for a user who does not know what a config file is.
enum GhosttyMoveText {
    static func summary(of record: GhosttyMoveRecord) -> String {
        switch record.outcome {
        case .settingsFromElsewhere:
            String(localized: """
            Macterm no longer reads Ghostty’s settings. Macterm had settings of its own already, so it copied nothing.
            """)
        case .gaveUp:
            String(localized: """
            Macterm no longer reads Ghostty’s settings. It tried to copy yours two times, and could not. \
            It uses its own settings now.
            """)
        case .started,
             .done:
            if record.items.isEmpty {
                String(localized: "Macterm no longer reads Ghostty’s settings. It copied yours.")
            } else if record.copied.isEmpty {
                String(localized: """
                Macterm no longer reads Ghostty’s settings. The items below were not copied, or only in part, \
                so some can work differently now. You can see this list again in Settings → General.
                """)
            } else {
                String(localized: """
                Macterm no longer reads Ghostty’s settings. It copied yours. The items below were not copied, \
                or only in part, so some can work differently now. You can see this list again in Settings → General.
                """)
            }
        }
    }

    /// Where the user's colors are now. Nil when there were none.
    static func colorThemes(of record: GhosttyMoveRecord) -> String? {
        switch (record.colorThemes?.light, record.colorThemes?.dark) {
        case (nil, nil): nil
        case let (light?, nil):
            String(localized: "Your colors are in a new theme: “\(light)” for light mode.")
        case let (nil, dark?):
            String(localized: "Your colors are in a new theme: “\(dark)” for dark mode.")
        case let (light?, dark?):
            if light == dark {
                String(localized: "Your colors are in a new theme: “\(light)”.")
            } else {
                String(localized: "Your colors are in two new themes: “\(light)” for light mode and “\(dark)” for dark mode.")
            }
        }
    }

    /// The line, as much of it as the list has. Nil for a whole file.
    static func title(of item: GhosttyMoveItem) -> String? {
        guard let key = item.key else {
            return item.line == nil ? nil : String(
                localized: "A line that Macterm does not show",
                comment: "In the list of Ghostty config lines"
            )
        }
        return item.value.map { "\(key) = \($0)" } ?? key
    }

    static func reason(of item: GhosttyMoveItem) -> String {
        switch item.reason {
        case .noSetting:
            if isShortcut(item) {
                String(localized: "This shortcut does not work now.")
            } else if item.key == splitOpacity {
                alwaysDims
            } else if item.key == bell {
                bellInTheDock
            } else {
                String(localized: "Macterm has no setting for this.")
            }
        case .shortcutsAsk:
            String(localized: "Macterm has no setting for this. It asks you when Shortcuts first controls it after each start.")
        case .noEffect:
            String(localized: "This never had an effect in Macterm.")
        case .rejected:
            String(localized: "This line has an error. It never had an effect.")
        case let .nearest(used):
            nearest(item, used: used)
        case .onlyPart:
            onlyPart(item)
        case .settingStays:
            String(localized: "Your Macterm settings have a different value, and it stays.")
        case .fileNotRead:
            String(localized: "Macterm could not read this file.")
        case .noTheme:
            String(localized: "Macterm did not find this theme. It shows its default theme.")
        case .notAColor:
            String(localized: "A theme can change only colors in Macterm.")
        case .darkModeOnly:
            String(localized: """
            This color is in your dark mode theme only. In light mode, Macterm showed the background of your theme, and it still does.
            """)
        case let .newTheme(name):
            String(localized: "Your colors are in a new theme: “\(name)”.")
        }
    }

    private static let splitOpacity = "unfocused-split-opacity"

    private static var alwaysDims: String {
        String(localized: "Macterm always dims unfocused splits, by its own amount.")
    }

    private static let bell = "bell-features"

    private static var bellInTheDock: String {
        String(localized: "A bell always shows in the Dock and never plays a sound in Macterm.")
    }

    /// The shortcuts of macOS, which work with no line.
    private static let shortcutsOfMacOS: Set<String> = Set(["cmd", "command", "super"].flatMap {
        ["\($0)+c=copy_to_clipboard", "\($0)+v=paste_from_clipboard"]
    })

    /// A line that turns a shortcut off is not a shortcut that stopped.
    private static func isShortcut(_ item: GhosttyMoveItem) -> Bool {
        guard item.key == "keybind", let value = item.value else { return false }
        return value != "clear" && !shortcutsOfMacOS.contains(value) && !["=unbind", "=ignore"].contains { value.hasSuffix($0) }
    }

    /// The name of the setting, the values that it takes, and the one that
    /// Macterm uses.
    private static func nearest(_ item: GhosttyMoveItem, used: String) -> String {
        func range(_ setting: String, _ lowest: String, _ highest: String) -> String {
            String(
                localized: "“\(setting)” can be \(lowest) to \(highest). Macterm uses \(used).",
                comment: "The arguments are the name of a setting, its lowest and highest value, and the value in use."
            )
        }
        let padding = TerminalSettings.paddingRange
        switch item.key.map({ GhosttyMoveKeys.newNames[$0] ?? $0 }) {
        case "font-size":
            let sizes = TerminalSettings.fontSizeRange
            return range(
                String(localized: "Font size"), TerminalSettings.format(sizes.lowerBound), TerminalSettings.format(sizes.upperBound)
            )
        case "window-padding-x":
            return range(String(localized: "Horizontal padding"), "\(padding.lowerBound)", "\(padding.upperBound)")
        case "window-padding-y":
            return range(String(localized: "Vertical padding"), "\(padding.lowerBound)", "\(padding.upperBound)")
        case "adjust-cell-height":
            let heights = TerminalBehavior.lineHeightRange
            return range(String(localized: "Line height"), "\(heights.lowerBound)%", "\(heights.upperBound)%")
        case MouseScrollMultiplier.key:
            let speeds = TerminalBehavior.trackpadScrollRange
            let lowest = TerminalSettings.format(speeds.lowerBound), highest = TerminalSettings.format(speeds.upperBound)
            return String(localized: """
            “Trackpad speed” and “Mouse wheel speed” can be \(lowest) to \(highest). Macterm uses the nearest speed.
            """)
        case splitOpacity:
            // In the list of a build that had a setting for the dim.
            return alwaysDims
        case "cursor-style":
            return String(localized: "The cursor cannot be a hollow block. Macterm uses a block.")
        default:
            return String(localized: "The setting cannot have this value. Macterm uses \(used).")
        }
    }

    private static func onlyPart(_ item: GhosttyMoveItem) -> String {
        switch item.key {
        case "cursor-style":
            String(localized: "The cursor has this shape at the prompt too now. It was a bar there before.")
        case "font-feature":
            String(localized: "“Font ligatures” can only turn ligatures on or off.")
        case bell:
            // In the list of a build that had settings for the bell.
            bellInTheDock
        default:
            String(localized: "Macterm has a setting for only a part of this.")
        }
    }
}
