import AppKit
import os
import SwiftUI

private let logger = Logger(subsystem: appBundleID, category: "MarkdownView")

/// A Markdown document as one view: its file, its text, its find bar and its
/// history. It knows nothing of the place that it is in. Its host gives it a
/// size, the keys (`focus()`) and the three actions below.
@MainActor
final class MarkdownView: NSView {
    /// The keys that act only in the document. The view answers them only
    /// while it has the keys, because AppKit asks every view of the window.
    enum Key: CaseIterable {
        case openInEditor
        case zoomIn
        case zoomOut
        case actualSize
        case find
        case findNext
        case findPrevious
        case back
        case forward

        var shortcuts: [String] {
            switch self {
            case .openInEditor: ["cmd+e"]
            case .zoomIn: ["cmd+=", "cmd+shift+="]
            case .zoomOut: ["cmd+-"]
            case .actualSize: ["cmd+0"]
            case .find: ["cmd+f"]
            case .findNext: ["cmd+g"]
            case .findPrevious: ["cmd+shift+g"]
            // ⌘[ is Previous Project in a terminal window, so Back is ⌘←,
            // as in Safari.
            case .back: ["cmd+left"]
            case .forward: ["cmd+right"]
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

    private static let scales: [CGFloat] = [0.5, 0.67, 0.75, 0.85, 1, 1.15, 1.3, 1.5, 1.75, 2, 2.5, 3]

    /// A link, Back or Forward put another file in the view. A file of
    /// `open(_:)` that waited for its ssh host also calls it.
    var onNavigate: () -> Void = {}
    /// Opens a file in the editor. `edit()` is the one caller for this
    /// view's file.
    var openInEditor: (URL) -> Void = { _ in }
    /// Escape while no find bar is open.
    var onEscape: () -> Void = {}
    /// The document took the keys: a click in it, or `focus()`.
    var onFocus: () -> Void = {}
    /// The find bar over the text opened, closed or changed its height. The
    /// height is 0 with no find bar on screen.
    var onFindBarHeight: (CGFloat) -> Void = { _ in }
    /// `canEdit` changed.
    var onCanEdit: (Bool) -> Void = { _ in }
    /// How far below the top of the text, or below the find bar, the scroll
    /// bar starts (`PaneSurface.scrollerTopInset`).
    var scrollerTopInset: CGFloat {
        get { scrollView.scrollerInsets.top }
        set { scrollView.scrollerInsets.top = newValue }
    }

    /// The menu of a right click in the text. Nil keeps the text view's own.
    var contextMenu: ((MarkdownView) -> NSMenu?)?

    /// A document that the user went away from, for Back and Forward.
    private struct Visit {
        let url: URL
        let position: Position
        let openSections: [String: Bool]
    }

    /// Where the view shows a document after its next load. `side` is the
    /// pan of a zoomed document, from the left edge of the text column, as
    /// in `ReadingPlace`: a new page starts at the column edge, and Back
    /// gives the old page its pan again, also at another width.
    private enum Position {
        /// A nil `side` is the left edge of the text column
        /// (`MarkdownTextView.columnEdge`).
        /// `tables` is the scroll of each table (`MarkdownTextView.tableScrolls`).
        case character(Int, offset: CGFloat, side: CGFloat? = nil, tables: [String: CGFloat] = [:])
        case anchor(String)

        static let top = Position.character(0, offset: 0)
    }

    /// Another file of the ssh host that the view goes to. The file on
    /// screen stays, with its history, until the host gives the other one.
    private struct Navigation {
        enum Step {
            case link
            case back
            case forward
        }

        let visit: Visit
        let step: Step
        /// `open(_:)` asked for it, not the user in this view.
        let isFromModel: Bool
    }

    private(set) var url: URL
    let textView = MarkdownTextView.make()
    private let scrollView = MarkdownScrollView()
    private var findBarHeight: CGFloat = 0
    /// The outline at the top left (issue 1101). It is over the text, and
    /// under the find bar.
    let outlineView = MarkdownOutlineView()
    /// The text or an empty state.
    private var shownView: NSView?
    /// The character of each heading of the outline in the text, or nil for
    /// a heading in a closed section.
    private var headingPlaces: [Int?] = []
    /// The heading of the last click on the outline, and the top of the
    /// clip view after its scroll. Near the end of a file the text cannot
    /// scroll the heading to the top, so the scroll alone would mark the
    /// heading before it. The click marks it until the text scrolls.
    private var pickedHeading: (index: Int, top: CGFloat)?
    /// The scroll to a heading that moves now (`glide(to:heading:)`).
    private var glide: Glide?
    /// A step of the glide scrolls now. Any other scroll of the user ends it.
    private var isGlideStep = false
    /// With Reduce Motion on, a scroll to a heading jumps. Tests set it.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The state of the file on screen. Nil until the first read ends.
    private(set) var content: MarkdownFileContent?
    /// False while the view says that its file cannot be opened (it is gone, or
    /// nobody can read it), so an editor has nothing to open. A read that runs
    /// changes nothing.
    private(set) var canEdit = true {
        didSet { if canEdit != oldValue { onCanEdit(canEdit) } }
    }

    /// Where the read that runs now shows the document. Nil keeps the place
    /// and the sections of the text on screen.
    private var target: (position: Position?, openSections: [String: Bool]) = (.top, [:])
    private var builder: MarkdownBuilder?
    private var outline: MarkdownOutline?
    private(set) var scale: CGFloat = 1
    private var back: [Visit] = []
    private var forward: [Visit] = []
    private var watcher: MarkdownFileWatcher?
    private var reading: Task<Void, Never>?
    var highlighter = MarkdownHighlighter.shared
    private var coloring: Task<Void, Never>?

    /// A file on a host.
    private let hosts: RemoteHosts
    /// The host of the file, and the reader of its files.
    private var remote: (host: RemoteHost, files: RemoteFileReader)?
    private var isReadingRemote = false
    /// The connection of the host changed during a read.
    private var hostChangedInRead = false
    /// A read waits until the host connects, and the file on screen stays.
    private var readsWhenConnected = false
    private var navigation: Navigation?
    private var spinner: Task<Void, Never>?
    private weak var spinnerView: NSView?
    /// A read that takes longer shows a spinner.
    static let spinnerDelay: Duration = .milliseconds(300)

    init(url: URL, hosts: RemoteHosts = .shared) {
        self.url = url
        self.hosts = hosts
        super.init(frame: NSRect(x: 0, y: 0, width: 820, height: 800))
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 1
        scrollView.maxMagnification = Self.maxZoom
        scrollView.documentView = textView
        textView.delegate = self
        textView.onFocus = { [weak self] in self?.onFocus() }
        textView.onNeedsDisplay = { [weak self] in self?.pictureChanged() }
        outlineView.onLinesChange = { [weak self] in self?.pictureChanged() }
        scrollView.onFindBarChange = { [weak self] in self?.updateFindBarHeight() }
        scrollView.onMagnify = { [weak self] event in self?.pinchBegan(event) }
        scrollView.onZoom = { [weak self] change in self?.zoomByUser(change) ?? change() }
        addSubview(outlineView)
        outlineView.onPick = { [weak self] index in self?.goToHeading(index) }
        outlineView.onScrollWheel = { [weak self] event in self?.scrollView.scrollWheel(with: event) }
        scrollView.onTile = { [weak self] in self?.placeOutline() }
        textView.onGeometryChange = { [weak self] change in self?.changeGeometry(change) ?? change() }
        scrollView.onGeometryChange = { [weak self] change in self?.changeGeometry(change) ?? change() }
        scrollView.contentView.postsBoundsChangedNotifications = true
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(textScrolled),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        show(scrollView)
        textView.frame = NSRect(origin: .zero, size: scrollView.contentSize)
        load(url, at: .top)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    // MARK: The picture

    /// Grows at each change of what the view shows: a new text or empty
    /// state, a scroll, a size, the look, the window, and each request of
    /// the text to draw again (an image, the colors of code, the selection,
    /// a find match). `DocumentContent.preview` draws a new picture only
    /// when it changed. A picture does not change it. The count is one for
    /// all views, so a stamp never matches a picture of another view of the
    /// same pane.
    private(set) var pictureStamp = MarkdownView.nextPictureStamp()
    private var isDrawingPicture = false
    private static var lastPictureStamp = 0

    private static func nextPictureStamp() -> Int {
        lastPictureStamp &+= 1
        return lastPictureStamp
    }

    private func pictureChanged() {
        if !isDrawingPicture { pictureStamp = Self.nextPictureStamp() }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        changeGeometry { super.setFrameSize(newSize) }
        if changed { pictureChanged() }
    }

    // MARK: The reading place

    /// The text at the top left of the visible text, as the user left it.
    /// It is the one record of where the user reads (UI reviews 1311 and
    /// 1347). Only the user and the view's own jumps change it: a scroll, a
    /// key, a drag that scrolls, find, a link, the outline, Back, a pinch,
    /// Reset Zoom and a new text (`readPlace`). After each change of the
    /// geometry the view puts it back (`keepPlace`): a size change of the
    /// view, a tile of the scroll view (the find bar, the insets), and each
    /// frame change of the text view.
    ///
    /// AppKit's own scrolls never change it: at each new width NSTextView
    /// keeps its own place only roughly (UI review 1347). The text view
    /// often gets its new width late, in the window's layout, and a layout
    /// of the text above the screen changes its height, so each frame change
    /// of the text view puts the place back, not only a size change of this
    /// view.
    private(set) var readingPlace: ReadingPlace?

    struct ReadingPlace: Equatable {
        /// The first character at the top edge of the visible text, below
        /// the find bar.
        var index: Int
        /// How far the top edge is below the top of the line of `index`, in
        /// points of the text. It is less than 0 above the first line.
        var offset: CGFloat
        /// The pan from the left edge of the text column, in points of the
        /// text.
        var side: CGFloat
    }

    /// While the user pinches, the zoom moves the text, also in a tile: the
    /// view puts back no place.
    private var isZooming = false
    private var isKeepingPlace = false
    /// How many changes of the geometry run now. A scroll in one is AppKit's.
    private var geometryDepth = 0

    /// Runs a change of the geometry, and puts the reading place back at the
    /// end of the outermost one.
    private func changeGeometry(_ change: () -> Void) {
        geometryDepth += 1
        textView.isChangingGeometry = true
        change()
        geometryDepth -= 1
        textView.isChangingGeometry = geometryDepth > 0
        if geometryDepth == 0 { keepPlace() }
    }

    /// A scroll of the clip view: the user's, or a jump of the view, unless
    /// AppKit makes it in a change of the geometry or the view puts its place
    /// back.
    private func clipScrolled() {
        if geometryDepth == 0 { readPlace() }
    }

    private var hasRoom: Bool { bounds.width >= 1 && bounds.height >= 1 }

    /// The top edge of the visible text in the text view: the top of the
    /// clip view, below the find bar and the other top insets.
    private var visibleTop: CGFloat {
        let clip = scrollView.contentView
        // The insets of the clip view are in points of its bounds, so a zoom
        // makes them smaller.
        return clip.bounds.minY + clip.contentInsets.top
    }

    /// Records what the user sees now as the reading place.
    private func readPlace() {
        guard !isKeepingPlace, hasRoom, shownView === scrollView, textView.textStorage?.length ?? 0 > 0 else { return }
        isKeepingPlace = true
        defer { isKeepingPlace = false }
        // The text on screen as the next draw shows it. The layout can make
        // AppKit scroll (`MarkdownTextView.scrollToVisible`), and the
        // user's scroll goes first.
        let clip = scrollView.contentView
        let origin = clip.bounds.origin
        textView.layOutScreen()
        if clip.bounds.origin != origin {
            clip.scroll(to: origin)
            scrollView.reflectScrolledClipView(clip)
        }
        let place = textView.place(atY: visibleTop)
        let side = scrollView.contentView.bounds.minX - textView.textContainerInset.width
        readingPlace = ReadingPlace(index: place.index, offset: place.offset, side: side)
    }

    /// Puts the text of the reading place at the top left of the visible
    /// text again. A view with no room shows nothing, so it waits for its
    /// next size.
    private func keepPlace() {
        guard !isKeepingPlace, !isZooming, hasRoom, shownView === scrollView, let place = readingPlace else { return }
        isKeepingPlace = true
        defer { isKeepingPlace = false }
        let clip = scrollView.contentView
        let top = textView.top(ofCharacterAt: place.index) + place.offset - clip.contentInsets.top
        textView.scroll(toY: top, side: textView.textContainerInset.width + place.side)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        pictureChanged()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // A view with no window gets no frames, so a glide ends at its
        // heading now.
        if window == nil { stepGlide(at: .greatestFiniteMagnitude) }
        pictureChanged()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        pictureChanged()
    }

    /// A bitmap of what the view shows, at its size and the scale of its
    /// window: the text or the empty state, and the lines of the outline.
    /// The outline's panel is not in it. AppKit lays out each of its rows
    /// (a button for each heading) again at each bitmap of the whole view,
    /// which was most of the time of a bitmap of a long document.
    func picture() -> NSBitmapImageRep? {
        guard let shownView, bounds.width > 0, bounds.height > 0,
              let rep = bitmapImageRepForCachingDisplay(in: bounds)
        else { return nil }
        isDrawingPicture = true
        defer { isDrawingPicture = false }
        // The incubator's window is never on screen, so it lays out nothing
        // by itself: an empty state that came after the read has no layout.
        shownView.layoutSubtreeIfNeeded()
        // The views of the images go in before the draw: a window that left
        // the view took them away, and a view that goes in during the draw
        // is not in the bitmap (UI review 1252).
        if shownView === scrollView { textView.placeMedia() }
        shownView.cacheDisplay(in: shownView.bounds, to: rep)
        if shownView === scrollView { drawVideoStills(in: rep) }
        let lines = outlineView.linesView
        if !outlineView.isHidden, lines.bounds.width > 0, lines.bounds.height > 0,
           let context = NSGraphicsContext(bitmapImageRep: rep)
        {
            let place = convert(lines.bounds, from: lines)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.cgContext.translateBy(x: place.minX, y: place.minY)
            lines.displayIgnoringOpacity(lines.bounds, in: context)
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// The frames of a video are not in a bitmap of its view: the bitmap
    /// has a black box there. Each video draws its still in that place, in
    /// the part of the text on screen (issue 1273).
    private func drawVideoStills(in rep: NSBitmapImageRep) {
        let videos = textView.shownVideos
        guard !videos.isEmpty, let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return }
        // The bitmap has the points of the view, with y up, as the view. The
        // text shows between the insets of the clip view: the find bar is its
        // top inset (`placeOutline`).
        let screen = textScreen
        for video in videos {
            // A video that plays keeps the still that it has: a new still at
            // each sample would be a new picture of the whole document for
            // each frame. Its stop makes a new still.
            if video.video.still == nil || !video.video.isPlaying { video.video.makeStill() }
            context.saveGState()
            context.clip(to: shownPart(of: video, in: screen))
            video.drawStill(in: context, at: convert(video.bounds, from: video))
            context.restoreGState()
        }
    }

    /// The part of `screen` where a video can show: a wide table clips its own.
    private func shownPart(of video: NSView, in screen: CGRect) -> CGRect {
        guard let table = video.enclosingScrollView as? MarkdownTableScroller else { return screen }
        return screen.intersection(convert(table.contentView.bounds, from: table.contentView))
    }

    /// The part of the view where the text shows, between the insets of the
    /// clip view.
    private var textScreen: CGRect {
        // The insets are in points of the clip view's bounds, which a zoom
        // scales.
        let clip = scrollView.contentView
        var visible = clip.bounds
        visible.origin.y += clip.contentInsets.top
        visible.size.height -= clip.contentInsets.top + clip.contentInsets.bottom
        return convert(visible, from: clip)
    }

    /// The videos that a card plays over their stills, with their places in
    /// the picture (`picture`), for issue 1309
    /// (`MarkdownVideoPlayer.playsInCard`). Only a video on the screen of a
    /// shown pane plays (`MarkdownTextView.placeMedia`); each other video is
    /// its still in the picture.
    func previewVideos() -> [PanePreviewVideo] {
        guard shownView === scrollView, bounds.width > 0, bounds.height > 0 else { return [] }
        let screen = textScreen
        func part(_ rect: CGRect) -> CGRect {
            CGRect(
                x: (rect.minX - bounds.minX) / bounds.width,
                y: (bounds.maxY - rect.maxY) / bounds.height,
                width: rect.width / bounds.width,
                height: rect.height / bounds.height
            )
        }
        return textView.shownVideos.compactMap { view in
            let box = convert(view.bounds, from: view)
            let shown = shownPart(of: view, in: screen)
            guard view.video.playsInCard, !view.isHidden, box.intersects(shown) else { return nil }
            return PanePreviewVideo(
                video: view.video,
                frame: part(box),
                clip: part(shown),
                cornerRadius: MarkdownPlayerView.cornerRadius / bounds.width
            )
        }
    }

    /// A new still of each video, also of a video that plays: once, when a
    /// preview starts (`DocumentContent.rendersForPreview`).
    func takeVideoStills() {
        for video in textView.shownVideos {
            video.video.makeStill()
        }
    }

    // MARK: Focus and keys

    /// Gives the keys to the document.
    func focus() {
        window?.makeFirstResponder(scrollView.superview == nil ? self : textView)
    }

    private var hasFocus: Bool {
        (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
    }

    /// In the find field, ⌘← and ⌘→ move the insertion point.
    private func inFindField(_ key: Key) -> Bool {
        guard key == .back || key == .forward else { return false }
        return window?.firstResponder !== textView
    }

    /// An empty state has no text to take the keys.
    override var acceptsFirstResponder: Bool { scrollView.superview == nil }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus() }
        return took
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, hasFocus, let key = Key(event), !inFindField(key), perform(key) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with: event) }
    }

    /// A click on an empty state gives it the keys.
    override func mouseDown(with event: NSEvent) {
        guard scrollView.superview == nil else { return super.mouseDown(with: event) }
        focus()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        scrollView.superview == nil ? contextMenu?(self) : super.menu(for: event)
    }

    /// Escape closes the find bar. With none, the host decides.
    override func cancelOperation(_: Any?) {
        if scrollView.isFindBarVisible {
            _ = find(.hideFindInterface)
            focus()
        } else {
            onEscape()
        }
    }

    /// Puts the text or an empty state in the view. The keys stay in it.
    private func show(_ view: NSView) {
        guard view.superview !== self else { return }
        pictureChanged()
        // An empty state has no place, and a new text reads its own.
        readingPlace = nil
        let hadFocus = hasFocus
        shownView?.removeFromSuperview()
        shownView = view
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: .below, relativeTo: outlineView)
        updateFindBarHeight()
        if hadFocus { focus() }
        placeOutline()
    }

