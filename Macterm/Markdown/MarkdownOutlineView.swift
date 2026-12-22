import AppKit

/// The outline at the top left of a document (issue 1101), as in Notion: one
/// short line for each heading, longer for a higher level. The line of the
/// section on screen is darker. The pointer on the lines opens a panel with
/// the names, and a click on a name scrolls to its heading. A document with
/// fewer than `minimumHeadings` headings shows no outline.
///
/// The view is only as large as its lines or its panel. The hover comes from
/// an `NSTrackingArea`, never `.onHover`.
@MainActor
final class MarkdownOutlineView: NSView {
    static let minimumHeadings = 2

    /// The headings of the document, in order.
    var headings: [MarkdownOutline.Heading] = [] {
        didSet {
            guard headings != oldValue else { return }
            highestLevel = headings.map(\.level).min() ?? 1
            makeRows()
            current = nil
            place()
        }
    }

    /// The heading of the section on screen.
    var current: Int? {
        didSet {
            guard current != oldValue else { return }
            lines.needsDisplay = true
            styleRows()
        }
    }

    /// A click on a name, with the index of its heading.
    var onPick: (Int) -> Void = { _ in }
    /// A scroll over the outline scrolls the document.
    var onScrollWheel: (NSEvent) -> Void = { _ in }

    /// The part of the superview that the outline can use: its top left
    /// corner, its width and its height.
    var area: NSRect = .zero {
        didSet { if area != oldValue { place() } }
    }

    private(set) var isOpen = false
    /// Where the pointer is, in the window. A test sets it.
    var pointerLocation: (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }

    /// The gap between the lines, at most and at least. Below the least gap,
    /// the lines around the current one show.
    static let lineStep: ClosedRange<CGFloat> = 3 ... 8
    static let lineColumnWidth: CGFloat = 18
    private static let rowHeight: CGFloat = 22
    private static let panelInset: CGFloat = 6
    private static let indent: CGFloat = 12
    private static let panelWidth: ClosedRange<CGFloat> = 160 ... 280
    private static let font = NSFont.preferredFont(forTextStyle: .callout)

    private let lines = Lines()
    private let panel: NSView
    private let list = RowList()
    private let scroller = ListScrollView()
    private var rows: [NSButton] = []
    private var tracking: NSTrackingArea?
    private var highestLevel = 1

