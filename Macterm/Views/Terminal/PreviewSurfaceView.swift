import AppKit
import GhosttyKit
import SwiftUI

/// A small real libghostty surface that shows fixed text: the previews of
/// Settings → Animations and of Settings → Appearance → Cursor. The renderer
/// draws the cursor, and the animations through fork keys, so only a real
/// surface shows their real look.
///
/// The surface is manual (`manual_io`): no pty, no shell, no session. Macterm
/// feeds the text with `ghostty_surface_feed`. A write of the surface (a
/// terminal reply) goes nowhere. Its userdata is nil, so each action of
/// `GhosttyCallbacks` that needs a view returns early, except the scrollbar
/// action (see below). It is not a
/// `GhosttyTerminalNSView`, so no tab, window, quit prompt or pane list counts
/// it. `GhosttyApp` gives it each config reload (`liveSurfaces`). A toggle
/// therefore applies to it at once. It takes the user's whole config, cursor
/// style and blink included.
///
/// The surface starts when the preview first shows in its window, so a pane
/// of Settings opens with no wait for a preview that is further down. It
/// lives while the view is in a window, and sleeps while the preview is
/// scrolled out of view.
///
/// The scroll preview sits in a pane's own `SurfaceScrollView`, so it has the
/// pane's overlay scrollbar. `GhosttyCallbacks` sends it the scrollbar action
/// through `view(for:)`, because its userdata is nil.
final class PreviewSurfaceView: NSView, ScrollbarSurface {
    enum Kind {
        /// Scrollback to scroll with the wheel or the trackpad. No cursor.
        case scroll
        /// A cursor that a click moves to the clicked cell.
        case cursor
        /// The cursor at the prompt of a shell. It stands still.
        case prompt
        /// The cursor in a program, here an editor. It stands still.
        case program

        /// The columns that the text needs when it must fit the preview, with
        /// the cursor. Nil for the scroll preview, which shows any rows.
        @MainActor var fittedColumns: Int? {
            switch self {
            case .scroll: nil
            case .cursor: PreviewSurfaceText.columns(of: PreviewSurfaceText.cursorSentence)
            // The 14 characters of the prompt, and its cursor.
            case .prompt,
                 .program: 15
            }
        }
    }

    /// The font size that the user asks for, the cell that the surface has, and
    /// the space for the text, in backing pixels.
    struct TextFit: Equatable {
        var columns: Int
        /// The smallest font size of Settings.
        static let smallest = TerminalSettings.fontSizeRange.lowerBound
        var wanted: Double
        var cell: CGSize
        var area: CGSize

        var isFit: Bool {
            cell.width * CGFloat(columns) <= area.width
                && cell.height * CGFloat(PreviewSurfaceText.fittedRows) <= area.height
        }

        /// The size that fits, when the cell is the one of `current`.
        func size(from current: Double) -> Double {
            guard cell.width > 0, cell.height > 0 else { return wanted }
            let factor = min(
                area.width / (cell.width * CGFloat(columns)),
                area.height / (cell.height * CGFloat(PreviewSurfaceText.fittedRows))
            )
            return min(wanted, max((current * factor).rounded(.down), Self.smallest))
        }
    }

    let kind: Kind
    nonisolated(unsafe) private(set) var surface: ghostty_surface_t?
    /// The cell of the cursor (0-based), which the preview sets itself.
    private var cursorCell = PreviewSurfaceText.firstCursorCell
    /// The text size of a preview that fits its text, and what it was made for.
    private var fitted: (size: Double, key: TextFit)?
    /// The last cursor sequence that the prompt preview got.
    private var promptCursor: String?

    @MainActor private static let liveViews = NSHashTable<PreviewSurfaceView>.weakObjects()

    static func allLiveViews() -> [PreviewSurfaceView] {
        liveViews.allObjects
    }

    /// The live preview that owns `surface`, if any.
    static func view(for surface: ghostty_surface_t) -> PreviewSurfaceView? {
        liveViews.allObjects.first { $0.surface == surface }
    }

    // MARK: - ScrollbarSurface

