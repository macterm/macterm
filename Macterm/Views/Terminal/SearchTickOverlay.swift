import AppKit

/// Tick marks over the scroller track showing where search matches live in the
/// scrollback (Xcode-style). Pure presentation: rows come from `SearchTicks`,
/// geometry mirrors the scroller (fraction of total scrollback rows). The view
/// never participates in hit testing, so the scroller underneath keeps full
/// click/drag behavior.
///
/// **The cost of an update does not grow with the number of matches** (issue
/// 1185: a search during `yes` had 28,000 marks to draw at each scroll update,
/// and the app froze). `SearchTicks` has at most one row for each point of the
/// track. `update` only stores it. `layout` makes the marks from it, at most
/// one time for each frame, and the view draws again only when they changed.
final class SearchTickOverlay: NSView {
    var tickColor: NSColor = .systemYellow {
        didSet { if tickColor != oldValue { needsDisplay = true } }
    }

    var selectedColor: NSColor = .systemOrange {
        didSet { if selectedColor != oldValue { needsDisplay = true } }
    }

    static let tickHeight: CGFloat = 4

    private var ticks = SearchTicks()

    /// What the view draws. A mark is a range of point steps from the top of
    /// the track.
    private(set) var marks: [ClosedRange<Int>] = []
    private(set) var selectedStep: Int?

    func update(_ ticks: SearchTicks) {
        guard ticks != self.ticks else { return }
        self.ticks = ticks
        needsLayout = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let marks = Self.marks(matchRows: ticks.rows, totalRows: ticks.totalRows, height: bounds.height)
        let selectedStep = marks.isEmpty ? nil : ticks.selectedRow.map {
            Self.step(row: $0, totalRows: ticks.totalRows, height: bounds.height)
        }
        guard marks != self.marks || selectedStep != self.selectedStep else { return }
        self.marks = marks
        self.selectedStep = selectedStep
        needsDisplay = true
    }

    /// The marks for `matchRows` (ascending) on a track of `height` points.
    ///
    /// The top of a tick is on a whole point, so many matches share one tick,
    /// and ticks that touch or overlap are one mark. Between two marks there is
    /// a gap, so a track has at most `height / (tickHeight + 1) + 1` marks.
    static func marks(matchRows: [Int], totalRows: Int, height: CGFloat) -> [ClosedRange<Int>] {
        guard totalRows > 0, height >= tickHeight else { return [] }
        var marks: [ClosedRange<Int>] = []
        for row in matchRows {
            let step = step(row: row, totalRows: totalRows, height: height)
            if let last = marks.last, step - last.upperBound <= Int(tickHeight) {
                marks[marks.count - 1] = last.lowerBound ... max(last.upperBound, step)
            } else {
                marks.append(step ... step)
            }
        }
        return marks
    }

    /// The top of the tick for `row`, in whole points from the top of the
    /// track. A row that is not in the scrollback any more goes to the end.
    static func step(row: Int, totalRows: Int, height: CGFloat) -> Int {
        let fraction = min(max((CGFloat(row) + 0.5) / CGFloat(totalRows), 0), 1)
        return Int((fraction * (height - tickHeight).rounded(.down)).rounded())
    }

    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    override func draw(_: NSRect) {
        tickColor.setFill()
        for mark in marks {
            path(for: mark).fill()
        }
        // Selected last, so it always wins overlapping ticks.
        if let selectedStep {
            selectedColor.setFill()
            path(for: selectedStep ... selectedStep).fill()
        }
    }

    private func path(for mark: ClosedRange<Int>) -> NSBezierPath {
        let inset: CGFloat = 2
        let height = CGFloat(mark.count - 1) + Self.tickHeight
        // AppKit Y is up; step 0 (top of history) draws at the top.
        let y = bounds.height - CGFloat(mark.lowerBound) - height
        let rect = NSRect(x: inset, y: y, width: bounds.width - inset * 2, height: height)
        return NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1)
    }
}
