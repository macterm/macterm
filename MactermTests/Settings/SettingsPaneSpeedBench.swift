import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The time from the choice of a pane in the Settings sidebar to its first
/// complete frame (issue 1438). A measure, not a check, so it runs only on
/// request: `TEST_RUNNER_MACTERM_SETTINGS_BENCH=<output file>`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["MACTERM_SETTINGS_BENCH"] != nil))
struct SettingsPaneSpeedBench {
    @Test
    func panes() async throws {
        let state = TestModel.appState()
        let window = Self.window(SettingsView().environment(state).environment(TestModel.projectStore(state)))
        defer { window.close() }
        try await Task.sleep(for: .seconds(2))
        let table = try #require(Self.views(in: window.contentView).lazy.compactMap { $0 as? NSTableView }.first)
        let updates = try #require(SettingsPane.visible.firstIndex(of: .updates))
        // From Updates each time, so that the end of a heavy pane does not
        // count for the next one.
        for visit in 1 ... 3 {
            for (row, pane) in SettingsPane.visible.enumerated() where ![.extensions, .updates].contains(pane) {
                let open = await Self.time(window) { table.selectRowIndexes([row], byExtendingSelection: false) }
                Self.write("visit \(visit) \(pane.rawValue): \(open)")
                if visit == 1 { try Self.picture(window, Self.output + ".\(pane).png") }
                let leave = await Self.time(window) { table.selectRowIndexes([updates], byExtendingSelection: false) }
                Self.write("visit \(visit) \(pane.rawValue) → Updates: \(leave)")
            }
        }
        // The stacks of the main thread while one pane opens again and again.
        for pane in [SettingsPane.keymaps, .appearance, .passwords, .general, .animations] {
            let row = try #require(SettingsPane.visible.firstIndex(of: pane))
            let sample = Process()
            sample.executableURL = URL(filePath: "/usr/bin/sample")
            sample.arguments = ["\(getpid())", "6", "1", "-mayDie", "-file", Self.output + ".\(pane).sample.txt"]
            try sample.run()
            while sample.isRunning {
                table.selectRowIndexes([row], byExtendingSelection: false)
                try await Task.sleep(for: .milliseconds(50))
                table.selectRowIndexes([updates], byExtendingSelection: false)
                try await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    enum Part: String, CaseIterable {
        case none
        case text
        case plainButton
        case keybindButton
        case menu
        case swiftUIMenu
        case capture
        case hover
        case help
        case clearBadge
        case full
        case fullInList
        case fullInLazyStack
        case oneRow
        case fullInSections
        case fullInLazyRow
    }

    @Observable
    final class Shown {
        var part = Part.none
    }

    private struct Rows: View {
        let shown: Shown

        var body: some View {
            switch shown.part {
            case .none: Color.clear
            case .fullInList:
                List { ForEach(HotkeyAction.allCases) { row($0) } }
            case .fullInLazyStack:
                ScrollView { LazyVStack { ForEach(HotkeyAction.allCases) { row($0) } } }
            case .oneRow:
                Form { Section { Text(verbatim: "x") } }.formStyle(.grouped)
            case .fullInSections:
                Form { ForEach(HotkeyAction.allCases) { action in Section { row(action) } } }.formStyle(.grouped)
            case .fullInLazyRow:
                Form { Section { LazyVStack { ForEach(HotkeyAction.allCases) { row($0) } } } }.formStyle(.grouped)
            default:
                Form { Section { ForEach(HotkeyAction.allCases) { row($0) } } }.formStyle(.grouped)
            }
        }

        private func row(_ action: HotkeyAction) -> some View {
            HStack(spacing: 8) {
                Text(verbatim: action.rawValue)
                Spacer(minLength: 0)
                part(action)
            }
        }

        private var isFull: Bool { [.full, .fullInList, .fullInLazyStack, .fullInSections, .fullInLazyRow].contains(shown.part) }

        @ViewBuilder
        private func part(_ action: HotkeyAction) -> some View {
            switch shown.part {
            case .plainButton: Button("cmd") {}.buttonStyle(.bordered).frame(width: 140)
            case .swiftUIMenu: Menu("x") { Button("y") {} }.frame(width: 40)
            case .hover: Color.clear.frame(width: 140, height: 20).background(RowHoverTracker(isHovered: .constant(false)))
            case .help: Color.clear.frame(width: 140, height: 20).appKitHelp(verbatim: "help")
            case .clearBadge: Color.clear.frame(width: 15, height: 15)
                .overlay(ClearBadgeButton(isHidden: false, isPressed: .constant(false), action: {}))
            default: EmptyView()
            }
            if shown.part == .keybindButton || isFull {
                KeybindButton(shortcut: "cmd+k", isCapturing: false, isUnmapped: false, onRecord: {}, onClear: {}).frame(width: 140)
            }
            if shown.part == .capture || isFull {
                Color.clear.frame(width: 20, height: 20).background(HotkeyCaptureView(
                    binding: .action(action), isCapturing: false, onClear: {}, onCapture: { _ in }
                ))
            }
            if shown.part == .menu || isFull {
                KeymapRowMenu(global: .constant(false), globalLocked: false, passthrough: .constant(false), hasKeybind: true)
                    .frame(width: 16)
            }
        }
    }

    /// The cost of each part of a Keymaps row, in as many rows as the pane has.
    @Test
    func parts() async throws {
        let shown = Shown()
        let window = Self.window(Rows(shown: shown))
        defer { window.close() }
        try await Task.sleep(for: .seconds(1))
        for visit in 1 ... 2 {
            for part in Part.allCases where part != .none {
                let line = await Self.time(window) { shown.part = part }
                Self.write("part visit \(visit) \(part.rawValue) x\(HotkeyAction.allCases.count): \(line)")
                shown.part = .none
                try await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    /// The reads that the panes do on the main thread.
    @Test
    func reads() {
        func measure(_ name: String, _ work: () -> Void) {
            for pass in 1 ... 2 {
                let start = CFAbsoluteTimeGetCurrent()
                work()
                Self.write("read \(name) \(pass): \(Self.ms(since: start))")
            }
        }
        let types = TextFileDefaults.contentTypes()
        measure("contentTypes") { _ = TextFileDefaults.contentTypes() }
        measure("typesNotOpenedHere(\(types.count))") { _ = TextFileDefaults.typesNotOpenedHere(types) }
        measure("fullDiskAccess") { _ = FullDiskAccess.isGranted() }
        measure("defaultFileLocations") { _ = GhosttyConfigSource.defaultFileLocations() }
        measure("userGhosttyConfigText") { _ = MactermConfig.userGhosttyConfigText() }
        measure("languages") { _ = AppLanguage.available.map(AppLanguage.nativeName(of:)) }
        measure("symbols x80") {
            for action in HotkeyAction.allCases {
                _ = HotkeyRegistry.conflictKey(for: action.defaultShortcut)
            }
        }
        measure("search fields x80") {
            for action in HotkeyAction.allCases {
                _ = action.searchFields(shortcut: action.defaultShortcut)
            }
        }
        let themes = TerminalThemeCatalog.load(directories: TerminalThemeCatalog.directories)
        let fonts = TerminalFontCatalog.load()
        measure("fill theme menu (\(themes.themes.count))") {
            let popUp = TerminalThemePopUp(isLightSide: true, selection: .constant("x"), catalog: themes)
            TerminalThemePopUp.Coordinator(parent: popUp).fill(NSPopUpButton())
        }
        measure("fill font menu (\(fonts.families.count))") {
            let popUp = TerminalFontPopUp(selection: .constant(""), catalog: fonts)
            TerminalFontPopUp.Coordinator(parent: popUp).fill(NSPopUpButton())
        }
    }

    // MARK: - Harness

    private static let output = ProcessInfo.processInfo.environment["MACTERM_SETTINGS_BENCH"] ?? ""

    private static func write(_ line: String) {
        if !FileManager.default.fileExists(atPath: output) { FileManager.default.createFile(atPath: output, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: output) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((line + "\n").utf8))
        try? handle.close()
    }

    private static func picture(_ window: NSWindow, _ path: String) throws {
        let view = try #require(window.contentView)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: path))
    }

    private static func ms(since start: CFAbsoluteTime) -> String {
        String(format: "%.1f ms", (CFAbsoluteTimeGetCurrent() - start) * 1000)
    }

    private static func window(_ content: some View) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 700, height: 600),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.keepOffTiling()
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: content)
        window.orderFrontRegardless()
        return window
    }

    /// Each change of the view tree in the first 1.5 s after `change`, and the
    /// longest time that the main thread gave no turn.
    private static func time(_ window: NSWindow, _ change: () -> Void) async -> String {
        let start = CFAbsoluteTimeGetCurrent()
        var last = start
        var longest = 0.0
        var count = views(in: window.contentView).count
        var steps: [String] = []
        change()
        while last - start < 1.5 {
            try? await Task.sleep(for: .milliseconds(1))
            window.displayIfNeeded()
            let now = CFAbsoluteTimeGetCurrent()
            longest = max(longest, now - last)
            last = now
            let found = views(in: window.contentView).count
            if found != count {
                steps.append("\(ms(since: start)) → \(found) views")
                count = found
            }
        }
        return "blocked \(String(format: "%.1f ms", longest * 1000)); " + steps.joined(separator: ", ")
    }

    private static func views(in view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return [view] + view.subviews.flatMap { views(in: $0) }
    }

    private static func census(_ window: NSWindow) -> String {
        let names = views(in: window.contentView).map { String(describing: type(of: $0)).prefix(90) }
        return Dictionary(grouping: names, by: { $0 }).map { ($0.value.count, $0.key) }
            .sorted { $0.0 > $1.0 }.map { "    \($0.0) \($0.1)" }.joined(separator: "\n")
    }
}