    var scrollAccumulator = ScrollAccumulator()
    var onScrollbarUpdate: ((UInt64, UInt64, UInt64) -> Void)?
    /// Never called: the preview sends no pointer position, so libghostty
    /// computes no pointer shape for it, and the pointer stays an arrow.
    var onMouseShapeChange: ((NSCursor) -> Void)?

    /// The offset of the last scrollbar action, nil before the first.
    private var lastScrollbarOffset: UInt64?

    func surfaceDidUpdateScrollbar(total: UInt64, offset: UInt64, len: UInt64) {
        onScrollbarUpdate?(total, offset, len)
        // A pane's overlay scroller is hidden at rest, and the wheel goes to
        // the surface, not to the scroll view. The preview shows the scroller
        // when its rows first arrive and on each move, so that a user sees
        // that it scrolls and where it is.
        guard total > len, offset != lastScrollbarOffset else { return }
        lastScrollbarOffset = offset
        enclosingScrollView?.flashScrollers()
    }

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        Self.liveViews.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let surface { ghostty_surface_free(surface) }
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - Lifecycle

    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
        windowObservers.removeAll()
        guard let window else {
            destroySurface()
            return
        }
        createSurface()
        // The place of the view is known only after the layout.
        DispatchQueue.main.async { [weak self] in self?.syncVisibility() }
        let sync: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.syncFocus() }
        }
        let resize: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.updateSize() }
        }
        let occlusion: @Sendable (Notification) -> Void = { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                if let window { WindowOcclusionReports.noteReport(from: window) }
                self?.syncOcclusion()
            }
        }
        let move: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.syncVisibility() }
        }
        let center = NotificationCenter.default
        windowObservers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main, using: sync),
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main, using: sync),
            center.addObserver(
                forName: NSWindow.didChangeBackingPropertiesNotification, object: window, queue: .main, using: resize
            ),
            center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main, using: resize),
            center.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main, using: occlusion
            ),
        ]
        if let scroll = settingsScrollView {
            // A scroll, a resize of the window, and a change of the rows above.
            windowObservers.append(center.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main, using: move
            ))
            for view in [scroll.contentView, scroll.documentView].compactMap(\.self) {
                windowObservers.append(center.addObserver(
                    forName: NSView.frameDidChangeNotification, object: view, queue: .main, using: move
                ))
            }
        }
        syncOcclusion()
    }

    /// The scroll view of the Settings pane, not the one of the scroll preview.
    private var settingsScrollView: NSScrollView? {
        sequence(first: self as NSView) { $0.superview }.lazy
            .compactMap { $0 as? NSScrollView }.first { !($0 is SurfaceScrollView) }
    }

    /// Some part of the preview is in the visible part of the Settings pane.
    private var isInView: Bool {
        !visibleRect.isEmpty
    }

    private func syncVisibility() {
        if surface == nil { createSurface() }
        syncFocus()
        syncOcclusion()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if surface == nil { createSurface() } else { updateSize() }
    }

    func createSurface() {
        guard surface == nil, window != nil, isInView, let app = GhosttyApp.shared.app else { return }
        let backing = convertToBacking(bounds).size
        guard backing.width > 0, backing.height > 0 else { return }

        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
        config.userdata = nil
        config.scale_factor = Double(window?.backingScaleFactor ?? 2.0)
        config.context = GHOSTTY_SURFACE_CONTEXT_SPLIT
        if SurfaceSizeGate.admits(
            widthPx: UInt32(backing.width), heightPx: UInt32(backing.height),
            cellWidthPx: GhosttyTerminalNSView.lastMeasuredCellSize.width,
            cellHeightPx: GhosttyTerminalNSView.lastMeasuredCellSize.height,
            padding: .zero
        ) {
            config.initial_width_px = UInt32(backing.width)
            config.initial_height_px = UInt32(backing.height)
        }
        Self.enableManualIO(&config)
        Self.watchGrid(&config)
        guard let surface = ghostty_surface_new(app, &config) else { return }
        self.surface = surface

        syncColorScheme()
        updateSize()
        syncFocus()
        syncOcclusion()
        feedText()
    }

    /// A manual surface with writes that go nowhere. `nonisolated`, because
    /// libghostty calls the callbacks on its IO thread (see
    /// `GhosttyApp.makeRuntimeConfig`).
    nonisolated static func enableManualIO(_ config: inout ghostty_surface_config_s) {
        config.manual_io = true
        config.manual_write = { _, _, _ in }
        config.manual_resize = { _, _, _, _, _ in }
    }

    /// libghostty resizes the grid on its IO thread, some time after the call
    /// that asks for it, and the text goes at once to the grid of that moment.
    /// A grid that is too small moves the cursor or loses text. So each resize
    /// feeds the text again. The callback holds the renderer lock until the
    /// grid has its new size, so the feed waits for that, and must not run in
    /// the callback. It names no surface (the userdata is nil): a second feed
    /// of the same text changes nothing. A block of the run loop also runs when
    /// a block of the main queue turns the run loop, as the tests do.
    nonisolated private static func watchGrid(_ config: inout ghostty_surface_config_s) {
        config.manual_resize = { _, _, _, _, _ in PreviewSurfaceView.gridWillResize() }
    }

    nonisolated private static func gridWillResize() {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) {
            MainActor.assumeIsolated {
                for view in allLiveViews() where view.kind != .scroll {
                    view.feedText()
                }
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func destroySurface() {
        if let surface { ghostty_surface_free(surface) }
        surface = nil
        // A new surface starts with an empty accumulator.
        scrollAccumulator = ScrollAccumulator()
        lastScrollbarOffset = nil
        promptCursor = nil
        fitted = nil
        cursorCell = PreviewSurfaceText.firstCursorCell
    }

    private func updateSize() {
        guard let surface, let window else { return }
        let scale = Double(window.backingScaleFactor)
        layer?.contentsScale = CGFloat(scale)
        ghostty_surface_set_content_scale(surface, scale, scale)
        fitText(scale: scale)
        // Gated as every pane resize is (`SurfaceSizeGate`): a sliver would
        // reflow the rows into fragments. The padding does not count: the
        // cursor preview is a few rows high, and a preview has no scrollback
        // to protect.
        let backing = convertToBacking(bounds).size
        let cells = ghostty_surface_size(surface)
        guard SurfaceSizeGate.admits(
            widthPx: UInt32(backing.width), heightPx: UInt32(backing.height),
            cellWidthPx: cells.cell_width_px, cellHeightPx: cells.cell_height_px,
            padding: .zero
        )
        else { return }
        ghostty_surface_set_size(surface, UInt32(backing.width), UInt32(backing.height))
        if let screen = window.screen,
           let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
        {
            ghostty_surface_set_display_id(surface, displayID)
        }
    }

    /// A config reload can change the font, its line height and the padding.
    func configDidChange() {
        if kind != .scroll { updateSize() }
        syncPromptCursor()
    }

    /// Makes the text of a preview smaller than the font size of the user
    /// when its two lines do not fit (issue 1568). The preview is about
    /// the cursor, so a whole line in a small box is worth more than the size.
    private func fitText(scale: Double) {
        guard let columns = kind.fittedColumns, let surface else { return }
        let settings = Preferences.shared.terminalSettings
        let backing = convertToBacking(bounds).size
        func key() -> TextFit {
            let cells = ghostty_surface_size(surface)
            return TextFit(
                columns: columns,
                wanted: settings.fontSize,
                cell: CGSize(width: Int(cells.cell_width_px), height: Int(cells.cell_height_px)),
                area: PreviewSurfaceText.area(in: backing, settings: settings, scale: scale)
            )
        }
        func set(_ size: Double) {
            let action = "set_font_size:\(size)"
            ghostty_surface_binding_action(surface, action, UInt(action.utf8.count))
        }
        var now = key()
        guard now != fitted?.key else { return }
        // A step of a window resize mostly keeps the size. Set nothing then,
        // because each new size shows for a moment.
        if let fitted, now.isFit, now.wanted == fitted.key.wanted, now.cell == fitted.key.cell,
           now.size(from: fitted.size) == fitted.size
        {
            self.fitted?.key = now
            return
        }
        // From the size of the user each time, so that the result does not
        // depend on the sizes before.
        var size = now.wanted
        set(size)
        now = key()
        if !now.isFit {
            size = now.size(from: size)
            set(size)
            now = key()
        }
        while !now.isFit, size > TextFit.smallest {
            size = max(size - 1, TextFit.smallest)
            set(size)
            now = key()
        }
        fitted = (size, now)
    }

    /// The renderer sleeps while the Settings window is hidden or covered, as
    /// a pane's renderer does (`SurfaceVisibility`), and while the preview is
    /// scrolled out of view.
    private func syncOcclusion() {
        guard let surface else { return }
        let visible = SurfaceVisibility.isVisible(
            rendersForPreview: false,
            hiddenInLayout: !isInView,
            windowIsVisible: window?.isVisible ?? false,
            windowReportsVisible: window?.occlusionState.contains(.visible) ?? false,
            windowHasReportedOcclusion: window.map(WindowOcclusionReports.hasReported) ?? false
        )
        ghostty_surface_set_occlusion(surface, visible)
    }

    /// The cursor animates and blinks only on a focused surface, as in a pane
    /// of a key window. Out of view it has no focus, so no blink timer runs.
    private func syncFocus() {
        guard let surface else { return }
        ghostty_surface_set_focus(surface, isInView && window?.isKeyWindow ?? false)
    }

    func syncColorScheme() {
        guard let surface else { return }
        let isDark = GhosttyApp.shared.terminalScheme == .dark
        ghostty_surface_set_color_scheme(surface, isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
    }

    // MARK: - Text

    private func feed(_ text: String) {
        guard let surface else { return }
        let bytes = Array(text.utf8)
        bytes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            ghostty_surface_feed(surface, base, UInt(buffer.count))
        }
    }

    /// The text has no sequence that sends the app a message (a title, a
    /// color, a bell): this feed is on the main thread, and it would wait
    /// without end for room in a full mailbox, which only the main thread
    /// empties.
    func feedText() {
        switch kind {
        case .scroll:
            feed(PreviewSurfaceText.scroll())
        case .cursor:
            feed(PreviewSurfaceText.clear + PreviewSurfaceText.cursorSentence + PreviewSurfaceText.moveCursor(to: cursorCell))
        case .prompt:
            feed(PreviewSurfaceText.clear + PreviewSurfaceText.prompt)
            syncPromptCursor()
        case .program:
            feed(PreviewSurfaceText.clear + PreviewSurfaceText.program)
        }
    }

    /// Gives the prompt the cursor that shell integration sets with the
    /// settings of now. The program preview needs nothing: its cursor is the
    /// one of the config.
    func syncPromptCursor() {
        guard kind == .prompt, surface != nil else { return }
        let sequence = PreviewSurfaceText.promptCursor(for: Preferences.shared.terminalBehavior)
        guard sequence != promptCursor else { return }
        promptCursor = sequence
        feed(sequence)
    }

    // MARK: - Input

    override var acceptsFirstResponder: Bool {
        false
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard kind == .cursor, let surface else { return }
        let size = ghostty_surface_size(surface)
        // Put the cursor on its known cell first. A wrap or a reflow can have
        // moved it, and the IME point below must name that cell.
        cursorCell.column = min(cursorCell.column, max(Int(size.columns) - 1, 0))
        cursorCell.row = min(cursorCell.row, max(Int(size.rows) - 1, 0))
        feed(PreviewSurfaceText.moveCursor(to: cursorCell))
        let scale = Double(window?.backingScaleFactor ?? 2.0)
        var x = 0.0, y = 0.0, w = 0.0, h = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)
        let point = convert(event.locationInWindow, from: nil)
        guard let cell = PreviewSurfaceGrid.cell(
            at: CGPoint(x: point.x, y: bounds.height - point.y),
            imePoint: CGPoint(x: x, y: y),
            cursor: cursorCell,
            grid: PreviewSurfaceGrid.Grid(
                cellSize: CGSize(width: Double(size.cell_width_px) / scale, height: Double(size.cell_height_px) / scale),
                columns: Int(size.columns),
                rows: Int(size.rows)
            )
        )
        else { return }
        cursorCell = cell
        feed(PreviewSurfaceText.moveCursor(to: cell))
    }

    override func scrollWheel(with event: NSEvent) {
        guard kind == .scroll, surface != nil else {
            super.scrollWheel(with: event)
            return
        }
        forwardScrollWheel(event)
    }
}

