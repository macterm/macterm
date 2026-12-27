import SwiftUI

/// The layout of the title segments of a split tab's sidebar row
/// (`TabRowTitle`, issue 1323): one title for each pane, with a divider
/// between two titles.
///
/// The width goes by need (`widths(ideals:available:)`). While each title
/// fits an equal share, the segments are equal columns. A title that needs
/// more than its share keeps its own width, and the others share the rest.
/// An equal share whatever the title cut "notes.md" beside "zsh": the name
/// was 0.7 pt wider than its half, `FadingText` faded its last 18 pt, and
/// the "d" did not show, while "zsh" used 21 pt of its 56.
///
/// A `TabSegmentDivider` is a divider: it has its own width and the full
/// height of the row.
struct TabSegmentLayout: Layout {
    /// The space between a segment and a divider.
    var spacing: CGFloat = 10

    struct IsDivider: LayoutValueKey {
        static let defaultValue = false
    }

    /// The width of each segment. `ideals` are the widths that the titles
    /// need, `available` is the width of the row less the dividers and the
    /// spaces. The sum of the widths is `available`.
    ///
    /// When all titles fit, each segment gets its own width or a level that
    /// is the same for all, whichever is more. So titles that fit an equal
    /// share get equal columns, and a wider title keeps its width. When the
    /// titles do not all fit, each segment gets its own width or a level that
    /// is the same for all, whichever is less: a short title keeps its width,
    /// and the long titles share the rest. The two cases meet where the
    /// titles fill the row exactly, so a divider never jumps. Equal titles
    /// get equal widths.
    static func widths(ideals: [CGFloat], available: CGFloat) -> [CGFloat] {
        guard !ideals.isEmpty else { return [] }
        let room = max(available, 0)
        let fits = ideals.reduce(0, +) <= room
        let level = level(ideals: ideals, room: room, fits: fits)
        return ideals.map { fits ? max($0, level) : min($0, level) }
    }

    /// The level of `widths(ideals:available:)`: the value for which the
    /// sum of the widths is `room`.
    private static func level(ideals: [CGFloat], room: CGFloat, fits: Bool) -> CGFloat {
        // The titles that keep their own width come first: the widest when
        // all fit, else the narrowest.
        let sorted = fits ? ideals.sorted(by: >) : ideals.sorted()
        var kept: CGFloat = 0
        for count in 0 ..< sorted.count {
            let level = (room - kept) / CGFloat(sorted.count - count)
            let next = sorted[count]
            if fits ? next <= level : next >= level { return level }
            kept += next
        }
        return fits ? 0 : room
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let parts = Parts(subviews: subviews, spacing: spacing)
        let width = max(proposal.width ?? parts.ideals.reduce(parts.fixed, +), parts.fixed)
        let widths = Self.widths(ideals: parts.ideals, available: width - parts.fixed)
        // A divider grows to any height, so the row takes the height that
        // it is offered, as an HStack with a divider does.
        var height = parts.height(widths: widths, subviews: subviews)
        if let offered = proposal.height, offered.isFinite, parts.hasDividers {
            height = max(height, offered)
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let parts = Parts(subviews: subviews, spacing: spacing)
        let widths = Self.widths(ideals: parts.ideals, available: bounds.width - parts.fixed)
        var x = bounds.minX
        var segment = 0
        for (index, subview) in subviews.enumerated() {
            if index > 0 { x += spacing }
            let width: CGFloat
            if subview[IsDivider.self] {
                width = parts.dividerWidths[index] ?? 0
            } else {
                width = widths[segment]
                segment += 1
            }
            subview.place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                proposal: ProposedViewSize(width: width, height: bounds.height)
            )
            x += width
        }
    }

    /// The widths that the subviews need, by kind.
    private struct Parts {
        /// The width that each title needs, in order.
        var ideals: [CGFloat] = []
        /// The width of each divider, by subview index.
        var dividerWidths: [Int: CGFloat] = [:]
        /// The dividers and the spaces.
        var fixed: CGFloat = 0

        var hasDividers: Bool {
            !dividerWidths.isEmpty
        }

        init(subviews: Subviews, spacing: CGFloat) {
            for (index, subview) in subviews.enumerated() {
                let width = subview.sizeThatFits(.unspecified).width
                if subview[IsDivider.self] {
                    dividerWidths[index] = width
                    fixed += width
                } else {
                    ideals.append(width)
                }
            }
            fixed += spacing * CGFloat(max(subviews.count - 1, 0))
        }

        func height(widths: [CGFloat], subviews: Subviews) -> CGFloat {
            var segment = 0
            var height: CGFloat = 0
            for subview in subviews where !subview[IsDivider.self] {
                let size = subview.sizeThatFits(ProposedViewSize(width: widths[segment], height: nil))
                height = max(height, size.height)
                segment += 1
            }
            return height
        }
    }
}

/// The divider between two titles of a `TabSegmentLayout`: the native
/// `Divider`, in an `HStack`, so that it is a vertical line with the height
/// of the row. A `Divider` in the layout itself drew as a horizontal line.
/// The layout reads its mark (`TabSegmentLayout.IsDivider`) only from the
/// outermost modifier: a modifier after it hides the mark.
struct TabSegmentDivider: View {
    var body: some View {
        HStack(spacing: 0) { Divider() }
            .layoutValue(key: TabSegmentLayout.IsDivider.self, value: true)
    }
}