    override init(frame: NSRect) {
        if #available(macOS 26.0, *), WindowAppearance.glassSupported {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 10
            glass.contentView = scroller
            panel = glass
        } else {
            let effect = NSVisualEffectView()
            effect.material = .popover
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.wantsLayer = true
            effect.layer?.cornerRadius = 10
            effect.layer?.masksToBounds = true
            effect.addSubview(scroller)
            panel = effect
        }
        super.init(frame: frame)
        lines.outline = self
        scroller.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.hasHorizontalScroller = false
        scroller.horizontalScrollElasticity = .none
        scroller.autohidesScrollers = true
        scroller.documentView = list
        scroller.autoresizingMask = [.width, .height]
        scroller.onScrollWheel = { [weak self] event in self?.onScrollWheel(event) }
        scroller.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(listScrolled),
            name: NSView.boundsDidChangeNotification,
            object: scroller.contentView
        )
        panel.isHidden = true
        addSubview(lines)
        addSubview(panel)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Outline", comment: "VoiceOver label of the outline of a Markdown pane"))
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override var isFlipped: Bool { true }

    /// The level of a heading under the highest level of the document: 0 for
    /// the highest.
    private func depth(_ heading: MarkdownOutline.Heading) -> Int {
        heading.level - highestLevel
    }

    // MARK: Layout

    /// The gap between the lines in the area.
    private var step: CGFloat {
        guard !headings.isEmpty else { return Self.lineStep.upperBound }
        return min(max(area.height / CGFloat(headings.count), Self.lineStep.lowerBound), Self.lineStep.upperBound)
    }

    private var lineHeight: CGFloat { step >= 4 ? 2 : 1.5 }

    /// The first heading that has a line. When the area cannot hold a line
    /// for each heading, the lines go around the current one.
    private var firstLine: Int {
        let capacity = Int(area.height / step)
        guard headings.count > capacity, capacity > 0 else { return 0 }
        return min(max((current ?? 0) - capacity / 2, 0), headings.count - capacity)
    }

    private func place() {
        isHidden = headings.count < Self.minimumHeadings || area.width < Self.lineColumnWidth || area.height < Self.lineStep.upperBound * 2
        if isHidden, isOpen { setOpen(false) }
        let size: NSSize
        if isOpen {
            let listHeight = CGFloat(headings.count) * Self.rowHeight + Self.panelInset * 2
            size = NSSize(width: min(panelWidth, area.width), height: min(listHeight, area.height))
        } else {
            size = NSSize(width: Self.lineColumnWidth, height: min(CGFloat(headings.count) * step, area.height))
        }
        let top = superview?.isFlipped == true ? area.minY : area.maxY - size.height
        frame = NSRect(origin: NSPoint(x: area.minX, y: top), size: size)
        lines.frame = NSRect(x: 0, y: 0, width: Self.lineColumnWidth, height: size.height)
        panel.frame = bounds
        // The glass view holds its content in a view of its own, which
        // gets the new size only at its layout.
        panel.layoutSubtreeIfNeeded()
        if let holder = scroller.superview { scroller.frame = holder.bounds }
        scroller.tile()
        // The list is as wide as the space beside the scroller, so it never
        // scrolls to the side and the rows keep their left inset.
        let listWidth = scroller.contentSize.width
        list.frame = NSRect(x: 0, y: 0, width: listWidth, height: CGFloat(headings.count) * Self.rowHeight + Self.panelInset * 2)
        scroller.contentView.scroll(to: NSPoint(x: 0, y: scroller.contentView.bounds.minY))
        for (index, row) in rows.enumerated() {
            let left = Self.panelInset + 4 + CGFloat(depth(headings[index])) * Self.indent
            row.frame = NSRect(
                x: left,
                y: Self.panelInset + CGFloat(index) * Self.rowHeight,
                width: max(0, listWidth - left - Self.panelInset - 4),
                height: Self.rowHeight
            )
            // Only a name that the row cuts has a tooltip.
            row.toolTip = row.attributedTitle.size().width > row.frame.width ? headings[index].title : nil
        }
        lines.needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    /// As wide as the longest name, in the limits of `panelWidth`.
    private var panelWidth: CGFloat {
        let widest = headings.map { heading in
            (heading.title as NSString).size(withAttributes: [.font: Self.font]).width + CGFloat(depth(heading)) * Self.indent
        }.max() ?? 0
        // A scroller that takes space (not an overlay one) is added, so the
        // names keep their width beside it.
        let scrollerWidth = NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let width = widest + (Self.panelInset + 4) * 2 + 8 + scrollerWidth
        return min(max(width, Self.panelWidth.lowerBound), Self.panelWidth.upperBound)
    }

    // MARK: Rows

    private func makeRows() {
        hovered = nil
        rows.forEach { $0.removeFromSuperview() }
        rows = headings.indices.map { index in
            let row = NSButton(title: headings[index].title, target: self, action: #selector(pick(_:)))
            row.tag = index
            row.isBordered = false
            row.alignment = .left
            row.lineBreakMode = .byTruncatingTail
            row.cell?.lineBreakMode = .byTruncatingTail
            row.refusesFirstResponder = true
            list.addSubview(row)
            return row
        }
        styleRows()
    }

    /// Every name is in the label color, so it reads on the panel in dark
    /// and light. The current heading is semibold in the accent color.
    private func styleRows() {
        for (index, row) in rows.enumerated() {
            let isCurrent = index == current
            row.attributedTitle = NSAttributedString(string: headings[index].title, attributes: [
                .font: isCurrent ? NSFont.systemFont(ofSize: Self.font.pointSize, weight: .semibold) : Self.font,
                .foregroundColor: isCurrent ? NSColor.controlAccentColor : NSColor.labelColor,
            ])
            row.setAccessibilityValue(isCurrent ? String(
                localized: "Current section",
                comment: "VoiceOver value of the outline row of the section on screen"
            ) : nil)
        }
    }

    @objc
    private func pick(_ sender: NSButton) {
        onPick(sender.tag)
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func mouseEntered(with _: NSEvent) {
        setOpen(true)
        updateHover()
    }

    override func mouseMoved(with _: NSEvent) {
        updateHover()
    }

    /// The row under the pointer, which the panel highlights.
    private(set) var hovered: Int? {
        didSet { if hovered != oldValue { list.highlight = hovered.map { rows[$0].frame } } }
    }

    /// Finds the row under the pointer. The list can scroll under a pointer
    /// that does not move.
    private func updateHover() {
        guard isOpen, let window else { return hovered = nil }
        let point = list.convert(pointerLocation(window), from: nil)
        let index = Int(floor((point.y - Self.panelInset) / Self.rowHeight))
        let clip = scroller.contentView
        let inside = clip.bounds.contains(clip.convert(point, from: list)) && point.y >= Self.panelInset
        hovered = inside && rows.indices.contains(index) ? index : nil
    }

    @objc
    private func listScrolled() {
        updateHover()
    }

    /// The real place of the pointer decides: AppKit can report an exit late.
    override func mouseExited(with _: NSEvent) {
        guard let window else { return setOpen(false) }
        let point = convert(pointerLocation(window), from: nil)
        if !bounds.contains(point) { setOpen(false) }
    }

    override func cursorUpdate(with _: NSEvent) {
        NSCursor.arrow.set()
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollWheel(event)
    }

    func setOpen(_ open: Bool) {
        guard open != isOpen, !open || !isHidden else { return }
        isOpen = open
        if !open { hovered = nil }
        lines.isHidden = open
        panel.isHidden = !open
        place()
        if open, let current, current < rows.count {
            list.scrollToVisible(rows[current].frame.insetBy(dx: 0, dy: -Self.rowHeight))
        }
    }

    // MARK: Accessibility

    /// While the outline is closed, VoiceOver gets a button for each heading.
    /// While it is open, the rows of the panel are the buttons.
    override func accessibilityChildren() -> [Any]? {
        guard !isOpen else { return rows }
        return headings.indices.map { index in
            let element = PressElement { [weak self] in self?.onPick(index) }
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(headings[index].title)
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(lineRect(index).insetBy(dx: 0, dy: -(step - lineHeight) / 2))
            if index == current {
                element.setAccessibilityValue(String(
                    localized: "Current section",
                    comment: "VoiceOver value of the outline row of the section on screen"
                ))
            }
            return element
        }
    }

    // MARK: Lines

    /// The line of a heading in the closed outline. A heading out of the
    /// lines that show has a line out of the view.
    func lineRect(_ index: Int) -> NSRect {
        let depth = CGFloat(min(depth(headings[index]), 3))
        return NSRect(
            x: depth * 2,
            y: CGFloat(index - firstLine) * step + (step - lineHeight) / 2,
            width: Self.lineColumnWidth - 2 - depth * 4,
            height: lineHeight
        )
    }

    fileprivate func drawLines(in dirty: NSRect) {
        for index in headings.indices {
            let rect = lineRect(index)
            guard rect.intersects(dirty), rect.minY >= 0, rect.maxY <= lines.bounds.maxY else { continue }
            (index == current ? NSColor.labelColor : NSColor.tertiaryLabelColor).setFill()
            NSBezierPath(roundedRect: rect, xRadius: lineHeight / 2, yRadius: lineHeight / 2).fill()
        }
    }
}

/// The lines of the closed outline.
private final class Lines: NSView {
    weak var outline: MarkdownOutlineView?

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        outline?.drawLines(in: dirtyRect)
    }

    override func isAccessibilityElement() -> Bool {
        false
    }
}

/// The names of the open outline. It draws the highlight of the row under
/// the pointer, as a menu does.
private final class RowList: NSView {
    var highlight: NSRect? {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func draw(_: NSRect) {
        guard let highlight else { return }
        let rect = NSRect(x: 4, y: highlight.minY, width: bounds.width - 8, height: highlight.height)
        NSColor.tertiarySystemFill.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
    }
}

/// The scroll view of the names. While all names fit, a scroll goes to the
/// document.
private final class ListScrollView: NSScrollView {
    var onScrollWheel: (NSEvent) -> Void = { _ in }

    override func scrollWheel(with event: NSEvent) {
        if (documentView?.frame.height ?? 0) <= contentSize.height {
            onScrollWheel(event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

/// A button for VoiceOver that has no view.
private final class PressElement: NSAccessibilityElement {
    private let press: () -> Void

    init(press: @escaping () -> Void) {
        self.press = press
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        press()
        return true
    }
}
