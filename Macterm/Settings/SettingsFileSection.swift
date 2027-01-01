import SwiftUI

/// Settings → General → Settings File: the path of `settings.yaml`, a button
/// that opens it, and the lines that Macterm does not use as they are.
struct SettingsFileSection: View {
    @Environment(AppState.self) private var appState

    private var file: PreferenceFile { Preferences.shared.file }

    /// The keys whose theme or font this Mac does not have.
    @State private var missing: [SettingsKey] = []

    /// The record of the move of the Ghostty config, when it has something
    /// to show.
    @State private var move: GhosttyMoveRecord?
    @State private var showsMove = false

    /// More problems than this give one line with their number.
    private static let mostProblems = 10

    var body: some View {
        let contents = file.store.contents
        Section(GeneralEntries.settingsFile) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                Text(verbatim: (file.store.file.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .appKitHelp(verbatim: file.store.file.path)
                Spacer(minLength: 8)
                Button("Open") { appState.openSettingsFile() }
            }
            .onAppear { move = GhosttyMoveRecord.read(from: GhosttyMoveRecord.url()).flatMap { $0.hasNews ? $0 : nil } }
            .task(id: contents.values) { missing = await Self.missing(in: contents) }
            .settingsFirstPart(of: GeneralEntries.settingsFile)
            .settingsLateRows([move?.items.count ?? 0, missing.count])

            if let move, !move.items.isEmpty {
                HStack {
                    Text("Ghostty settings that Macterm did not copy, or only in part")
                    Spacer(minLength: 8)
                    Button("Show List") { showsMove = true }
                }
                .sheet(isPresented: $showsMove) {
                    GhosttyMoveSheet(record: move) { appState.openSettingsFile() }
                }
                .settingsPart(of: GeneralEntries.settingsFile)
            }

            if let error = file.writeError, file.isWritable {
                SettingsFileProblemRow(title: Text("Macterm did not save your last change."), reason: SettingsFileText.reason(of: error))
                    .settingsPart(of: GeneralEntries.settingsFile)
            }

            let problems = contents.problems
            ForEach(Array(problems.prefix(Self.mostProblems).enumerated()), id: \.offset) { _, problem in
                SettingsFileProblemRow(title: Self.title(of: problem), reason: SettingsFileText.reason(of: problem.reason))
                    .settingsPart(of: GeneralEntries.settingsFile)
            }
            if problems.count > Self.mostProblems {
                Text("Other lines with a problem: \(problems.count - Self.mostProblems)")
                    .settingsSecondaryText()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .settingsPart(of: GeneralEntries.settingsFile)
            }

            ForEach(missing, id: \.path) { key in
                SettingsFileProblemRow(title: Text(verbatim: key.path), reason: SettingsFileText.isMissing(key))
                    .settingsPart(of: GeneralEntries.settingsFile)
            }
        }
    }

    /// The search for a font can be slow, so it is not on the main thread.
    private static func missing(in contents: SettingsFileContents) async -> [SettingsKey] {
        let directories = TerminalThemeCatalog.directories
        let named = SettingsKey.all.filter { $0.group == "terminal" && contents.written.contains($0) }
            .compactMap { key in contents.values[key].map { (key, $0) } }
        return await Task.detached {
            named.filter { key, value in
                switch (key.kind, value) {
                case let (.theme, .text(name)): !TerminalSettings.hasTheme(name, in: directories)
                case let (.font, .text(name)): !name.isEmpty && !TerminalSettings.hasFont(name)
                case let (.names, .list(names)): !names.allSatisfy(TerminalSettings.hasFont)
                default: false
                }
            }.map(\.0)
        }.value
    }

    private static func title(of problem: SettingsProblem) -> Text {
        guard let line = problem.line else { return Text(verbatim: problem.path) }
        return Text("\(problem.path), line \(line)", comment: "Settings → Settings File: a key of the file and its line")
    }
}

private struct SettingsFileProblemRow: View {
    let title: Text
    let reason: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .frame(width: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2 + SettingsDescription.gap) {
                title
                Text(reason).settingsSecondaryText()
            }
        }
    }
}

