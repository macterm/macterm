import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct TabSegmentedControlTests {
    /// Lays out the segments as the toolbar item does, and gives the control.
    @MainActor
    private final class Host {
        private let view = NSHostingView(rootView: AnyView(EmptyView()))
        private(set) var picked: [Int] = []

        func show(_ labels: [String], selected: Int?) throws -> NSSegmentedControl {
            view.rootView = AnyView(
                TabSegmentedControl(labels: labels, selected: selected) { [weak self] in self?.picked.append($0) }
                    .fixedSize()
            )
            view.frame.size = NSSize(width: 400, height: 50)
            view.layoutSubtreeIfNeeded()
            return try #require(Self.control(in: view))
        }

        static func control(in view: NSView) -> NSSegmentedControl? {
            (view as? NSSegmentedControl) ?? view.subviews.lazy.compactMap { control(in: $0) }.first
        }
    }

    private func labels(of control: NSSegmentedControl) -> [String?] {
        (0 ..< control.segmentCount).map { control.label(forSegment: $0) }
    }

    /// Issue 1606: a new control at a switch of tabs was about a third of the
    /// time of the switch.
    @Test
    func a_change_of_labels_keeps_the_control() throws {
        let host = Host()
        let first = try host.show(["1", "2", "3", "4", "⋯"], selected: 1)
        let second = try host.show(["⋯", "3", "4", "5", "6"], selected: 3)
        #expect(first === second)
        #expect(labels(of: second) == ["⋯", "3", "4", "5", "6"])
        #expect(second.selectedSegment == 3)
    }

    /// The width must never stay one change behind the labels, also when the
    /// count stays the same.
    @Test
    func the_width_follows_the_labels() throws {
        let host = Host()
        let changes = [
            ["1", "2"],
            ["1", "2", "3"],
            ["1", "2", "3", "4", "5"],
            ["1", "2", "3", "4", "⋯"],
            ["⋯", "10", "11", "12", "⋯"],
            ["1", "2"],
        ]
        for labels in changes {
            let control = try host.show(labels, selected: 0)
            // SwiftUI puts the frame on whole pixels.
            #expect(abs(control.frame.width - control.intrinsicContentSize.width) <= 1)
            #expect(try control.frame.width == Host().show(labels, selected: 0).frame.width)
        }
    }

    /// The size in a real toolbar, which gives its controls other metrics than
    /// a window does, over changes of the labels. The picker is the one that
    /// the control replaces, with a new identity at each change.
    @Test
    func the_size_in_a_toolbar_is_the_one_of_a_segmented_picker() async throws {
        let state = Labels()
        let control = ToolbarWindow(content: ControlInToolbar(state: state))
        let picker = ToolbarWindow(content: PickerInToolbar(state: state))
        defer {
            control.window.close()
            picker.window.close()
        }
        for labels in [["1", "2"], ["1", "2", "3"], ["1", "2", "3", "4", "⋯"], ["⋯", "10", "11", "12", "⋯"], ["1", "2"]] {
            state.labels = labels
            var sizes: (control: NSSize?, picker: NSSize?)
            for _ in 0 ..< 200 {
                try await Task.sleep(for: .milliseconds(10))
                sizes = (control.itemSize(labels), picker.itemSize(labels))
                if let size = sizes.control, size == sizes.picker { break }
            }
            #expect(try #require(sizes.control) == #require(sizes.picker), "\(labels)")
        }
    }

    /// The look is the one of a SwiftUI segmented picker.
    @Test
    func the_size_is_the_one_of_a_segmented_picker() throws {
        for labels in [["1", "2"], ["1", "2", "3", "4", "⋯"], ["⋯", "10", "11", "12", "⋯"]] {
            let picker = NSHostingView(rootView: Picker("Tab", selection: .constant(0)) {
                ForEach(labels.indices, id: \.self) { Text(labels[$0]).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize())
            let control = try Host().show(labels, selected: 0)
            #expect(abs(control.frame.width - picker.fittingSize.width) <= 1)
            #expect(abs(control.frame.height - picker.fittingSize.height) <= 1)
        }
    }

    @Test
    func a_click_gives_the_index_of_the_segment() throws {
        let host = Host()
        let control = try host.show(["1", "2", "3"], selected: 0)
        control.selectedSegment = 2
        #expect(control.sendAction(control.action, to: control.target))
        #expect(host.picked == [2])
    }

    @Test
    func no_shown_tab_selects_no_segment() throws {
        #expect(try Host().show(["1", "2"], selected: nil).selectedSegment == -1)
    }

    /// The toolbar item over a project with `count` tabs, in the key window.
    private func makeItem(count: Int) throws -> (
        state: AppState, windowState: WindowState, project: Project, window: NSWindow, item: NSView
    ) {
        let state = TestModel.appState()
        let project = TestModel.project(state)
        while state.model.tabs(of: project.id).count < count {
            state.createTab(projectID: project.id, projectPath: project.path)
        }
        let window = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let windowState = state.canonicalWindowState(for: window, proposed: WindowState(activeProjectID: project.id))
        state.noteKeyWindow(windowState)
        let item = NSHostingView(rootView: TabSwitcherToolbarItem().environment(state))
        item.frame.size = NSSize(width: 400, height: 50)
        item.layoutSubtreeIfNeeded()
        return (state, windowState, project, window, item)
    }

    @Test
    func the_toolbar_item_keeps_its_control_at_a_switch_of_tabs() async throws {
        let (state, _, project, window, item) = try makeItem(count: 6)
        defer { window.close() }
        let tabs = state.model.tabs(of: project.id)
        state.selectTab(tabs[0].id, projectID: project.id)
        try await waitForLabels(["1", "2", "3", "4", "⋯"], in: item)
        let first = try #require(Host.control(in: item))

        state.selectTab(tabs[5].id, projectID: project.id)
        try await waitForLabels(["⋯", "3", "4", "5", "6"], in: item)
        #expect(Host.control(in: item) === first)
        #expect(first.selectedSegment == 4)
    }

    /// On the project screen, the segment of the tab behind it is selected,
    /// and a click on it goes back to the tab.
    @Test
    func a_click_on_the_selected_segment_ends_the_project_screen() throws {
        let (state, windowState, project, window, item) = try makeItem(count: 2)
        defer { window.close() }
        state.showProjectScreen(project, in: windowState)
        #expect(windowState.showsProjectScreen)
        item.layoutSubtreeIfNeeded()

        let control = try #require(Host.control(in: item))
        #expect(control.sendAction(control.action, to: control.target))
        #expect(!windowState.showsProjectScreen)
    }

    private func waitForLabels(_ expected: [String], in item: NSView) async throws {
        for _ in 0 ..< 200 {
            item.layoutSubtreeIfNeeded()
            if let control = Host.control(in: item), labels(of: control) == expected { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(Host.control(in: item).map(labels) == expected)
    }
}

@MainActor @Observable
private final class Labels {
    var labels = ["1", "2"]
}

private struct ControlInToolbar: View {
    let state: Labels

    var body: some View {
        Color.clear.frame(width: 700, height: 200).toolbar {
            ToolbarItem(placement: .primaryAction) {
                TabSegmentedControl(labels: state.labels, selected: 0) { _ in }.fixedSize()
            }
        }
    }
}

private struct PickerInToolbar: View {
    let state: Labels

    var body: some View {
        Color.clear.frame(width: 700, height: 200).toolbar {
            ToolbarItem(placement: .primaryAction) {
                Picker("Tab", selection: .constant(0)) {
                    ForEach(Array(state.labels.enumerated()), id: \.offset) { Text($1).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().id(state.labels)
            }
        }
    }
}

/// A window with the toolbar of a SwiftUI view, off the screen with alpha 0.
@MainActor
private struct ToolbarWindow {
    let window: NSWindow

    init(content: some View) {
        let controller = NSHostingController(rootView: content)
        controller.sceneBridgingOptions = [.toolbars]
        window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.styleMask = [.titled]
        window.toolbarStyle = .unified
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderBack(nil)
    }

    /// The size of the toolbar item, when its control has these labels.
    func itemSize(_ labels: [String]) -> NSSize? {
        window.layoutIfNeeded()
        for view in (window.toolbar?.items ?? []).compactMap(\.view) {
            guard let control = Self.control(in: view) else { continue }
            let shown = (0 ..< control.segmentCount).map { control.label(forSegment: $0) }
            return shown == labels ? view.frame.size : nil
        }
        return nil
    }

    private static func control(in view: NSView) -> NSSegmentedControl? {
        (view as? NSSegmentedControl) ?? view.subviews.lazy.compactMap { control(in: $0) }.first
    }
}