/// The grid math of the cursor preview. Pure, for tests.
enum PreviewSurfaceGrid {
    struct Cell: Equatable {
        var column: Int
        var row: Int
    }

    /// The size of a cell in points, and the grid in cells.
    struct Grid {
        var cellSize: CGSize
        var columns: Int
        var rows: Int
    }

    /// The cell under `point` (points, from the top-left of the view), or nil
    /// outside the grid. The origin of the grid comes from libghostty's IME
    /// point of the cursor at `cursor`: the middle of the cell horizontally
    /// and its bottom edge vertically, padding included
    /// (`Surface.imePointScaled`). So the window padding of the user's config
    /// needs no read of its own.
    static func cell(
        at point: CGPoint,
        imePoint: CGPoint,
        cursor: Cell,
        grid: Grid
    ) -> Cell? {
        let cellSize = grid.cellSize
        guard cellSize.width > 0, cellSize.height > 0, grid.columns > 0, grid.rows > 0 else { return nil }
        let originX = imePoint.x - (Double(cursor.column) + 0.5) * cellSize.width
        let originY = imePoint.y - Double(cursor.row + 1) * cellSize.height
        let column = Int(((point.x - originX) / cellSize.width).rounded(.down))
        let row = Int(((point.y - originY) / cellSize.height).rounded(.down))
        guard (0 ..< grid.columns).contains(column), (0 ..< grid.rows).contains(row) else { return nil }
        return Cell(column: column, row: row)
    }
}

