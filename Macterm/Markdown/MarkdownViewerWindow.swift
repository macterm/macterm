import AppKit
import os
import SwiftUI
import UniformTypeIdentifiers

private let logger = Logger(subsystem: appBundleID, category: "MarkdownViewer")

/// The window of a Markdown document. A class of its own, so that the rules
/// of the terminal windows leave it out by its type
/// (`AppDelegate.isTerminalWindowCandidate`).
final class MarkdownViewerWindow: NSWindow {
    /// The keys that act only in the viewer. The window gets them before the
    /// menu bar, where ⌘[ and others are commands of the terminal.
    enum Key: CaseIterable {
        case back
        case openInEditor
        case zoomIn
        case zoomOut
        case actualSize
        case find
        case findNext
        case findPrevious

        var shortcuts: [String] {
            switch self {
            case .back: ["cmd+["]
            case .openInEditor: ["cmd+e"]
            case .zoomIn: ["cmd+=", "cmd+shift+="]
            case .zoomOut: ["cmd+-"]
            case .actualSize: ["cmd+0"]
            case .find: ["cmd+f"]
            case .findNext: ["cmd+g"]
            case .findPrevious: ["cmd+shift+g"]
            }
        }

        init?(_ event: NSEvent) {
            let match = Self.allCases.first { key in
                key.shortcuts.contains { HotkeyRegistry.parseShortcut($0)?.matches(event) == true }
            }
            guard let match else { return nil }
            self = match
        }
    }

    var viewer: MarkdownViewer? { delegate as? MarkdownViewer }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let key = Key(event), let viewer, viewer.perform(key) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_: Any?) {
        viewer?.escape()
    }
}

/// The open viewer windows.
@MainActor @Observable
final class MarkdownViewers {
    static let shared = MarkdownViewers()

    private(set) var viewers: [MarkdownViewer] = []
    /// The viewer whose window has the keys, for its items in the File menu.
    fileprivate(set) var key: MarkdownViewer?

    /// Opens a file in the terminal editor. `AppDelegate` sets it.
    @ObservationIgnored
    var openInEditor: (URL) -> Void = { _ in }

    /// The viewer of the file, in front: the one that shows the file now, or
    /// a new one.
    @discardableResult
    func open(_ url: URL) -> MarkdownViewer {
        let viewer = viewers.first { Self.isSameFile($0.url, url) } ?? add(url)
        viewer.window.makeKeyAndOrderFront(nil)
        return viewer
    }

    /// Asks for a file and opens it. The panel starts in `folder`.
    func openFromPanel(folder: String?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["md", "markdown"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        if let folder { panel.directoryURL = URL(filePath: folder, directoryHint: .isDirectory) }
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            open(url)
        }
    }

    func add(_ url: URL) -> MarkdownViewer {
        let viewer = MarkdownViewer(url: url, owner: self)
        let last = viewers.last?.window
        viewers.append(viewer)
        viewer.place(after: last)
        return viewer
    }

    fileprivate func remove(_ viewer: MarkdownViewer) {
        viewers.removeAll { $0 === viewer }
        if key === viewer { key = nil }
    }

