import AppKit

/// The text of the document, in the middle of the view, with a limit on its width.
///
/// It is on TextKit 1 on purpose. TextKit 2 draws no text tables and no text
/// blocks, so AppKit would go back to TextKit 1 at the first one.
final class MarkdownTextView: NSTextView {
    /// The margin around the text.
    static let margin: CGFloat = 28
    /// The widest line of text, at the actual size.
    private static let lineWidth: CGFloat = 720

    /// The text took the keys.
    var onFocus: () -> Void = {}

    /// Each request to draw the text again: a new text, the colors of code,
    /// an image that arrived, the selection or a find match.
    var onNeedsDisplay: () -> Void = {}

    override func setNeedsDisplay(_ invalidRect: NSRect) {
        super.setNeedsDisplay(invalidRect)
        onNeedsDisplay()
    }

    /// The selection and the text's own changes ask through this one.
    override func setNeedsDisplay(_ rect: NSRect, avoidAdditionalLayout flag: Bool) {
        super.setNeedsDisplay(rect, avoidAdditionalLayout: flag)
        onNeedsDisplay()
    }

    override var needsDisplay: Bool {
        didSet { if needsDisplay { onNeedsDisplay() } }
    }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus() }
        return took
    }

    /// The view that takes the keys when the find bar closes (Done or Escape).
    /// AppKit's find bar asks its client for it, and no header declares it.
    /// With no answer, AppKit takes the next key view after the bar. That can
    /// be the view of another pane, which then gets the focus, and the zoom of
    /// this pane ends (issue 1175).
    @objc
    func firstResponderWhenDeactivated() -> NSResponder {
        self
    }

    /// The text is wider when it is larger, so that a line keeps its number
    /// of characters.
    var scale: CGFloat = 1 {
        didSet { setFrameSize(frame.size) }
    }

    static func make() -> MarkdownTextView {
        let storage = NSTextStorage()
        let layoutManager = MarkdownLayoutManager()
        // Only the text on screen needs a layout, so a long file opens fast.
        layoutManager.allowsNonContiguousLayout = true
        let container = MarkdownTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        let view = MarkdownTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.displaysLinkToolTips = true
        // The background of the host shows through.
        view.drawsBackground = false
        // The builder sets the color of a link.
        view.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        view.autoresizingMask = [.width]
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        return view
    }

    // MARK: Pointer

    /// The hit test of NSTextView ends at the right edge of the text column,
    /// so the margin after it took no press (issue 1288). The left margin does.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) ?? (!isHiddenOrHasHiddenAncestor && frame.contains(point) ? self : nil)
    }

    /// Where the pointer is, in the window, or nil when this view must not
    /// set the cursor: the window is not key, or a button is down (a drag
    /// keeps its cursor). A test sets it.
    var pointerLocation: (NSWindow) -> NSPoint? = { window in
        window.isKeyWindow && NSEvent.pressedMouseButtons == 0 ? window.mouseLocationOutsideOfEventStream : nil
    }

    /// A test sets it.
    var isButtonDown: () -> Bool = { NSEvent.pressedMouseButtons != 0 }

    /// NSTextView sets its cursor on these events in its whole tracking area.
    /// The text sets it only where it owns the pointer, so the arrow of a
    /// pill over the text stays. Over empty space, the cursor is the arrow
    /// (issue 1250).
    override func mouseEntered(with event: NSEvent) {
        setCursor(for: event) { super.mouseEntered(with: event) }
    }

    override func mouseMoved(with event: NSEvent) {
        setCursor(for: event) { super.mouseMoved(with: event) }
    }

    override func cursorUpdate(with event: NSEvent) {
        setCursor(for: event) { super.cursorUpdate(with: event) }
    }

    /// NSTextView does not set its cursor on each move, so this sets it too.
    /// Over empty space NSTextView gets no event, or its I-beam would flash.
    private func setCursor(for event: NSEvent, _ textView: () -> Void) {
        guard ownsPointer(at: event.locationInWindow) else { return }
        // A drag keeps its cursor. No mouse-moved event comes during a drag,
        // but the pointer can enter an area.
        guard event.type == .mouseMoved || !isButtonDown() else { return }
        let cursor = cursor(at: convert(event.locationInWindow, from: nil))
        if cursor != .arrow { textView() }
        cursor.set()
    }

    /// AppKit takes the origin from the used part of the container too, and a
    /// table that is scrolled to the side starts at the left of it. The page
    /// then moved to the right.
    override var textContainerOrigin: NSPoint {
        NSPoint(x: textContainerInset.width, y: textContainerInset.height)
    }

    /// The place of the text column, for the gestures that select text on
    /// macOS 27 (`NSTextSelectionManager`, whose delegate is the text view).
    /// NSTextView subtracts the side margin from the width of the column two
    /// times. In a pane wider than two columns, a press then selects text to
    /// the right of the pointer (issue 1272).
    ///
    /// The header of NSTextView does not say that NSTextView is that delegate.
    /// `textSelectionManager` says so at run time. If a later macOS does not
    /// use this answer and still has the fault,
    /// `aPressSelectsTheTextUnderThePointer` fails.
    ///
    /// Do not override `mouseDown` in this class: AppKit then uses its older
    /// mouse tracking, which scrolls slower at the edge (issue 1275).
    @available(macOS 27.0, *)
    @objc(selectionManager:frameOfTextContainerAtPoint:)
    func selectionManager(_: NSTextSelectionManager, frameOfTextContainerAt _: NSPoint) -> NSRect {
        bounds.insetBy(dx: textContainerInset.width, dy: textContainerInset.height)
    }

    /// Sets the cursor for a pointer that did not move: the text moved under
    /// it, or a drag ended.
    func updatePointer() {
        guard let window, let point = pointerLocation(window), visibleRect.contains(convert(point, from: nil)),
              let event = NSEvent.mouseEvent(
                  with: .mouseMoved, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
              )
        else { return }
        mouseMoved(with: event)
    }

    /// The cursor of a point of the view: the hand on a link, the I-beam on a
    /// character that a user can select, else the arrow. An image, the indent
    /// of a list and the line of a rule are empty space.
    func cursor(at point: NSPoint) -> NSCursor {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return .arrow }
        let origin = textContainerOrigin
        let place = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        // The nearest glyph, which can be far from the point.
        let glyph = layoutManager.glyphIndex(for: place, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs else { return .arrow }
        // The used part of the line has no space between paragraphs.
        let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
            .intersection(layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil))
        guard rect.contains(place) else { return .arrow }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        let attributes = textStorage.attributes(at: index, effectiveRange: nil)
        if let table = MarkdownTable.outermost(in: attributes[.paragraphStyle]), !table.shows(x: place.x) { return .arrow }
        if attributes[.link] != nil { return .pointingHand }
        if attributes[.attachment] != nil { return .arrow }
        let string = textStorage.string as NSString
        let isEmpty = switch string.character(at: index) {
        // The builder puts an en space between a symbol and its text.
        case 0x0A,
             0x2002,
             0x2028: true
        case 0x09: (attributes[.paragraphStyle] as? NSParagraphStyle)?.textLists.isEmpty == false
        case 0xA0: string.substring(with: string.paragraphRange(for: NSRange(location: index, length: 0))) == "\u{A0}\n"
        default: false
        }
        return isEmpty ? .arrow : .iBeam
    }

    /// The tables of the text, and their smallest widths (`measureTables`).
    private(set) var tables = MarkdownTable.Measurement()
    /// The scroller of each wide table near the screen (`placeTables`).
    var tableScrollers: [MarkdownTableScroller] = []
    /// The table that takes the wheel events of the gesture that runs now.
    weak var wheelScroller: MarkdownTableScroller?
    /// The clip view moves by one point and back now (`moveFindMarks`). The
    /// page did not scroll.
    var isMovingFindMarks = false
    /// The event that a table has now. The scroller gives what it does not use,
    /// as an up or down scroll, to this view.
    var tableWheelEvent: NSEvent?

    /// Call it after each change of the text. AppKit can make a layout inside
    /// the change, before this call, with columns that have no smallest width
    /// yet (`MarkdownTextContainer.smallestLine`).
    func measureTables() {
        guard let textStorage else { return }
        tables = MarkdownTable.measure(textStorage, limit: Self.lineWidth * scale)
        setFrameSize(frame.size)
        // A section that opens in a cell changes the column of all the rows.
        if tables.changed, let textContainer { layoutManager?.textContainerChangedGeometry(textContainer) }
    }

    /// The text is as wide as the scroll view's frame, also at a zoom
    /// (`MarkdownView.zoom`, issue 1090). The clip view gives its document the
    /// width of its bounds, which a zoom makes narrower, and the text would
    /// then wrap again. A zoom only scales the text.
    ///
    /// A frame change is a change of the geometry (`onGeometryChange`):
    /// AppKit moves the text in it (a new width wraps the text, and
    /// NSTextView keeps its own place roughly), and the document puts its
    /// reading place back after it.
    override func setFrameSize(_ size: NSSize) {
        var size = size
        if let scrollView = enclosingScrollView { size.width = scrollView.contentSize.width }
        onGeometryChange {
            let side = max(Self.margin, (size.width - Self.lineWidth * scale) / 2)
            if abs(textContainerInset.width - side) > 0.5 { textContainerInset = NSSize(width: side, height: Self.margin) }
            super.setFrameSize(size)
            (textContainer as? MarkdownTextContainer)?.setWidth(
                column: max(0, size.width - 2 * side),
                table: tables.widest
            )
        }
    }

    /// Runs a change of the geometry. `MarkdownView` puts its reading place
    /// back after it, and takes no scroll in it for a scroll of the user.
    var onGeometryChange: (() -> Void) -> Void = { $0() }

    /// A change of the geometry runs now. `MarkdownView` sets it.
    var isChangingGeometry = false

    /// The pan of a zoomed text at the left edge of its column, with the
    /// margin: a jump shows the start of the lines and as much of each line
    /// as the screen holds (UI review 1347).
    var columnEdge: CGFloat { max(0, textContainerInset.width - Self.margin) }

    /// Escape goes to the document view, which closes the find bar.
    /// Space is Page Down, as in a web page. A text view that nobody can edit
    /// makes no command from these keys.
    override func keyDown(with event: NSEvent) {
        byUser {
            switch (event.keyCode, event.modifierFlags.intersection(HotkeyRegistry.comparableModifierMask)) {
            case (53, []): nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: nil)
            case (49, []): pageDown(nil)
            case (49, .shift): pageUp(nil)
            default: super.keyDown(with: event)
            }
        }
    }

    // MARK: Scrolls of the user and of AppKit

    /// How many scrolls of the user or of the view run now (`byUser`).
    private var userScrollDepth = 0

    /// Runs a scroll of the user or of the view itself: a key, a jump, find
    /// and the scroll of a drag.
    func byUser(_ scroll: () -> Void) {
        userScrollDepth += 1
        defer { userScrollDepth -= 1 }
        scroll()
    }

    /// A scroll that the text view asks of itself outside a scroll of the
    /// user is AppKit's: at each layout that changes the height of the text,
    /// NSTextView scrolls its old visible text back into view, roughly, and
    /// a zoomed text then goes to the left edge of its lines. It is a change
    /// of the geometry, so the document puts its reading place back after
    /// it (UI review 1347).
    private var isAppKitScroll: Bool { userScrollDepth == 0 && !(isSelecting && isButtonDown()) }

    /// A drag selects in this text now. Its scroll at the edge is the
    /// user's. A drag of a split divider or of the window's edge is not: it
    /// changes the size.
    private var isSelecting = false

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        guard isAppKitScroll else { return super.scrollToVisible(rect) }
        var scrolled = false
        onGeometryChange { scrolled = super.scrollToVisible(rect) }
        return scrolled
    }

    override func scroll(_ point: NSPoint) {
        guard isAppKitScroll else { return super.scroll(point) }
        onGeometryChange { super.scroll(point) }
    }

    /// Find and a selection of the user scroll here. AppKit can also scroll
    /// here in a layout (`isMatch`).
    override func scrollRangeToVisible(_ range: NSRange) {
        if userScrollDepth > 0 || isMatch(range) { showInTable(range) }
        byUser { super.scrollRangeToVisible(range) }
    }

    /// Whether a range can be a match of the find bar, which scrolls to it
    /// before it selects it. In a layout, AppKit scrolls to the text that was
    /// on screen, which can be one cell, and a table must not move then.
    private func isMatch(_ range: NSRange) -> Bool {
        guard !isChangingGeometry, enclosingScrollView?.isFindBarVisible == true, let layoutManager, let textContainer,
              (string as NSString).rangeOfCharacter(from: .newlines, range: range).location == NSNotFound
        else { return false }
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).height < visibleRect.height / 2
    }

    /// AppKit follows the nearest link of a press beside the text too, and the
    /// room beside a wide table is not on its cells.
    override func clicked(onLink link: Any, at index: Int) {
        if let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type), event.window === window {
            let point = convert(event.locationInWindow, from: nil)
            let isBeside = tableScrollers.contains {
                ($0.frame.minY ..< $0.frame.maxY).contains(point.y) && !($0.frame.minX ... $0.frame.maxX).contains(point.x)
            }
            if isBeside { return }
        }
        super.clicked(onLink: link, at: index)
    }

    /// AppKit asks this of a view with its own `scrollWheel`. An event goes on
    /// as it is.
    override static var isCompatibleWithResponsiveScrolling: Bool { true }

    override func scrollWheel(with event: NSEvent) {
        guard event !== tableWheelEvent, let scroller = tableScroller(for: event) else { return super.scrollWheel(with: event) }
        tableWheelEvent = event
        scroller.scrollWheel(with: event)
        tableWheelEvent = nil
    }

    override func autoscroll(with event: NSEvent) -> Bool {
        let movedTable = dragTable(to: convert(event.locationInWindow, from: nil))
        var scrolled = false
        byUser { scrolled = super.autoscroll(with: event) }
        return scrolled || movedTable
    }

    // MARK: Images and videos

    /// The cells whose views are in the text view now.
    private var shownMedia: [MarkdownMediaCell] = []
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// Whether the window shows on screen. A test sets it.
    var isWindowVisible: (NSWindow?) -> Bool = { $0?.occlusionState.contains(.visible) == true }
    private var observers: [NSObjectProtocol] = []

    /// The views go in before a draw. A view that goes in during a draw is
    /// missing after a change of the text.
    override func viewWillDraw() {
        placeMedia()
        super.viewWillDraw()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers = []
        guard let window else {
            shownMedia.forEach { $0.remove() }
            shownMedia = []
            removeTableScrollers()
            return
        }
        // A window that is not on screen draws nothing, so the view asks
        // again when that changes.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.placeMedia() } })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.placeMedia() } })
        // A scroll bar that always shows needs space under a wide table.
        observers.append(NotificationCenter.default.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let textContainer = self.textContainer else { return }
                self.onGeometryChange { self.layoutManager?.textContainerChangedGeometry(textContainer) }
            }
        })
    }

    /// Puts the view of each image and video near the screen where TextKit
    /// laid out its character, and takes away the others. A video plays only
    /// while it is on screen.
    func placeMedia() {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else {
            removeTableScrollers()
            return removeMedia(except: [])
        }
        let visible = visibleRect
        let origin = textContainerOrigin
        let near = visible.insetBy(dx: 0, dy: -visible.height).offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: near, in: textContainer)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        placeTables(in: characters)
        let isShown = isWindowVisible(window)
        let reduceMotion = reduceMotion()
        var placed: [MarkdownMediaCell] = []
        textStorage.enumerateAttribute(.attachment, in: characters) { value, range, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownMediaCell else { return }
            let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let at = layoutManager.location(forGlyphAt: glyph)
            let size = layoutManager.attachmentSize(forGlyphAt: glyph)
            let frame = NSRect(
                x: origin.x + line.minX + at.x,
                y: origin.y + line.minY + at.y + cell.top(height: size.height),
                width: size.width,
                height: size.height
            )
            // A new size needs a new layout, which must not start in a draw.
            cell.onSize = { [weak self, weak cell] in
                if let self, let cell { mediaChanged(cell) }
            }
            // The scroller of a wide table clips the images in it.
            let table = MarkdownTable.outermost(in: textStorage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil))
            let scroller = tableScrollers.first { $0.table === table }
            let shown = scroller.map { frame.intersection($0.frame) } ?? frame
            let host = scroller?.documentView ?? self
            cell.place(
                host.convert(frame, from: self), in: host, isOnScreen: isShown && shown.intersects(visible), reduceMotion: reduceMotion
            )
            placed.append(cell)
        }
        removeMedia(except: placed)
    }

    private func removeMedia(except placed: [MarkdownMediaCell]) {
        for cell in shownMedia where !placed.contains(where: { $0 === cell }) {
            cell.remove()
        }
        shownMedia = placed
    }

    /// The videos that are in the text now, also in a wide table.
    var shownVideos: [MarkdownPlayerView] { shownMedia.compactMap { $0.view as? MarkdownPlayerView } }

    /// The cells of the text, in order.
    var mediaCells: [MarkdownMediaCell] {
        guard let textStorage else { return [] }
        var cells: [MarkdownMediaCell] = []
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) { value, _, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownMediaCell { cells.append(cell) }
        }
        return cells
    }

    /// The cells with a new size that wait for a layout.
    private var changedMedia: [MarkdownMediaCell] = []

    /// Many images can arrive together, for example from the cache, and one
    /// layout has them all.
    private func mediaChanged(_ cell: MarkdownMediaCell) {
        changedMedia.append(cell)
        guard changedMedia.count == 1 else { return }
        Task { @MainActor [weak self] in self?.layOutChangedMedia() }
    }

    private func layOutChangedMedia() {
        let changed = changedMedia
        changedMedia = []
        guard let textStorage, let layoutManager else { return }
        // The columns of the cells can need another width.
        if changed.contains(where: { $0.isInTable && $0.measuredWidths != $0.widths }) {
            onGeometryChange { measureTables() }
        }
        let cells = Set(changed.map(ObjectIdentifier.init))
        textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) { value, range, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? MarkdownMediaCell,
                  cells.contains(ObjectIdentifier(cell))
            else { return }
            layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            layoutManager.invalidateDisplay(forCharacterRange: range)
        }
        needsDisplay = true
    }

    // MARK: Places in the text

    /// The top of the line with the character, in the view. All text above it
    /// gets a layout first, because without one its height is an estimate.
    func top(ofCharacterAt index: Int) -> CGFloat {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return 0 }
        let index = min(index, textStorage.length - 1)
        layoutManager.ensureLayout(forCharacterRange: NSRange(location: 0, length: index + 1))
        let glyph = layoutManager.glyphIndexForCharacter(at: index)
        let line = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        return line.minY + textContainerOrigin.y
    }

    /// The part of the text in the bounds of the clip view, with the part
    /// under the find bar, as `visibleRect`. `visibleRect` is also clipped
    /// by the views above, so in a size change, while the view is larger
    /// than its parent, it starts below the top of the clip view.
    private var screen: NSRect {
        guard let clip = enclosingScrollView?.contentView else { return visibleRect }
        return convert(clip.bounds, from: clip).intersection(bounds)
    }

    /// The first character on screen, and how far its line is from the top of
    /// the visible part.
    var firstVisible: (index: Int, offset: CGFloat) {
        let screen = screen
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0, screen.minY > 0 else { return (0, 0) }
        let point = NSPoint(x: 0, y: screen.minY - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: point, in: textContainer)
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        // The line as it is on screen. `top(ofCharacterAt:)` would make the
        // layout above it, which can move it.
        let line = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        return (index, point.y - line.minY)
    }

    /// Gives the text on screen its layout, as a draw does.
    func layOutScreen() {
        guard let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(
            forBoundingRect: screen.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y),
            in: textContainer
        )
    }

    /// The character at a height in the view. Only the text there gets a
    /// layout.
    func character(atY y: CGFloat) -> Int {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return 0 }
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: y - textContainerOrigin.y), in: textContainer)
        return layoutManager.characterIndexForGlyph(at: glyph)
    }

    /// `side` is the pan of a zoomed document (`MarkdownView.zoom`). Nil
    /// keeps the pan, for a reload or a new text size.
    func scroll(toCharacter index: Int, offset: CGFloat = -12, side: CGFloat? = nil) {
        scroll(toY: index == 0 && offset <= 0 ? 0 : max(0, top(ofCharacterAt: index) + offset), side: side)
    }

    /// Puts a height of the text at the top of the clip view. The clip view
    /// keeps it in its range: a height less than 0 shows the space above the
    /// text, under the find bar.
    func scroll(toY y: CGFloat, side: CGFloat? = nil) {
        layOutScreen(atY: y)
        byUser { scroll(NSPoint(x: side ?? enclosingScrollView?.contentView.bounds.minX ?? 0, y: y)) }
    }

    /// The height nearest to `y` that the clip view can scroll to. The text
    /// of a screen under `y` gets its layout first.
    func reachableY(_ y: CGFloat) -> CGFloat {
        layOutScreen(atY: y)
        guard let clip = enclosingScrollView?.contentView else { return y }
        return clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.minX, y: y), size: clip.bounds.size)).minY
    }

    /// The view is only as high as the text with a layout, so the text under
    /// a new place needs one too.
    private func layOutScreen(atY y: CGFloat) {
        guard let layoutManager, let textContainer else { return }
        let screen = NSRect(x: 0, y: y - textContainerOrigin.y, width: frame.width, height: visibleRect.height * 2)
        layoutManager.ensureLayout(forBoundingRect: screen, in: textContainer)
        sizeToFit()
    }

    /// The character at a height of the view, and how far the height is
    /// below the top of its line as the line is now: a read gives no layout
    /// to the text above. Above the first line the offset is less than 0.
    func place(atY y: CGFloat) -> (index: Int, offset: CGFloat) {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return (0, 0) }
        let point = NSPoint(x: 0, y: y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: max(0, point.y)), in: textContainer)
        let line = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        return (layoutManager.characterIndexForGlyph(at: glyph), point.y - line.minY)
    }

    // MARK: Copy

    override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard type == .string, let textStorage else { return super.writeSelection(to: pasteboard, type: type) }
        let parts = selectedRanges.map { Self.plainText(of: textStorage.attributedSubstring(from: $0.rangeValue)) }
        return pasteboard.setString(parts.joined(separator: "\n"), forType: .string)
    }

    /// The text with a tab between the cells of a table row, and with no
    /// symbols. AppKit puts each cell on its own line.
    static func plainText(of text: NSAttributedString) -> String {
        let text = withMediaLabels(text)
        let string = text.string as NSString
        var result = ""
        var lastCell: NSTextTableBlock?
        var start = 0
        while start < string.length {
            let range = string.paragraphRange(for: NSRange(location: start, length: 0))
            start = NSMaxRange(range)
            let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let cell = style?.textBlocks.lazy.compactMap { $0 as? NSTextTableBlock }.last
            if !result.isEmpty {
                let isSameRow = cell != nil && cell?.table === lastCell?.table && cell?.startingRow == lastCell?.startingRow
                // The paragraphs of one cell stay in it.
                result += cell != nil && cell === lastCell ? " " : isSameRow ? "\t" : "\n"
            }
            lastCell = cell
            result += plainLine(string.substring(with: range), isListItem: !(style?.textLists.isEmpty ?? true))
        }
        return string.hasSuffix("\n") ? result + "\n" : result
    }

    /// An image or a video as its label: the alt text or the file name. The
    /// label is in the text after the cell (`markdownMediaLabel`), so the
    /// cell goes.
    private static func withMediaLabels(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length), options: .reverse) { value, range, _ in
            guard (value as? NSTextAttachment)?.attachmentCell is MarkdownMediaCell else { return }
            result.replaceCharacters(in: range, with: "")
        }
        return result
    }

    private static func plainLine(_ line: String, isListItem: Bool) -> String {
        var line = line.replacingOccurrences(of: "\u{FFFC}\u{2002}", with: "").replacingOccurrences(of: "\u{FFFC}", with: "")
        if line.hasSuffix("\n") { line.removeLast() }
        if isListItem, line.hasPrefix("\t") {
            // The marker is between two tabs.
            let parts = line.dropFirst().split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 { line = parts[0].isEmpty ? String(parts[1]) : parts[0] + " " + parts[1] }
        }
        if line == "\u{00A0}" { return "" }
        return line.replacingOccurrences(of: "\u{2028}", with: "\n")
    }

    // MARK: Find reaches the labels

    /// `range` with the whole of each image or video that it touches: the
    /// cell and its label (`markdownMediaLabel`). The label has no glyph, so
    /// Find selects and shows the cell when it finds the label (issue 1043).
    func withMedia(_ range: NSRange) -> NSRange {
        guard let textStorage, range.location != NSNotFound, NSMaxRange(range) <= textStorage.length else { return range }
        func label(at index: Int) -> NSRange? {
            guard index >= 0, index < textStorage.length else { return nil }
            var effective = NSRange()
            let all = NSRange(location: 0, length: textStorage.length)
            guard textStorage.attribute(.markdownMediaLabel, at: index, longestEffectiveRange: &effective, in: all) != nil
            else { return nil }
            return effective
        }
        // A caret in a label goes after it, or before the cell when it came
        // from after the label (Option-Left).
        guard range.length > 0 else {
            guard let inside = label(at: range.location) else { return range }
            let isLeft = selectedRange().location >= NSMaxRange(inside) && range.location < NSMaxRange(inside)
            return NSRange(location: isLeft ? max(0, inside.location - 1) : NSMaxRange(inside), length: 0)
        }
        var start = range.location
        var end = NSMaxRange(range)
        if let first = label(at: start) { start = max(0, first.location - 1) }
        if let last = label(at: end - 1) {
            end = NSMaxRange(last)
        } else if let after = label(at: end), textStorage.attribute(.attachment, at: end - 1, effectiveRange: nil) != nil {
            end = NSMaxRange(after)
        }
        return NSRange(location: start, length: end - start)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        isSelecting = stillSelecting
        let whole = ranges.map { NSValue(range: withMedia($0.rangeValue)) }
        super.setSelectedRanges(whole, affinity: affinity, stillSelecting: stillSelecting)
        // A drag can end over empty space. AppKit is done with it in the next
        // turn. While the button is down, `updatePointer` does nothing.
        if !stillSelecting { DispatchQueue.main.async { [weak self] in self?.updatePointer() } }
    }

    /// The place of a match is the place of its cell.
    override func rects(forCharacterRange range: NSRange) -> [NSValue]? {
        let rects = super.rects(forCharacterRange: withMedia(range))
        // The highlights of Find do not go out of the room of a table.
        guard let textStorage, range.location < textStorage.length,
              let table = MarkdownTable.outermost(in: textStorage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)),
              table.overflow > 0
        else { return rects }
        let left = textContainerOrigin.x + table.area.x
        return rects?.compactMap {
            let rect = $0.rectValue.intersection(NSRect(
                x: left,
                y: $0.rectValue.minY,
                width: table.area.width,
                height: $0.rectValue.height
            ))
            return rect.isEmpty ? nil : NSValue(rect: rect)
        }
    }

    /// The bubble of a match on an image or a video shows the view of the
    /// cell, because the cell draws nothing under its view.
    override func drawCharacters(in range: NSRange, forContentView view: NSView) {
        let whole = withMedia(range)
        super.drawCharacters(in: whole, forContentView: view)
        guard let textStorage else { return }
        textStorage.enumerateAttribute(.attachment, in: whole) { value, _, _ in
            guard let shown = ((value as? NSTextAttachment)?.attachmentCell as? MarkdownMediaCell)?.view,
                  shown.isDescendant(of: self), let bitmap = shown.bitmapImageRepForCachingDisplay(in: shown.bounds)
            else { return }
            shown.cacheDisplay(in: shown.bounds, to: bitmap)
            let image = NSImage(size: shown.bounds.size)
            image.addRepresentation(bitmap)
            image.draw(
                in: convert(shown.bounds, from: shown),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
        }
    }

    // MARK: Accessibility

    /// VoiceOver does not find the headings in a text view, so the view gives
    /// them in the Headings rotor.
    override func accessibilityCustomRotors() -> [NSAccessibilityCustomRotor] {
        super.accessibilityCustomRotors().filter { $0.type != .heading }
            + [NSAccessibilityCustomRotor(rotorType: .heading, itemSearchDelegate: self)]
    }
}