    /// Tells the host the height of the find bar when it changes. An empty
    /// state takes the bar off the screen with the text, so the height is 0.
    private func updateFindBarHeight() {
        pictureChanged()
        let bar = scrollView.superview != nil && scrollView.isFindBarVisible ? scrollView.findBarView : nil
        let height = bar?.frame.height ?? 0
        guard height != findBarHeight else { return }
        findBarHeight = height
        onFindBarHeight(height)
    }

    // MARK: Documents

    private func load(_ url: URL, at position: Position, openSections: [String: Bool] = [:]) {
        self.url = url
        content = nil
        navigation = nil
        target = (position, openSections)
        spinner?.cancel()
        isReadingRemote = false
        if let file = RemoteFile(url) {
            watcher = nil
            follow(host: file.destination)
        } else {
            watcher = MarkdownFileWatcher(url: url) { [weak self] in self?.reload() }
            remote = nil
        }
        read()
    }

    /// Reads the file again and keeps the place. A change during the first
    /// read starts that read again, for the same place.
    func reload() {
        if remote != nil {
            navigation = nil
            read()
            if hasText { askHost() }
            return
        }
        if content != nil { target = (nil, [:]) }
        read()
    }

    /// Reads and parses the file, not on the main thread, then shows it.
    private func read() {
        reading?.cancel()
        if let remote, let file = RemoteFile(navigation?.visit.url ?? url) { return read(file, remote.host, remote.files) }
        let url = url
        let shown = content
        reading = Task { [weak self] in
            let (content, outline) = await Task.detached(priority: .userInitiated) {
                let content = MarkdownFile.read(url)
                guard content != shown, case let .text(text) = content else { return (content, MarkdownOutline?.none) }
                return (content, MarkdownOutline(MarkdownParser.parse(text)))
            }.value
            guard !Task.isCancelled, let self, content != shown else { return }
            // The text of a file that is gone stays: an editor can remove the
            // file for a moment.
            if content == .unreadable, shown != nil { return }
            self.content = content
            show(content, outline: outline)
        }
    }