    private static func isSameFile(_ first: URL, _ second: URL) -> Bool {
        first.resolvingSymlinksInPath().standardizedFileURL.path == second.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

/// One viewer window: its file, its text and its history.
@MainActor
final class MarkdownViewer: NSObject {
    static let restorationIdentifier = NSUserInterfaceItemIdentifier("macterm.markdown-viewer")
    private static let frameName = "MarkdownViewer"
    private static let urlKey = "macterm.markdown.url"
    private static let scaleKey = "macterm.markdown.scale"
    private static let scales: [CGFloat] = [0.5, 0.67, 0.75, 0.85, 1, 1.15, 1.3, 1.5, 1.75, 2, 2.5, 3]

    /// A document that the user went away from, for Back.
    private struct Visit {
        let url: URL
        let position: Position
        let openSections: [String: Bool]
    }

    /// Where the window shows a document after its next load.
    private enum Position {
        case character(Int, offset: CGFloat)
        case anchor(String)

        static let top = Position.character(0, offset: 0)
    }

    private(set) var url: URL
    let window: MarkdownViewerWindow
    let textView = MarkdownTextView.make()
    private let scrollView = NSScrollView()
    private weak var owner: MarkdownViewers?

    private(set) var content: MarkdownFileContent?
    private var builder: MarkdownBuilder?
    private var outline: MarkdownOutline?
    private(set) var scale: CGFloat = 1
    private var history: [Visit] = []
    private var watcher: MarkdownFileWatcher?
    private var load: Task<Void, Never>?

    fileprivate init(url: URL, owner: MarkdownViewers) {
        self.url = url
        self.owner = owner
        window = MarkdownViewerWindow(
            contentRect: NSRect(x: 0, y: 0, width: 820, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: true
        )
        super.init()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 320, height: 240)
        window.tabbingMode = .disallowed
        window.identifier = Self.restorationIdentifier
        window.isRestorable = true
        window.restorationClass = MarkdownViewer.self
        window.delegate = self
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        textView.delegate = self
        window.contentView = scrollView
        window.initialFirstResponder = textView
        followWindowScheme()
        show(url, at: .top)
    }

    /// The first window opens at the place of the last one. Each other window
    /// opens a little below the one before it.
    fileprivate func place(after last: NSWindow?) {
        window.center()
        guard let last else {
            window.setFrameAutosaveName(Self.frameName)
            return
        }
        window.setFrame(last.frame, display: false)
        let topLeft = last.cascadeTopLeft(from: .zero)
        window.setFrameTopLeftPoint(window.cascadeTopLeft(from: topLeft))
    }

    /// The light or dark look of the app's windows, which follows the Ghostty
    /// config (`window-theme`), as Settings does.
    private func followWindowScheme() {
        withObservationTracking {
            _ = GhosttyApp.shared.configVersion
            window.appearance = NSAppearance(named: MactermTheme.colorScheme == .dark ? .darkAqua : .aqua)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followWindowScheme() }
        }
    }

    // MARK: Documents

    private func show(_ url: URL, at position: Position, openSections: [String: Bool] = [:]) {
        self.url = url
        content = nil
        window.title = url.lastPathComponent
        window.representedURL = url
        window.invalidateRestorableState()
        watcher = MarkdownFileWatcher(url: url) { [weak self] in self?.reload() }
        read(at: position, openSections: openSections)
    }

    /// Reads the file again and keeps the place. When the file is not there,
    /// the text stays: an editor can remove the file for a moment.
    private func reload() {
        guard content != nil else { return }
        read(at: nil, openSections: builder?.openSections ?? [:])
    }

    /// Reads and parses the file, not on the main thread, then shows it.
    private func read(at position: Position?, openSections: [String: Bool]) {
        load?.cancel()
        let url = url
        let shown = content
        load = Task { [weak self] in
            let (content, outline) = await Task.detached(priority: .userInitiated) {
                let content = MarkdownFile.read(url)
                guard content != shown, case let .text(text) = content else { return (content, MarkdownOutline?.none) }
                return (content, MarkdownOutline(MarkdownParser.parse(text)))
            }.value
            guard !Task.isCancelled, let self else { return }
            if content == shown { return }
            if content == .missing, shown != nil { return }
            self.content = content
            show(content, outline: outline, at: position, openSections: openSections)
        }
    }

    /// Waits for the read of the file that runs now.
    func waitForLoad() async {
        await load?.value
    }

    private func show(_ content: MarkdownFileContent, outline: MarkdownOutline?, at position: Position?, openSections: [String: Bool]) {
        self.outline = outline
        guard let outline else {
            logger.info("cannot show the file: \(String(describing: content), privacy: .public)")
            builder = nil
            let view = NSHostingView(rootView: MarkdownProblemView(content: content) { [weak self] in self?.openInEditor() })
            view.sizingOptions = []
            window.contentView = view
            return
        }
        if window.contentView !== scrollView {
            window.contentView = scrollView
            window.makeFirstResponder(textView)
        }
        build(outline, openSections: openSections, at: position)
    }

    /// Makes the text. With no position, the text on screen stays on screen.
    private func build(_ outline: MarkdownOutline, openSections: [String: Bool], at position: Position?) {
        let place = textView.firstVisible
        let old = textView.string
        let builder = MarkdownBuilder(outline: outline, scale: scale, openSections: openSections)
        self.builder = builder
        textView.scale = scale
        textView.textStorage?.setAttributedString(builder.build())
        switch position {
        case nil: textView.scroll(toCharacter: Self.index(place.index, from: old, to: textView.string), offset: place.offset)
        case let .character(index, offset): textView.scroll(toCharacter: index, offset: offset)
        case let .anchor(name): scroll(toAnchor: name)
        }
    }

    /// The place of a character after a change of the text. The text before
    /// the change and the text after it keep their places.
    static func index(_ index: Int, from old: String, to new: String) -> Int {
        let old = Array(old.utf16)
        let new = Array(new.utf16)
        let shorter = min(old.count, new.count)
        var start = 0
        while start < shorter, old[start] == new[start] {
            start += 1
        }
        if index < start { return index }
        var end = 0
        while end < shorter - start, old[old.count - 1 - end] == new[new.count - 1 - end] {
            end += 1
        }
        if index >= old.count - end { return index + new.count - old.count }
        return min(index, max(0, new.count - end))
    }

    // MARK: Sections and anchors

    /// Opens or closes a section. Only its own text changes.
    private func setSection(_ key: String, open isOpen: Bool) {
        guard let builder, let storage = textView.textStorage, let range = range(ofSection: key),
              let text = builder.setOpen(isOpen, section: key)
        else { return }
        storage.replaceCharacters(in: range, with: text)
    }

    private func range(ofSection key: String) -> NSRange? {
        guard let storage = textView.textStorage else { return nil }
        var found: NSRange?
        storage.enumerateAttribute(.markdownSections, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if (value as? [String])?.contains(key) == true {
                found = found.map { NSUnionRange($0, range) } ?? range
            } else if found != nil {
                stop.pointee = true
            }
        }
        return found
    }

    private func scroll(toAnchor name: String) {
        guard !name.isEmpty else { return textView.scroll(toCharacter: 0) }
        for key in outline?.sectionsOfAnchor[name] ?? [] where builder?.isOpen(key) == false {
            setSection(key, open: true)
        }
        guard let index = index(ofAnchor: name) else { return }
        textView.scroll(toCharacter: index)
    }

    private func index(ofAnchor name: String) -> Int? {
        guard let storage = textView.textStorage else { return nil }
        var found: Int?
        storage.enumerateAttribute(.markdownAnchors, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard (value as? [String])?.contains(name) == true else { return }
            found = range.location
            stop.pointee = true
        }
        return found
    }

    // MARK: Actions

    func follow(_ link: MarkdownLink) {
        switch link {
        case let .section(key):
            setSection(key, open: builder?.isOpen(key) == false)
        case let .anchor(name):
            scroll(toAnchor: name)
        case let .web(url):
            NSWorkspace.shared.open(url)
        case let .document(url, anchor):
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return NSSound.beep() }
            let place = textView.firstVisible
            history.append(Visit(
                url: self.url,
                position: .character(place.index, offset: place.offset),
                openSections: builder?.openSections ?? [:]
            ))
            show(url, at: anchor.map(Position.anchor) ?? .top)
        case let .file(url):
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return NSSound.beep() }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .none:
            NSSound.beep()
        }
    }

    func goBack() {
        guard let visit = history.popLast() else { return NSSound.beep() }
        show(visit.url, at: visit.position, openSections: visit.openSections)
    }

    func openInEditor() {
        owner?.openInEditor(url)
    }

    func openWithDefaultApp() {
        NSWorkspace.shared.open(url)
    }

    /// Answers a key of the viewer. False hands the key on.
    func perform(_ key: MarkdownViewerWindow.Key) -> Bool {
        switch key {
        case .back: goBack()
        case .openInEditor: openInEditor()
        case .zoomIn: setScale(Self.scales.first { $0 > scale } ?? scale)
        case .zoomOut: setScale(Self.scales.last { $0 < scale } ?? scale)
        case .actualSize: setScale(1)
        case .find: return find(.showFindInterface)
        case .findNext: return find(.nextMatch)
        case .findPrevious: return find(.previousMatch)
        }
        return true
    }

    private func find(_ action: NSTextFinder.Action) -> Bool {
        guard outline != nil else { return false }
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        textView.performTextFinderAction(sender)
        return true
    }

    private func setScale(_ scale: CGFloat) {
        guard scale != self.scale else { return }
        self.scale = scale
        window.invalidateRestorableState()
        if let outline { build(outline, openSections: builder?.openSections ?? [:], at: nil) }
    }

    /// Escape closes the find bar, then the window.
    func escape() {
        if scrollView.isFindBarVisible {
            _ = find(.hideFindInterface)
            window.makeFirstResponder(textView)
        } else {
            window.performClose(nil)
        }
    }
}