extension MarkdownTextView: @preconcurrency NSAccessibilityCustomRotorItemSearchDelegate {
    func rotor(
        _: NSAccessibilityCustomRotor,
        resultFor parameters: NSAccessibilityCustomRotor.SearchParameters
    ) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let heading = heading(
            from: parameters.currentItem?.targetRange,
            forward: parameters.searchDirection == .next,
            filter: parameters.filterString
        )
        else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: self)
        result.targetRange = heading
        return result
    }

    /// The range of the next or the previous heading. With no range, the
    /// first or the last one.
    func heading(from current: NSRange?, forward: Bool, filter: String = "") -> NSRange? {
        guard let textStorage else { return nil }
        let string = textStorage.string as NSString
        var headings: [NSRange] = []
        textStorage.enumerateAttribute(.markdownHeading, in: NSRange(location: 0, length: string.length)) { level, range, _ in
            guard level != nil else { return }
            // Headings of one level that follow each other are one range.
            string.enumerateSubstrings(in: range, options: [.byParagraphs, .substringNotRequired]) { _, heading, _, _ in
                headings.append(heading)
            }
        }
        let matches = headings.filter { range in
            if let current, current.location != NSNotFound {
                guard forward ? range.location > current.location : range.location < current.location else { return false }
            }
            return filter.isEmpty || string.substring(with: range).localizedCaseInsensitiveContains(filter)
        }
        return forward ? matches.first : matches.last
    }
}
