import AppKit
import SwiftUI

/// Numbered segmented control in the window title bar that mirrors a fixed
/// 5-tab sliding window of the active project's tabs. Each segment shows
/// the tab's 1-based index; Cmd+digit in `Responders.swift` selects by
/// that same index (multi-digit numbers accumulate while Cmd is held).
///
/// The window centers the active tab when at least two tabs sit on either
/// side; otherwise it clamps to the start or end of the project's tabs. The
/// control itself never scrolls — switching tabs simply replaces the
/// visible segments. With ≤ 5 tabs, every tab is shown.
///
/// When tabs sit off either end of the visible window, the first/last
/// segment is relabelled `…` — a quiet affordance that more tabs exist in
/// that direction. The segment still selects its underlying tab when
/// clicked. Cmd+digit keeps using real tab indices via the keyboard
/// handler in `Responders.swift`, so shortcuts aren't affected.
struct TabSwitcherToolbarItem: View {
    @Environment(AppState.self)
    private var appState

    private var visibility: TabSwitcherVisibility { Preferences.shared.tabSwitcherVisibility }

    /// Width of the detail column, measured by `MainWindow`. The toolbar has
    /// no "hide when clipped" mode — a control that doesn't fit folds into
    /// the overflow (») menu, which is worse than no switcher at all. Below
    /// `minimumDetailWidth` the switcher hides before AppKit would clip it.
    var availableWidth: CGFloat = .infinity

    private static let windowSize = 5
    private static let minimumDetailWidth: CGFloat = 420

    var body: some View {
        if visibility != .hidden,
           availableWidth >= Self.minimumDetailWidth,
           let projectID = appState.activeProjectID,
           case let tabs = appState.model.tabs(of: projectID),
           !tabs.isEmpty,
           visibility == .always || tabs.count > 1
        {
            let activeTabID = appState.model.activeTabID(of: projectID)
            let activeIndex = tabs.firstIndex(where: { $0.id == activeTabID }) ?? 0
            let window = slidingWindow(activeIndex: activeIndex, tabCount: tabs.count)
            let windowTabs = Array(tabs[window])
            let labels = windowTabs.indices.map {
                label(offset: $0, window: window, tabCount: tabs.count)
            }

            TabSegmentedControl(labels: labels, selected: windowTabs.firstIndex { $0.id == activeTabID }) { index in
                // The labels and these tabs reach the control in one update,
                // so the index fits. The selected segment acts too: it goes
                // from the project screen back to the tab.
                guard windowTabs.indices.contains(index) else { return }
                appState.selectTab(windowTabs[index].id, projectID: projectID)
            }
            .fixedSize()
            // AppKit draws this toolbar item, and its help shows (issue 1198).
            // swiftlint:disable:next no_swiftui_help
            .help("Cmd+1…\(tabs.count) to switch tabs")
        }
    }

    /// Label for the segment at `offset` inside `window`. Returns `…` for
    /// the leading/trailing segment when more tabs exist off that side;
    /// otherwise the tab's 1-based index.
    private func label(offset: Int, window: Range<Int>, tabCount: Int) -> String {
        let isLeading = offset == 0
        let isTrailing = offset == window.count - 1
        if isLeading, window.lowerBound > 0 { return "⋯" }
        if isTrailing, window.upperBound < tabCount { return "⋯" }
        return "\(window.lowerBound + offset + 1)"
    }

    /// Window of up to `windowSize` indices centered on `activeIndex`,
    /// clamped to `0..<tabCount`. Always returns a non-empty range when
    /// `tabCount > 0`.
    private func slidingWindow(activeIndex: Int, tabCount: Int) -> Range<Int> {
        let size = min(Self.windowSize, tabCount)
        let half = size / 2
        var start = activeIndex - half
        start = max(0, min(start, tabCount - size))
        return start ..< (start + size)
    }
}

/// The segments of `TabSwitcherToolbarItem`: one native control for the life
/// of the toolbar item. A switch of tabs changes its labels and its
/// selection.
///
/// It is not a SwiftUI `Picker`. The toolbar measures a picker once for each
/// view identity, so a picker needs a new identity at each change of its
/// labels, or it keeps the old width after Command-T and Command-W. A new
/// identity made the whole toolbar item again, which was about a third of the
/// time of such a switch (issue 1606).
///
/// The control on screen gives the size (`sizeThatFits`), because a toolbar
/// gives it other metrics than a control in a window or in no window.
struct TabSegmentedControl: NSViewRepresentable {
    let labels: [String]
    let selected: Int?
    let select: (Int) -> Void

    @MainActor
    final class Coordinator: NSObject {
        var select: (Int) -> Void = { _ in }

        @objc
        func segmentClicked(_ control: NSSegmentedControl) {
            select(control.selectedSegment)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.trackingMode = .selectOne
        // As SwiftUI's segmented picker does: each segment has the width of
        // the widest one.
        control.segmentDistribution = .fillEqually
        control.target = context.coordinator
        control.action = #selector(Coordinator.segmentClicked(_:))
        control.setAccessibilityLabel(String(localized: "Tab"))
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.select = select
        setLabels(of: control)
        let selectedSegment = selected ?? -1
        if control.selectedSegment != selectedSegment { control.selectedSegment = selectedSegment }
    }

    /// Sets the labels first: macOS 27.0 asks for the size before the update,
    /// so the width was one change of labels behind.
    func sizeThatFits(_: ProposedViewSize, nsView: NSSegmentedControl, context _: Context) -> CGSize? {
        setLabels(of: nsView)
        return nsView.intrinsicContentSize
    }

    /// Writes only what changed: a write of the same label lays out the
    /// toolbar.
    private func setLabels(of control: NSSegmentedControl) {
        if control.segmentCount != labels.count { control.segmentCount = labels.count }
        for (index, label) in labels.enumerated() where control.label(forSegment: index) != label {
            control.setLabel(label, forSegment: index)
        }
    }
}
