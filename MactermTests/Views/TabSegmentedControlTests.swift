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

        private static func control(in view: NSView) -> NSSegmentedControl? {
            (view as? NSSegmentedControl) ?? view.subviews.lazy.compactMap { control(in: $0) }.first
        }
    }

    private func labels(of control: NSSegmentedControl) -> [String?] {
        (0 ..< control.segmentCount).map { control.label(forSegment: $0) }
    }

    /// Issue 1606: a new control at a switch of tabs took longer than the rest
    /// of the switch.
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
}