extension MarkdownViewer: NSTextViewDelegate {
    func textView(_: NSTextView, clickedOnLink link: Any, at _: Int) -> Bool {
        let link = (link as? URL)?.absoluteString ?? link as? String ?? ""
        follow(MarkdownLink(link, from: url))
        return true
    }

    /// The link of a section is not an address, so it has no tooltip.
    func textView(_ textView: NSTextView, willDisplayToolTip tooltip: String, forCharacterAt _: Int) -> String? {
        tooltip.hasPrefix(MarkdownBuilder.sectionScheme) ? nil : tooltip
    }
}

extension MarkdownViewer: NSWindowDelegate {
    func windowDidBecomeKey(_: Notification) {
        owner?.key = self
    }

    func windowDidResignKey(_: Notification) {
        if owner?.key === self { owner?.key = nil }
    }

    func windowWillClose(_: Notification) {
        load?.cancel()
        watcher = nil
        owner?.remove(self)
    }

    func window(_: NSWindow, willEncodeRestorableState state: NSCoder) {
        state.encode(url as NSURL, forKey: Self.urlKey)
        state.encode(Double(scale), forKey: Self.scaleKey)
    }
}

/// The system opens the windows again after a quit, when the user's macOS
/// setting says so.
extension MarkdownViewer: NSWindowRestoration {
    static func restoreWindow(
        withIdentifier _: NSUserInterfaceItemIdentifier,
        state: NSCoder,
        completionHandler: @escaping (NSWindow?, (any Error)?) -> Void
    ) {
        guard let url = state.decodeObject(of: NSURL.self, forKey: urlKey) as URL?,
              FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        else { return completionHandler(nil, CocoaError(.fileNoSuchFile)) }
        let viewer = MarkdownViewers.shared.add(url)
        let scale = state.decodeDouble(forKey: scaleKey)
        if scales.contains(where: { abs($0 - scale) < 0.001 }) { viewer.setScale(scale) }
        completionHandler(viewer.window, nil)
    }
}

