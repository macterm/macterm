import AppKit

/// The outline at the top left of a document (issue 1101), as in Notion: one
/// short line for each heading, longer for a higher level. The line of the
/// section on screen is darker. A pointer that rests on the lines opens a panel
/// with the names, and a click on a name scrolls to its heading. A document with
/// fewer than `minimumHeadings` headings shows no outline.
///
/// The view is only as large as its lines or its panel. The hover comes from
/// an `NSTrackingArea`, never `.onHover`. The panel slides and fades, but the
/// view gets its new size at once, so the animation never changes the hover.
@MainActor
final class MarkdownOutlineView: NSView {
    static let minimumHeadings = 2

    /// The headings of the document, in order.
    var headings: [MarkdownOutline.Heading] = [] {
        didSet {
            guard headings != oldValue else { return }
            highestLevel = headings.map(\.level).min() ?? 1
            widestTitle = headings.map { heading in
                (heading.title as NSString).size(withAttributes: [.font: Self.font]).width + CGFloat(depth(heading)) * Self.indent
            }.max() ?? 0
            rows.forEach { $0.removeFromSuperview() }
            rows = []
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
            onLinesChange()
        }
    }

    /// The lines changed: another current heading, or another place.
    var onLinesChange: () -> Void = {}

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

    /// The view of the lines, which a picture of the document draws
    /// (`MarkdownView.picture`). The panel and its rows are not in a picture.
    var linesView: NSView { lines }
    /// Where the pointer is, in the window. A test sets it.
    var pointerLocation: (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }

    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// The gap between the lines, at most and at least. Below the least gap,
    /// the lines around the current one show.
    static let lineStep: ClosedRange<CGFloat> = 3 ... 8
    static let lineColumnWidth: CGFloat = 18
    private static let rowHeight: CGFloat = 22
    private static let panelInset: CGFloat = 6
    private static let indent: CGFloat = 12
    private static let panelWidth: ClosedRange<CGFloat> = 160 ... 280
    /// How far to the left the panel starts and ends.
    private static let slide: CGFloat = 8
    private static let font = NSFont.preferredFont(forTextStyle: .callout)

    /// How long the pointer rests on the lines before the panel opens.
    static let restTime: Duration = .milliseconds(250)
    private var opening: Task<Void, Never>?