/// The banner at the top of each pane with settings of `settings.yaml` while
/// Macterm does not write the file. Those settings are off meanwhile
/// (`inSettingsFile`).
struct SettingsFileBanner: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        if let caption = SettingsFileText.caption(of: Preferences.shared.file.store.state) {
            Section {
                SettingsInfoBlock(symbol: "exclamationmark.triangle.fill", tint: .orange) {
                    VStack(alignment: .leading) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("You cannot change these settings now")
                            Text(caption).settingsSecondaryText()
                        }
                        Button("Open Settings File") { appState.openSettingsFile() }
                    }
                }
            }
        }
    }
}

private struct InSettingsFile: ViewModifier {
    func body(content: Content) -> some View {
        content.disabled(!Preferences.shared.file.isWritable)
    }
}

extension View {
    /// Controls that write `settings.yaml`. They are off while Macterm does
    /// not write the file.
    func inSettingsFile() -> some View {
        modifier(InSettingsFile())
    }
}

/// What Settings says about the file.
enum SettingsFileText {
    /// Why Macterm does not write the file, or nil when it does.
    static func caption(of state: SettingsFileStore.State) -> String? {
        switch state {
        case .good: nil
        case let .bad(error): reason(of: error)
        case let .newer(version): reason(of: .newerVersion(version))
        }
    }

    static func reason(of error: SettingsFileError) -> String {
        switch error {
        case let .syntax(line?, _):
            String(localized: """
            Line \(line) of the settings file has an error. Macterm uses the last good settings until you correct the file.
            """)
        case .syntax(nil, _):
            String(localized: "The settings file has an error. Macterm uses the last good settings until you correct the file.")
        case let .repeatedKey(name, line):
            String(localized: """
            Line \(line) of the settings file has the key \(
                name
            ) a second time. Macterm uses the last good settings until you correct the file.
            """)
        case .unreadable:
            String(localized: "Macterm cannot open the settings file. Make sure that you can read the file.")
        case .notUTF8:
            String(localized: "The settings file is not UTF-8 text. Save it as UTF-8.")
        case .newerVersion:
            String(localized: "A newer version of Macterm wrote the settings file. Update Macterm to change the settings.")
        case .readOnly:
            String(localized: "The settings file is read-only.")
        case .folderReadOnly:
            String(localized: "You cannot write to the folder of the settings file.")
        case .diskFull:
            String(localized: "The disk is full.")
        case .unwritable:
            String(localized: "Macterm cannot write the settings file.")
        case let .notEditable(path):
            String(localized: "Macterm cannot change \(path) in the settings file. Change it in the file.")
        case let .wrongValue(path):
            String(localized: "The value of \(path) is not correct.")
        }
    }

    static func isMissing(_ key: SettingsKey) -> String {
        key.kind == .theme
            ? String(localized: "This Mac does not have this theme. Macterm shows its default theme.")
            : String(localized: "This Mac does not have this font. Macterm shows another font.")
    }

    static func reason(of problem: SettingsProblem.Reason) -> String {
        switch problem {
        case .unknownKey:
            String(localized: "Macterm does not know this key.")
        case .wrongValue:
            String(localized: "This value is not correct. Macterm uses the default.")
        case let .outOfRange(used):
            String(localized: "This value is out of range. Macterm uses \(text(of: used)).")
        case let .unknownName(name):
            String(localized: "Macterm does not know the keybind \(name).")
        case .notAGroup:
            String(localized: "This must be a group of keys.")
        }
    }

    /// As the file has it.
    private static func text(of value: SettingsValue) -> String {
        switch value {
        case let .bool(value): "\(value)"
        case let .integer(value): "\(value)"
        case let .number(value): TerminalSettings.format(value)
        case let .text(value): value
        case let .list(values): values.joined(separator: ", ")
        case let .pair(first, second): "\(first),\(second)"
        }
    }
}

extension AppState {
    /// Opens `settings.yaml` in the user's terminal editor, at the line with
    /// the error when it does not read. Makes the file first when there is
    /// none, so that the editor has the version and the schema.
    func openSettingsFile() {
        let file = Preferences.shared.file
        do {
            try file.makeFile()
        } catch {
            presentToast(String(localized: "Macterm cannot make the settings file."))
            return
        }
        var line: Int?
        if case let .bad(error) = file.store.state { line = error.line }
        appDelegate?.finderServices.openTextFiles([file.store.file.path], line: line)
    }
}