/// The window when there is no text to show.
struct MarkdownProblemView: View {
    let content: MarkdownFileContent
    let openInEditor: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: "doc.text")
        } description: {
            Text(detail)
        } actions: {
            if content != .missing {
                Button("Open in Editor", action: openInEditor)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: String {
        switch content {
        case .tooLarge: String(localized: "This File Is Too Large")
        case .notText: String(localized: "This File Is Not Text")
        case .missing,
             .text: String(localized: "File Not Found")
        }
    }

    private var detail: String {
        switch content {
        case .tooLarge: String(localized: "The Markdown preview shows files of 5 MB or less.")
        case .notText: String(localized: "The Markdown preview shows files in UTF-8 only.")
        case .missing,
             .text: String(localized: "The file was moved or deleted.")
        }
    }
}

/// The items of the File menu for the viewer in front. With no viewer in
/// front, they are not there: they have no meaning for a terminal window, and
/// ⌘E there is a key of Ghostty.
struct MarkdownViewerMenuItems: View {
    var body: some View {
        if let viewer = MarkdownViewers.shared.key {
            Button("Open in Editor") { viewer.openInEditor() }
                .keyboardShortcut("e")
            Button("Open with Default App") { viewer.openWithDefaultApp() }
            Divider()
        }
    }
}