/// The fixed text of the previews, as bytes for the terminal. Pure, for tests.
enum PreviewSurfaceText {
    /// The number of lines of the scroll preview: enough to scroll for a while.
    static let scrollLineCount = 120

    static func scroll() -> String {
        let sentence = String(
            localized: "Scroll here with the wheel or the trackpad.",
            comment: "Text in the scroll preview of Settings → Animations"
        )
        // Hide the cursor: this preview is about the rows.
        var text = "\u{1B}[?25l"
        for line in 1 ... scrollLineCount {
            if line > 1 { text += "\r\n" }
            text += String(format: "%3d  ", line) + sentence
        }
        return text
    }

    static var cursorSentence: String {
        String(
            localized: "Click anywhere to move the cursor.",
            comment: "Text in the cursor preview of Settings → Animations"
        )
    }

    /// The cells of a sentence: a Korean or a Chinese character has two.
    static func columns(of sentence: String) -> Int {
        sentence.reduce(0) { $0 + ($1.isASCII ? 1 : 2) }
    }

    /// Under the sentence.
    static let firstCursorCell = PreviewSurfaceGrid.Cell(column: 0, row: 1)

    /// A shell and an editor, with no word for the user to read: what they are
    /// must show at a glance. A line that is too long does not wrap.
    static let prompt = "\u{1B}[?7l\u{1B}[32m~\u{1B}[39m $ echo Hello"
    static let program = "\u{1B}[?7l\u{1B}[2m1\u{1B}[22m # Hello\r\n\u{1B}[2m2\u{1B}[22m\u{1B}[1;5H"