    // MARK: A file on a host

    /// Reads the file over the host's link that is up. It never connects by
    /// itself: only an action of the user can ask for a login (`askHost`).
    private func read(_ file: RemoteFile, _ host: RemoteHost, _ files: RemoteFileReader) {
        isReadingRemote = false
        readsWhenConnected = false
        switch host.fileAccess {
        case .notConnected: return showRemote(.notConnected, outline: nil)
        case .needsServer: return showRemote(.needsServer, outline: nil)
        case .connecting:
            readsWhenConnected = true
            return showSpinner()
        case .ready: break
        }
        showSpinner()
        isReadingRemote = true
        hostChangedInRead = false
        reading = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                let content = await MarkdownFile.read(file.path, from: files)
                guard case let .text(text) = content else { return (content, MarkdownOutline?.none) }
                return (content, MarkdownOutline(MarkdownParser.parse(text)))
            }
            // The end of this read must also end its requests: the next
            // file waits for them.
            let (content, outline) = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
            guard !Task.isCancelled, let self else { return }
            isReadingRemote = false
            // The old link ended, and the host has a new one or connects.
            if content == .notConnected, hostChangedInRead { return read(file, host, files) }
            showRemote(content, outline: outline)
        }
    }

    /// Shows the answer of the host. With no answer, the file on screen
    /// stays, and the read runs again when the host connects.
    private func showRemote(_ content: MarkdownFileContent, outline: MarkdownOutline?) {
        spinner?.cancel()
        if content == .notConnected || content == .needsServer, hasText || navigation != nil {
            readsWhenConnected = true
            // A spinner can be in the place of an empty state.
            if showsSpinner, let shown = self.content { show(shown, outline: nil) }
            return
        }
        let navigation = navigation
        if let navigation {
            leave(by: navigation.step)
            self.navigation = nil
            url = navigation.visit.url
            target = (navigation.visit.position, navigation.visit.openSections)
        } else if hasText {
            // An empty state can come between two texts of the file, so the
            // place is kept here.
            let visit = visit
            target = (visit.position, visit.openSections)
        }
        // Images and videos of the text before are not used again: Reload
        // reads them from the host.
        builder = nil
        self.content = content
        show(content, outline: outline)
        if navigation != nil { onNavigate() }
    }

    private var hasText: Bool {
        if case .text = content { true } else { false }
    }

    /// The user asked for a file (Reload, a link, Back, Forward), so a lost
    /// host connects now, as for a key in a lost terminal pane. The login
    /// can ask. The pill of the pane shows the try.
    private func askHost() {
        guard let host = remote?.host else { return }
        if case .ready = host.fileAccess { return host.checkQuietLink(prompts: true) }
        Task { await host.connectForFiles() }
    }

    /// Shows a spinner after a time, unless a text is on screen.
    private func showSpinner() {
        spinner?.cancel()
        if hasText { return }
        spinner = Task { [weak self] in
            try? await Task.sleep(for: Self.spinnerDelay)
            guard !Task.isCancelled, let self else { return }
            let view = NSHostingView(rootView: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity))
            view.sizingOptions = []
            spinnerView = view
            show(view)
        }
    }

    /// Whether the spinner is on screen.
    var showsSpinner: Bool { spinnerView?.superview === self }

    private func follow(host destination: String) {
        guard remote?.host.destination != destination else { return }
        let host = hosts.host(destination)
        let files = RemoteFileReader { [weak host] in
            guard case let .ready(link) = host?.fileAccess else { return nil }
            return link
        }
        remote = (host, files)
        observe(host)
    }

    private func observe(_ host: RemoteHost) {
        withObservationTracking {
            _ = host.fileAccess
            _ = host.isQuiet
        } onChange: { [weak self, weak host] in
            Task { @MainActor in
                guard let self, let host, self.remote?.host === host else { return }
                self.observe(host)
                self.hostDidChange()
            }
        }
    }

    /// A file that waits for the host is read when the host connects. A text
    /// on screen stays, and only its images that wait are read.
    private func hostDidChange() {
        // A quiet link stays. A read that waits on it asks the host, so
        // that the pill shows it.
        if let host = remote?.host, host.isQuiet, case .ready = host.fileAccess {
            if isReadingRemote { host.checkQuietLink(prompts: false) }
            return
        }
        if isReadingRemote {
            hostChangedInRead = true
            return
        }
        if readsWhenConnected { return read() }
        switch content {
        case nil,
             .notConnected,
             .needsServer: read()
        case .text: textView.needsDisplay = true
        default: break
        }
    }

    /// The Connect button of an empty state.
    func connect() {
        guard let host = remote?.host else { return }
        Task { [weak self] in
            await host.connectForFiles()
            guard let self, remote?.host === host, !isReadingRemote, !hasText else { return }
            read()
        }
    }

    deinit {
        reading?.cancel()
        spinner?.cancel()
    }

    /// Waits for the read of the file that runs now.
    func waitForLoad() async {
        await reading?.value
    }

    private func show(_ content: MarkdownFileContent, outline: MarkdownOutline?) {
        self.outline = outline
        canEdit = content != .unreadable
        if outlineView.headings != outline?.headings ?? [] { pickedHeading = nil }
        outlineView.headings = outline?.headings ?? []
        // The width that the outline needs changes with its names.
        placeOutline()
        guard let outline else {
            logger.info("cannot show the file: \(String(describing: content), privacy: .public)")
            builder = nil
            let view = NSHostingView(rootView: MarkdownProblemView(
                content: content,
                url: url,
                openInEditor: { [weak self] in self?.edit() },
                connect: { [weak self] in self?.connect() },
                reload: { [weak self] in self?.reload() }
            ))
            view.sizingOptions = []
            show(view)
            return
        }
        show(scrollView)
        build(outline, openSections: target.position == nil ? builder?.openSections ?? [:] : target.openSections, at: target.position)
    }

    /// Makes the text. With no position, the text on screen stays on screen.
    private func build(_ outline: MarkdownOutline, openSections: [String: Bool], at position: Position?) {
        endGlide()
        // The reading place is below the find bar, and the scroll puts its height
        // at the top of the clip view.
        let insetTop = scrollView.contentView.contentInsets.top
        let place = readingPlace.map { (index: $0.index, offset: $0.offset - insetTop, side: Optional($0.side)) }
            ?? (index: textView.firstVisible.index, offset: textView.firstVisible.offset, side: nil)
        // The place of the old text has no meaning in the new one.
        readingPlace = nil
        let old = textView.string
        let tableScrolls: [String: CGFloat] = switch position {
        case nil: textView.tableScrolls
        case let .character(_, _, _, tables): tables
        case .anchor: [:]
        }
        let oldBlocks = codeBlocks
        // A new text of the same file keeps its images and videos.
        let cells = textView.string.isEmpty || builder == nil ? [] : textView.mediaCells
        let builder = MarkdownBuilder(outline: outline, document: url, scale: scale, openSections: openSections, reusing: cells)
        builder.files = remote?.files
        self.builder = builder
        textView.scale = scale
        let text = builder.build()
        // Over an old text, AppKit moves all its attributes for each new one,
        // which takes minutes at 5 MB.
        textView.textStorage?.setAttributedString(NSAttributedString())
        textView.textStorage?.setAttributedString(text)
        textView.measureTables()
        textView.tableScrolls = tableScrolls
        colorCode(known: oldBlocks)
        // The pan is from the column, whose edge a new text size moves.
        let inset = textView.textContainerInset.width
        // As `scroll(toCharacter:offset:)`: the first character with no offset
        // is the top of the text, above its first line.
        let readOffset = { (index: Int, offset: CGFloat) in
            (index == 0 && offset <= 0 ? -self.textView.textContainerOrigin.y : offset) + insetTop
        }
        var target: ReadingPlace?
        switch position {
        case nil:
            let index = Self.index(place.index, from: old, to: textView.string)
            textView.scroll(toCharacter: index, offset: place.offset, side: place.side.map { inset + $0 })
            let side = place.side ?? scrollView.contentView.bounds.minX - inset
            target = ReadingPlace(index: index, offset: readOffset(index, place.offset), side: side)
        case let .character(index, offset, side, _):
            textView.scroll(toCharacter: index, offset: offset, side: side.map { inset + $0 } ?? textView.columnEdge)
            target = ReadingPlace(index: index, offset: readOffset(index, offset), side: side ?? textView.columnEdge - inset)
        case let .anchor(name): scroll(toAnchor: name)
        }
        // A new text leaves the insertion point at its end, and AppKit
        // scrolls to that point on its own.
        textView.setSelectedRange(NSRange(location: textView.firstVisible.index, length: 0))
        readPlace()
        // A view with no room reads no place, and its next size puts back
        // the place of the new text.
        if readingPlace == nil { readingPlace = target }
        findHeadings()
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
        let oldBlocks = codeBlocks
        // The reading place after the section moves with its text.
        if var place = readingPlace, place.index >= range.location {
            place.index = place.index >= NSMaxRange(range) ? place.index + text.length - range.length : range.location
            readingPlace = place
        }
        storage.replaceCharacters(in: range, with: text)
        textView.measureTables()
        colorCode(known: oldBlocks)
        findHeadings()
    }

    private func range(ofSection key: String) -> NSRange? {
        guard let storage = textView.textStorage else { return nil }
        var found: NSRange?
        storage.enumerateAttribute(.markdownSections, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if (value as? MarkdownNames)?.names.contains(key) == true {
                found = found.map { NSUnionRange($0, range) } ?? range
            } else if found != nil {
                stop.pointee = true
            }
        }
        return found
    }

    /// `animated`: a click of the user glides (`glide(to:heading:)`). A file
    /// that opens at a heading jumps.
    private func scroll(toAnchor name: String, animated: Bool = false, heading: Int? = nil) {
        for key in outline?.sectionsOfAnchor[name] ?? [] where !name.isEmpty && builder?.isOpen(key) == false {
            setSection(key, open: true)
        }
        guard let index = name.isEmpty ? 0 : index(ofAnchor: name) else { return }
        if animated, !reduceMotion(), window != nil, shownView === scrollView {
            glide(to: index, heading: heading)
        } else {
            endGlide()
            scrollToTop(index)
        }
    }

    /// The height that puts a line at the top of the visible text, under the
    /// find bar.
    private func topY(ofCharacterAt index: Int) -> CGFloat {
        let top = index == 0 ? 0 : max(0, textView.top(ofCharacterAt: index) - 12)
        return top - scrollView.contentView.contentInsets.top
    }

    /// Puts a line at the top of the visible text, under the find bar, and at
    /// the left edge of the text column, also in a zoomed document.
    private func scrollToTop(_ index: Int) {
        textView.scroll(toY: topY(ofCharacterAt: index), side: textView.columnEdge)
    }

    // MARK: The glide to a heading

    /// A scroll to a heading that the user asked for (issue 1611): a click on
    /// the outline or a link to a heading. It takes `glideDuration` for a
    /// near and a far heading, with an ease in and out.
    private struct Glide {
        let index: Int
        /// The heading of the outline that the glide goes to, marked while
        /// it moves.
        let heading: Int?
        let fromY: CGFloat
        let fromSide: CGFloat
        /// The time of the first frame. Until the display link gives it,
        /// the time when the glide was asked for.
        var start: CFTimeInterval
        var hasFrame = false
        let link: CADisplayLink
    }

    static let glideDuration: CFTimeInterval = 0.3

    var isGliding: Bool { glide != nil }

    /// Starts a glide from the place on screen. A glide that moves now ends
    /// there, so a second click goes on from where the first one is.
    private func glide(to index: Int, heading: Int?) {
        endGlide()
        // The first read of the place lays out the text above the heading,
        // which can take long in a large file. It comes before the start,
        // so it takes no time of the glide.
        _ = textView.reachableY(topY(ofCharacterAt: index))
        let clip = scrollView.contentView
        let link = displayLink(target: self, selector: #selector(glideFrame(_:)))
        link.add(to: .main, forMode: .common)
        glide = Glide(
            index: index, heading: heading, fromY: clip.bounds.minY, fromSide: clip.bounds.minX,
            start: CACurrentMediaTime(), link: link
        )
        if let heading { outlineView.current = heading }
    }

    @objc
    private func glideFrame(_ link: CADisplayLink) {
        glideFrame(at: link.targetTimestamp)
    }

    /// A frame of the display link. The clock starts at the first frame, so
    /// a busy start (the layout of a file that just opened) takes no part of
    /// the glide.
    func glideFrame(at time: CFTimeInterval) {
        if glide?.hasFrame == false {
            glide?.start = time
            glide?.hasFrame = true
        }
        stepGlide(at: time)
    }

    /// Moves the glide to its place at `time`. The place of the heading is
    /// read again at each step, so text that gets its layout during the
    /// glide does not move the end.
    func stepGlide(at time: CFTimeInterval) {
        guard let glide else { return }
        let progress = min(max((time - glide.start) / Self.glideDuration, 0), 1)
        let eased = progress < 0.5 ? 4 * pow(progress, 3) : 1 - pow(-2 * progress + 2, 3) / 2
        // The clip view cannot scroll a heading near the end of the file to
        // the top. The glide eases to the place where it can.
        let target = textView.reachableY(topY(ofCharacterAt: glide.index))
        let side = textView.columnEdge
        isGlideStep = true
        textView.scroll(
            toY: glide.fromY + (target - glide.fromY) * eased,
            side: glide.fromSide + (side - glide.fromSide) * eased
        )
        isGlideStep = false
        guard progress >= 1 else { return }
        endGlide()
        if let heading = glide.heading { markPicked(heading) }
        readPlace()
    }

    /// Ends the glide where it is.
    private func endGlide() {
        glide?.link.invalidate()
        glide = nil
    }

    private func markPicked(_ index: Int) {
        guard headingPlaces.indices.contains(index), headingPlaces[index] != nil else { return }
        pickedHeading = (index, scrollView.contentView.bounds.minY)
        outlineView.current = index
    }

    private func index(ofAnchor name: String) -> Int? {
        guard let storage = textView.textStorage else { return nil }
        var found: Int?
        storage.enumerateAttribute(.markdownAnchors, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            guard (value as? MarkdownNames)?.names.contains(name) == true else { return }
            found = range.location
            stop.pointee = true
        }
        return found
    }

    // MARK: Outline

    /// How far under the top of the visible text a heading starts the
    /// section on screen.
    static let currentSectionDepth: CGFloat = 48

    /// Finds the place of each heading in a new text.
    private func findHeadings() {
        guard let storage = textView.textStorage, let outline else { return headingPlaces = [] }
        var places: [String: Int] = [:]
        storage.enumerateAttribute(.markdownAnchors, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            for name in (value as? MarkdownNames)?.names ?? [] where places[name] == nil {
                places[name] = range.location
            }
        }
        headingPlaces = outline.headings.map { places[$0.anchor] }
        textScrolled()
    }

    /// Marks the heading of the section on screen, and sets the cursor for
    /// the text that is now under the pointer.
    @objc
    private func textScrolled() {
        guard !textView.isMovingFindMarks else { return }
        pictureChanged()
        clipScrolled()
        // A zoom changes the bounds of the clip view, with no tile.
        placeOutline()
        textView.updatePointer()
        // A wheel, a key, find or a pinch ends a glide. A change of the
        // geometry does not: the glide reads the heading again.
        if glide != nil, !isGlideStep, geometryDepth == 0, !isKeepingPlace { endGlide() }
        if let heading = glide?.heading { return outlineView.current = heading }
        guard !headingPlaces.isEmpty else { return outlineView.current = nil }
        // The bounds of the clip view start above the text by the top
        // inset (the find bar).
        let clip = scrollView.contentView
        if let picked = pickedHeading {
            if abs(clip.bounds.minY - picked.top) < 1, headingPlaces.indices.contains(picked.index),
               headingPlaces[picked.index] != nil
            {
                return outlineView.current = picked.index
            }
            pickedHeading = nil
        }
        // The depth is on screen, so it is shorter in the text at a zoom.
        let index = textView.character(atY: clip.bounds.minY + clip.contentInsets.top + Self.currentSectionDepth / zoom)
        outlineView.current = MarkdownOutline.current(at: index, places: headingPlaces)
    }

    /// The outline is at the top left of the text, under the find bar. The
    /// find bar is a top inset of the clip view, which the scroll view sets
    /// when it tiles, with no notification. A zoomed document has no outline
    /// (Ethan, UI review of PR 1287): the zoomed words go under the lines. A
    /// hidden outline takes no pointer and is not in the picture.
    private func placeOutline() {
        let clip = scrollView.contentView
        guard shownView === scrollView, !isZoomed, clip.frame.width >= outlineMinimumWidth else {
            return outlineView.area = .zero
        }
        var area = convert(clip.frame, from: scrollView)
        area.size.height -= clip.contentInsets.top + clip.contentInsets.bottom
        if !isFlipped { area.origin.y += clip.contentInsets.bottom }
        outlineView.area = area.insetBy(dx: Self.outlineInset.width, dy: Self.outlineInset.height)
    }

    private static let outlineInset = NSSize(width: 8, height: 12)

    /// About 45 characters of body text at the text size 1: the shortest
    /// line that reads well.
    static let readableTextWidth: CGFloat = 280

    /// A pane narrower than this has no outline: the text beside the open
    /// panel keeps `readableTextWidth`, at the text size of the view.
    var outlineMinimumWidth: CGFloat {
        Self.outlineInset.width + outlineView.panelWidth + Self.readableTextWidth * textView.scale + MarkdownTextView.margin
    }

    /// A click on a name of the outline. A closed section around the heading
    /// opens first. The heading stays marked until the text scrolls.
    func goToHeading(_ index: Int) {
        guard let headings = outline?.headings, headings.indices.contains(index) else { return }
        scroll(toAnchor: headings[index].anchor, animated: true, heading: index)
        if !isGliding { markPicked(index) }
        focus()
    }

    // MARK: The zoom

    /// The zoom of the picture, as a pinch zooms a terminal pane (issue
    /// 1090, design/012): from 1x to `maxZoom`, about the pointer. It is the
    /// magnification of the scroll view, so AppKit draws it, scrolls the
    /// zoomed text in both directions and maps each mouse point. The text
    /// keeps its layout: the text view keeps its frame, and only the bounds
    /// of the clip view change. The outline and the find bar are not in the
    /// clip view, so they keep their size. The text size (⌘= and ⌘-) lays
    /// the text out again, under the zoom. The zoom is not persisted.
    var zoom: CGFloat { scrollView.magnification }

    var isZoomed: Bool { zoom > 1 }

    /// The largest zoom, the largest of a terminal pane.
    static let maxZoom = PaneZoom.maxScale

    /// The document shows its text, so a pinch can zoom it. A spinner and an
    /// empty state have no zoom.
    var canZoom: Bool { shownView === scrollView }

    /// Scale the zoom by `magnification` (as `NSEvent.magnification`: 0.1
    /// is 10% larger) about `point`, in points from the top left of the
    /// view. The text under the point stays there. A trackpad pinch goes to
    /// the scroll view itself; `pane pinch` comes here.
    func pinch(by magnification: CGFloat, at point: CGPoint) {
        guard canZoom, magnification.isFinite else { return }
        let next = min(max(zoom * (1 + magnification), 1), Self.maxZoom)
        let inView = NSPoint(x: point.x, y: isFlipped ? point.y : bounds.height - point.y)
        zoomByUser { scrollView.setMagnification(next, centeredAt: textView.convert(inView, from: self)) }
    }

    /// Back to 1x: the Reset Zoom command.
    func resetZoom() {
        zoomByUser { scrollView.magnification = 1 }
    }

    /// A zoom of the user moves the text, also where AppKit changes it in a
    /// tile: the view puts back no place in it, and reads the new one after.
    private func zoomByUser(_ change: () -> Void) {
        let wasZooming = isZooming
        isZooming = true
        change()
        isZooming = wasZooming
        readPlace()
    }

    /// Where the text draws in the clip view: a point `p` of the text view
    /// draws at `zoom * p + zoomOffset`, in points from the top left of the
    /// clip view. It has the scroll of the text.
    var zoomOffset: CGPoint {
        let origin = scrollView.contentView.bounds.origin
        return CGPoint(x: -origin.x * zoom, y: -origin.y * zoom)
    }

    /// A pinch over the outline's lines comes here, past the scroll view.
    override func magnify(with event: NSEvent) {
        guard shownView === scrollView else { return super.magnify(with: event) }
        scrollView.magnify(with: event)
    }

    /// The pane takes the focus at the start of a pinch, as a terminal pane
    /// does, so that Reset Zoom acts on it.
    private func pinchBegan(_ event: NSEvent) {
        guard event.phase.contains(.began) || event.phase.isEmpty, window?.firstResponder !== textView else { return }
        // The text view tells `onFocus` when it takes the focus.
        window?.makeFirstResponder(textView)
    }

    // MARK: Code color

    private var codeBlocks: [MarkdownCodeBlock] {
        guard let storage = textView.textStorage else { return [] }
        var blocks: [MarkdownCodeBlock] = []
        storage.enumerateAttribute(.markdownCode, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let block = value as? MarkdownCodeBlock { blocks.append(block) }
        }
        return blocks
    }

    /// Finds the tokens of the new code blocks in the order of the text, not
    /// on the main thread, so the text does not wait for them. A block that the
    /// text before also had gets its tokens at once, so it does not flash at
    /// each reload.
    private func colorCode(known: [MarkdownCodeBlock]) {
        coloring?.cancel()
        let pairs = known.compactMap { block in block.tokens.map { (block.code, $0) } }
        var found = Dictionary(pairs, uniquingKeysWith: { first, _ in first })
        let new = codeBlocks.filter { block in
            if block.tokens == nil { block.tokens = found[block.code] }
            return block.tokens == nil
        }
        guard !new.isEmpty else { return }
        let highlighter = highlighter
        coloring = Task { [weak self] in
            for block in new {
                var isSlow = false
                if found[block.code] == nil {
                    (found[block.code], isSlow) = await highlighter.timedTokens(in: block.code)
                }
                // The tokens are right for the block also when it is no longer
                // on screen, or when a new task runs.
                block.tokens = found[block.code]
                // The colors need no new layout (`MarkdownLayoutManager`).
                self?.textView.needsDisplay = true
                if isSlow {
                    logger.info("a code block took too long to color, language \(block.code.language, privacy: .public)")
                    for block in new where block.tokens == nil {
                        block.tokens = []
                    }
                    return
                }
                if Task.isCancelled || self == nil { return }
            }
        }
    }

    /// Waits for the colors that a task finds now.
    func waitForColor() async {
        await coloring?.value
    }

    // MARK: Actions

    func follow(_ link: MarkdownLink) {
        switch link {
        case let .section(key):
            setSection(key, open: builder?.isOpen(key) == false)
        case let .anchor(name):
            scroll(toAnchor: name, animated: true)
        case let .web(url):
            NSWorkspace.shared.open(url)
        case let .document(url, anchor):
            // A file on a host has no check: its empty state says that it
            // is not there.
            guard !url.isFileURL || FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
                return NSSound.beep()
            }
            go(to: Visit(url: url, position: anchor.map(Position.anchor) ?? .top, openSections: [:]), by: .link)
        case let .file(url):
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return NSSound.beep() }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .none:
            NSSound.beep()
        }
    }

    /// Shows another file because the host says so (another window followed
    /// a link in the same pane). Back comes to the file on screen now.
    /// The file on screen again ends the wait for another one.
    func open(_ url: URL) {
        guard url != self.url else {
            if navigation?.isFromModel == true {
                navigation = nil
                read()
            }
            return
        }
        guard url != navigation?.visit.url else { return }
        if keepsScreen(for: url) {
            navigation = Navigation(visit: Visit(url: url, position: .top, openSections: [:]), step: .link, isFromModel: true)
            read()
        } else {
            leave(by: .link)
            load(url, at: .top)
        }
    }

    /// The text that the user selected, if any.
    var hasSelection: Bool {
        textView.selectedRanges.contains { $0.rangeValue.length > 0 }
    }

    var canGoBack: Bool { !back.isEmpty }
    var canGoForward: Bool { !forward.isEmpty }

    func goBack() {
        guard let last = back.last else { return }
        go(to: last, by: .back)
    }

    func goForward() {
        guard let next = forward.last else { return }
        go(to: next, by: .forward)
    }

    private func go(to visit: Visit, by step: Navigation.Step) {
        if keepsScreen(for: visit.url) {
            navigation = Navigation(visit: visit, step: step, isFromModel: false)
            read()
            askHost()
        } else {
            leave(by: step)
            load(visit.url, at: visit.position, openSections: visit.openSections)
            onNavigate()
        }
    }

    /// Whether the file on screen stays until the host gives `url`. Before
    /// the end of the first read there is nothing to keep.
    private func keepsScreen(for url: URL) -> Bool {
        guard content != nil, let host = remote?.host else { return false }
        return RemoteFile(url)?.destination == host.destination
    }

    /// Puts the file on screen in the history, for a step to another one.
    private func leave(by step: Navigation.Step) {
        let visit = visit
        switch step {
        case .link:
            back.append(visit)
            forward = []
        case .back:
            back.removeLast()
            forward.append(visit)
        case .forward:
            forward.removeLast()
            back.append(visit)
        }
    }

    /// The document on screen, as a place to come back to. While its first
    /// read runs, that is the place that the read goes to.
    private var visit: Visit {
        guard content != nil else {
            return Visit(url: url, position: target.position ?? .top, openSections: target.openSections)
        }
        let clip = scrollView.contentView
        let inset = textView.textContainerInset.width
        let place = readingPlace.map { (index: $0.index, offset: $0.offset - clip.contentInsets.top, side: $0.side) }
            ?? (index: textView.firstVisible.index, offset: textView.firstVisible.offset, side: clip.bounds.minX - inset)
        return Visit(
            url: url,
            position: .character(place.index, offset: place.offset, side: place.side, tables: textView.tableScrolls),
            openSections: builder?.openSections ?? [:]
        )
    }

    /// Open in Editor for the file that the view shows: ⌘E, the Edit pill,
    /// the context menu and the button of an empty state (issue 1039).
    func edit() {
        guard canEdit else { return }
        openInEditor(url)
    }

    /// Answers a key of the document. False hands the key on.
    func perform(_ key: Key) -> Bool {
        switch key {
        case .openInEditor: edit()
        case .zoomIn: setScale(Self.scales.first { $0 > scale } ?? scale)
        case .zoomOut: setScale(Self.scales.last { $0 < scale } ?? scale)
        case .actualSize: setScale(1)
        case .find: return find(.showFindInterface)
        case .findNext: return find(.nextMatch)
        case .findPrevious: return find(.previousMatch)
        case .back:
            guard canGoBack else { return false }
            goBack()
        case .forward:
            guard canGoForward else { return false }
            goForward()
        }
        return true
    }

    private func find(_ action: NSTextFinder.Action) -> Bool {
        guard outline != nil else { return false }
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        textView.byUser { textView.performTextFinderAction(sender) }
        return true
    }

    private func setScale(_ scale: CGFloat) {
        guard scale != self.scale else { return }
        self.scale = scale
        if let outline { build(outline, openSections: builder?.openSections ?? [:], at: nil) }
    }
}

