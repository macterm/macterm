import SwiftUI

/// What the one-time move of the Ghostty config did (`GhosttyMoveRun`), and
/// the list of what could not come over. It shows one time after the move,
/// and Settings → General → Settings File opens it again.
struct GhosttyMoveSheet: View {
    let record: GhosttyMoveRecord
    let openSettingsFile: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Macterm no longer reads your Ghostty config")
                    .font(.headline)
                Text(GhosttyMoveText.summary(of: record))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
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
            }
            .padding(20)
        }
        .frame(width: 560)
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

/// The words of the sheet.
enum GhosttyMoveText {
    static func summary(of record: GhosttyMoveRecord) -> String {
        switch record.outcome {
        case .settingsFromElsewhere:
            String(localized: """
            Your Macterm settings file was there before, so Macterm uses it and copied nothing from your Ghostty config. \
            Macterm did not change your Ghostty files.
            """)
        case .gaveUp:
            String(localized: """
            Macterm tried two times to copy your settings from it, and could not. Macterm uses its own settings now. \
            Macterm did not change your Ghostty files.
            """)
        case .started,
             .done:
            if record.items.isEmpty {
                String(localized: """
                Macterm copied your settings from it to the Macterm settings file. Macterm did not change your Ghostty files.
                """)
            } else if record.copied.isEmpty {
                String(localized: """
                These lines are not in your Macterm settings. Macterm did not change your Ghostty files.
                """)
            } else {
                String(localized: """
                Macterm copied your settings from it to the Macterm settings file. \
                Macterm could not copy these lines as they were. Macterm did not change your Ghostty files.
                """)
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
            String(localized: "Macterm has no setting for this key.")
        case .shortcutsAsk:
            String(localized: "Macterm has no setting for this key. It asks you when Shortcuts first controls it after each start.")
        case .noEffect:
            String(localized: "This key never had an effect in Macterm.")
        case .rejected:
            String(localized: "This line is not correct. It had no effect.")
        case let .nearest(used):
            String(localized: "The setting cannot have this value. Macterm uses \(used).")
        case .onlyPart:
            String(localized: "Macterm has a setting for one part of this value only.")
        case .settingStays:
            String(localized: "Your Macterm settings have a different value, and it stays.")
        case .fileNotRead:
            String(localized: "Macterm could not read this file.")
        case .noTheme:
            String(localized: "Macterm did not find this theme. It shows its default theme.")
        case .notAColor:
            String(localized: "A theme gives only colors in Macterm.")
        case let .newTheme(name):
            String(localized: """
            Your colors showed over your theme. They are in the new theme “\(name)” now, and Macterm uses it.
            """)
        }
    }
}
