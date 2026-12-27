import SwiftUI

/// The layout of the title segments of a split tab's sidebar row
/// (`TabRowTitle`, issue 1323): one title for each pane, with a divider
/// between two titles.
///
/// While each title fits an equal share of the row, each segment has an
/// equal share, so the dividers make columns. When a title does not fit, a
/// short title keeps only its own width, and the longer titles share the
/// rest (`widths(ideals:available:)`). An equal share cut "notes.md" beside
/// "zsh": the name was 0.7 pt wider than its half, and the fade of
/// `FadingText` hid its last letter, while "zsh" used 21 pt of its 56.
///
/// A subview marked with `tabSegmentDivider()` is a divider: it has its own
/// width and the full height. The stack orientation is horizontal, so a
/// SwiftUI `Divider` draws as a vertical line.
struct TabSegmentLayout: Layout {
    /// The space between a segment and a divider.
    var spacing: CGFloat = 10

    struct IsDivider: LayoutValueKey {
        static let defaultValue = false
    }

    static var layoutProperties: LayoutProperties {
        var properties = LayoutProperties()
        properties.stackOrientation = .horizontal
        return properties
    }

    /// The width of each segment. `ideals` are the widths that the titles
    /// need, `available` is the width of the row less the dividers and the
    /// spaces. Each segment gets an equal share when every title fits it.
    /// Else the segments get their widths from the narrowest title up: each
    /// gets its own width, or an equal share of what is left, whichever is
    /// less. The widest title gets all that is left. The sum is `available`
    /// in both cases.
    static func widths(ideals: [CGFloat], available: CGFloat) -> [CGFloat] {
        guard !ideals.isEmpty else { return [] }
        let room = max(available, 0)
        let equal = room / CGFloat(ideals.count)
        if ideals.allSatisfy({ $0 <= equal }) {
            return Array(repeating: equal, count: ideals.count)
        }
        var widths = Array(repeating: CGFloat(0), count: ideals.count)
        var left = room
        let order = ideals.indices.sorted { ideals[$0] < ideals[$1] }
        for (done, index) in order.enumerated() {
            let share = left / CGFloat(ideals.count - done)
            // The widest title takes all that is left.
            widths[index] = done == order.count - 1 ? left : min(ideals[index], share)
            left -= widths[index]
        }
        return widths
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let parts = Parts(subviews: subviews, spacing: spacing)
        let width = proposal.width ?? parts.ideals.reduce(parts.fixed, +)
        let widths = Self.widths(ideals: parts.ideals, available: width - parts.fixed)
        return CGSize(width: width, height: parts.height(widths: widths, subviews: subviews))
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

extension View {
    /// Marks a divider of a `TabSegmentLayout`.
    func tabSegmentDivider() -> some View {
        layoutValue(key: TabSegmentLayout.IsDivider.self, value: true)
    }
}