    /// Home, and an empty screen and scrollback.
    static let clear = "\u{1B}[H\u{1B}[2J\u{1B}[3J"

    /// The rows of a preview that fits its text: both lines of the editor, or
    /// the sentence and the cursor under it.
    static let fittedRows = 2

    /// The height of such a preview in points: 48 points for the text, and
    /// the window padding of the user.
    static func fittedHeight(settings: TerminalSettings) -> CGFloat {
        max(72, 48 + padding(of: settings).height)
    }

    /// The part of a preview of `backing` pixels that the text can have.
    static func area(in backing: CGSize, settings: TerminalSettings, scale: Double) -> CGSize {
        let padding = padding(of: settings)
        return CGSize(width: backing.width - padding.width * scale, height: backing.height - padding.height * scale)
    }

    /// The window padding of both sides in points.
    private static func padding(of settings: TerminalSettings) -> CGSize {
        CGSize(
            width: settings.paddingX + (settings.onlyInFile.secondPaddingX ?? settings.paddingX),
            height: settings.paddingY + (settings.onlyInFile.secondPaddingY ?? settings.paddingY)
        )
    }

    /// What the shell integration of zsh, bash, fish and elvish sends at the
    /// prompt (DECSCUSR): with Auto, a bar with the blink of the settings.
    /// With a chosen shape it sends nothing (`shellCursorFlag`), so the cursor
    /// is the one of the config, which `0` gives back.
    static func promptCursor(for behavior: TerminalBehavior) -> String {
        guard behavior.shellCursorFlag == "cursor" else { return "\u{1B}[0 q" }
        return behavior.cursorBlink == .off ? "\u{1B}[6 q" : "\u{1B}[5 q"
    }