    private let lines = Lines()
    let panel: NSView
    private let list = FlippedView()
    private let scroller = ListScrollView()
    private var rows: [NSButton] = []
    private var tracking: NSTrackingArea?
    private var highestLevel = 1
    /// The width of the longest name, with its indent. Measured once for
    /// each list of headings, not at each size (`panelWidth`).
    private var widestTitle: CGFloat = 0
    /// How many times the panel and its rows got their layout. A test reads
    /// it: a closed panel gets none (issue 1612).
    private(set) var panelLayouts = 0
    /// The number of the last change of `isOpen`. The end of an older
    /// animation does nothing.
    private var change = 0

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
        panel.wantsLayer = true
        lines.wantsLayer = true
        panel.isHidden = true
        panel.alphaValue = 0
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
        let panelSize = NSSize(width: min(panelWidth, area.width), height: min(listHeight, area.height))
        let linesSize = NSSize(width: Self.lineColumnWidth, height: min(CGFloat(headings.count) * step, area.height))
        let size = isOpen ? panelSize : linesSize
        let top = superview?.isFlipped == true ? area.minY : area.maxY - size.height
        frame = NSRect(origin: NSPoint(x: area.minX, y: top), size: size)
        lines.frame = NSRect(origin: .zero, size: linesSize)
        // The panel keeps its size while it closes. A hidden panel gets its
        // layout when it opens: a tab switch gives the view new sizes, and
        // the layout of a button for each heading was most of the time of
        // the view there (issue 1612).
        if isOpen || !panel.isHidden { layOutPanel(size: panelSize) }
        lines.needsDisplay = true
        onLinesChange()
        window?.invalidateCursorRects(for: self)
    }

    /// The panel, its list and a row for each heading, at `panelSize`.
    private func layOutPanel(size panelSize: NSSize) {
        panelLayouts += 1
        if rows.count != headings.count { makeRows() }
        panel.frame = NSRect(origin: .zero, size: panelSize)
        // The glass view holds its content in a view of its own, which
        // gets the new size only at its layout.
        panel.layoutSubtreeIfNeeded()
        if let holder = scroller.superview { scroller.frame = holder.bounds }
        // The list gets its height first: a legacy scroller shows only for a
        // list that does not fit, and takes width from it. Then the list is
        // as wide as the space beside the scroller, so it never scrolls to
        // the side and the rows keep their left inset.
        list.frame.size.height = listHeight
        scroller.tile()
        let listWidth = scroller.contentSize.width
        list.frame = NSRect(x: 0, y: 0, width: listWidth, height: listHeight)
        scroller.contentView.scroll(to: NSPoint(x: 0, y: scroller.contentView.bounds.minY))
        scroller.reflectScrolledClipView(scroller.contentView)
        for (index, row) in rows.enumerated() {
            let left = Self.panelInset + 4 + CGFloat(depth(headings[index])) * Self.indent
            row.frame = NSRect(
                x: left,
                y: Self.panelInset + CGFloat(index) * Self.rowHeight,
                width: max(0, listWidth - left - Self.panelInset),
                height: Self.rowHeight
            )
            // Only a name that the row cuts has a tooltip.
            row.toolTip = row.attributedTitle.size().width > row.frame.width ? headings[index].title : nil
        }
    }

    private var listHeight: CGFloat {
        CGFloat(headings.count) * Self.rowHeight + Self.panelInset * 2
    }

    /// The width of the open panel: as wide as the longest name, in the
    /// limits of `panelWidth`.
    var panelWidth: CGFloat {
        // A scroller that takes space (not an overlay one) and shows (the
        // names do not fit) is added, so the names keep their width beside it.
        let scrollerWidth = scroller.scrollerStyle == .legacy && listHeight > area.height
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
        let width = widestTitle + (Self.panelInset + 4) * 2 + 8 + scrollerWidth
        return min(max(width, Self.panelWidth.lowerBound), Self.panelWidth.upperBound)
    }

    // MARK: Rows

    /// The rows are made at the first layout of the panel, not with the
    /// headings: most visits never open it.
    private func makeRows() {
        rows.forEach { $0.removeFromSuperview() }
        rows = headings.indices.map { index in
            let row = NSButton(title: headings[index].title, target: self, action: #selector(pick(_:)))
            row.tag = index
            // The bezel shows only under the pointer: the highlight of the
            // row that a click takes.
            row.bezelStyle = .recessed
            row.showsBorderOnlyWhileMouseInside = true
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
    /// and light. The current heading is semibold.
    private func styleRows() {
        for (index, row) in rows.enumerated() {
            let isCurrent = index == current
            row.attributedTitle = NSAttributedString(string: headings[index].title, attributes: [
                .font: isCurrent ? NSFont.systemFont(ofSize: Self.font.pointSize, weight: .semibold) : Self.font,
                .foregroundColor: NSColor.labelColor,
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
            options: [.mouseEnteredAndExited, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    /// The panel opens when the pointer rests on the lines. A pointer that
    /// only crosses them, on its way to the text, must not open it: the panel
    /// covers the start of the headings there and takes the press (issue
    /// 1263). A panel that still closes opens again at once.
    override func mouseEntered(with _: NSEvent) {
        guard !isOpen else { return }
        guard panel.isHidden else { return setOpen(true) }
        opening?.cancel()
        opening = Task { [weak self] in
            try? await Task.sleep(for: Self.restTime)
            guard !Task.isCancelled, let self, self.hasPointer else { return }
            self.setOpen(true)
        }
    }

    private var hasPointer: Bool {
        guard let window else { return false }
        return bounds.contains(convert(pointerLocation(window), from: nil))
    }

    /// The real place of the pointer decides: AppKit can report an exit late.
    override func mouseExited(with _: NSEvent) {
        guard !hasPointer else { return }
        opening?.cancel()
        setOpen(false)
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
        change += 1
        let change = change
        panel.isHidden = false
        place()
        if open, let current, current < rows.count {
            list.scrollToVisible(rows[current].frame.insetBy(dx: 0, dy: -Self.rowHeight))
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.change == change else { return }
                self.panel.isHidden = !self.isOpen
            }
        }
        let away = -Self.slide
        animate(panel, "transform.translation.x", from: open ? away : 0, to: open ? 0 : away)
        animate(panel, "opacity", from: open ? 0 : 1, to: open ? 1 : 0)
        animate(lines, "opacity", from: open ? 1 : 0, to: open ? 0 : 1)
        panel.alphaValue = open ? 1 : 0
        lines.alphaValue = open ? 0 : 1
        CATransaction.commit()
    }

    /// Moves a value of a layer with the timing of the pills. An animation
    /// that still runs turns around at the place where it is.
    private func animate(_ view: NSView, _ key: String, from: CGFloat, to: CGFloat) {
        guard !reduceMotion(), window != nil, let layer = view.layer else {
            view.layer?.removeAnimation(forKey: key)
            return
        }
        let animation = CABasicAnimation(keyPath: key)
        let isRunning = layer.animation(forKey: key) != nil
        animation.fromValue = isRunning ? layer.presentation()?.value(forKeyPath: key) ?? from : from
        animation.toValue = to
        animation.duration = PaletteMotion.duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: key)
    }

    /// The panel that closes takes no click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return isOpen || hit == nil ? hit : self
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

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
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