/// The scroll view of the document. It tells when its find bar changes, which
/// AppKit does not: the text finder sets these members of the
/// `NSTextFinderBarContainer`. It also tells when it tiles, because the find
/// bar changes only the insets of the clip view. A tile and a size change are
/// changes of the geometry (`MarkdownTextView.onGeometryChange`).
private final class MarkdownScrollView: NSScrollView {
    var onFindBarChange: () -> Void = {}
    var onTile: () -> Void = {}
    var onMagnify: (NSEvent) -> Void = { _ in }
    var onGeometryChange: (() -> Void) -> Void = { $0() }
    var onZoom: (() -> Void) -> Void = { $0() }

    override func setFrameSize(_ newSize: NSSize) {
        onGeometryChange { super.setFrameSize(newSize) }
    }

    override func magnify(with event: NSEvent) {
        onMagnify(event)
        onZoom { super.magnify(with: event) }
    }

    override var isFindBarVisible: Bool {
        didSet { onFindBarChange() }
    }

    override func findBarViewDidChangeHeight() {
        super.findBarViewDidChangeHeight()
        onFindBarChange()
    }

    override func tile() {
        onGeometryChange { super.tile() }
        onTile()
    }
}

extension MarkdownView: NSTextViewDelegate {
    func textView(_: NSTextView, clickedOnLink link: Any, at _: Int) -> Bool {
        let link = (link as? URL)?.absoluteString ?? link as? String ?? ""
        follow(MarkdownLink(link, from: url))
        return true
    }