    /// CUP to `cell` (1-based in the sequence).
    static func moveCursor(to cell: PreviewSurfaceGrid.Cell) -> String {
        "\u{1B}[\(cell.row + 1);\(cell.column + 1)H"
    }
}

/// The frame of a preview: the background of the user's terminal theme, the
/// rounded corners with a 1 pt edge, and for the scroll preview a pane's
/// `SurfaceScrollView`. The edge is the system separator color, in the
/// appearance of the view. It keeps a light theme's preview apart from the
/// Settings group, whose fill is almost the same color.
///
/// A pane draws no default background (`background-default-transparent`):
/// its window paints the theme color (`WindowAppearance`). The Settings
/// window does not, so this view paints `GhosttyApp.backgroundColor`, opaque.
/// It paints again on each `mactermConfigDidChange`, which a config reload, a
/// new theme side and a change of the system appearance all post.
///
/// The pointer that enters the scroll preview shows its scroller.
final class PreviewSurfaceContainer: NSView {
    private static let cornerRadius: CGFloat = 6
    let preview: PreviewSurfaceView
    nonisolated(unsafe) private var configObserver: NSObjectProtocol?
    private var hoverTracking: NSTrackingArea?

    init(kind: PreviewSurfaceView.Kind) {
        preview = PreviewSurfaceView(kind: kind)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        let content: NSView = switch kind {
        case .scroll: SurfaceScrollView(surfaceView: preview)
        case .cursor,
             .program,
             .prompt: preview
        }
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        configObserver = NotificationCenter.default.addObserver(
            forName: .mactermConfigDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.paintTheme()
                self?.preview.configDidChange()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    override var wantsUpdateLayer: Bool {
        true
    }

    override func updateLayer() {
        paintTheme()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paintTheme()
    }

    /// A `CGColor` has no appearance, so the separator color resolves here in
    /// the appearance of the view.
    private func paintTheme() {
        layer?.backgroundColor = GhosttyApp.shared.backgroundColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        // Only the scroll preview has a scroller to show.
        guard preview.kind == .scroll else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverTracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        preview.enclosingScrollView?.flashScrollers()
    }
}

/// The two still previews of Settings → Appearance → Cursor. With Auto,
/// they have different shapes: a bar at the prompt and a block in an editor. VoiceOver reads each as one picture.
struct CursorPreviews: View {
    var body: some View {
        HStack(spacing: 8) {
            preview(.prompt, label: Text("Preview of the cursor at a prompt"))
            preview(.program, label: Text("Preview of the cursor in a program"))
        }
        .frame(height: PreviewSurfaceText.fittedHeight(settings: Preferences.shared.terminalSettings))
    }

    private func preview(_ kind: PreviewSurfaceView.Kind, label: Text) -> some View {
        PreviewSurface(kind: kind)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isImage)
    }
}

/// The SwiftUI host of a preview.
struct PreviewSurface: NSViewRepresentable {
    let kind: PreviewSurfaceView.Kind

    func makeNSView(context _: Context) -> PreviewSurfaceContainer {
        PreviewSurfaceContainer(kind: kind)
    }

    func updateNSView(_: PreviewSurfaceContainer, context _: Context) {}
}