    func textView(_: NSTextView, menu: NSMenu, for _: NSEvent, at _: Int) -> NSMenu? {
        contextMenu?(self) ?? menu
    }

    /// The link of a section is not an address, so it has no tooltip.
    func textView(_ textView: NSTextView, willDisplayToolTip tooltip: String, forCharacterAt _: Int) -> String? {
        tooltip.hasPrefix(MarkdownBuilder.sectionScheme) ? nil : tooltip
    }
}

/// The view when there is no text to show.
struct MarkdownProblemView: View {
    let content: MarkdownFileContent
    let url: URL
    let openInEditor: () -> Void
    let connect: () -> Void
    let reload: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: needsHost ? "network.slash" : "doc.text")
        } description: {
            if content == .needsServer {
                Text("Macterm needs its server on the host to show this file.")
            }
            Text(verbatim: detail)
        } actions: {
            if needsHost {
                Button("Connect", action: connect)
            } else if content != .unreadable {
                Button("Open in Editor", action: openInEditor)
            } else if RemoteFile(url) != nil {
                // A file on a host does not reload by itself.
                Button("Reload", action: reload)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var needsHost: Bool {
        content == .notConnected || content == .needsServer
    }

    private var title: String {
        switch content {
        case .notConnected,
             .needsServer: String(localized: "Not Connected", comment: "Title of a Markdown pane whose file is on an ssh host")
        case .tooLarge: String(localized: "This File Is Too Large")
        case .notText: String(localized: "This File Is Not Text")
        case .unreadable,
             .text: String(localized: "This File Cannot Be Opened")
        }
    }

    private var detail: String {
        switch content {
        case .tooLarge: String(localized: "Macterm shows Markdown files of 5 MB or less.")
        case .notText: String(localized: "Macterm shows Markdown files in UTF-8 only.")
        default: RemoteFile(url)?.displayPath ?? (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
        }
    }
}
