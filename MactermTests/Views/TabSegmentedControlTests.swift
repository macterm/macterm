

    /// The look is the one of a SwiftUI segmented picker.
    @Test
    func the_size_is_the_one_of_a_segmented_picker() throws {
        for labels in [["1", "2"], ["1", "2", "3", "4", "⋯"], ["⋯", "10", "11", "12", "⋯"]] {
            let picker = NSHostingView(rootView: Picker("Tab", selection: .constant(0)) {
                ForEach(labels.indices, id: \.self) { Text(labels[$0]).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize())
            let control = try Host().show(labels, selected: 0)
            #expect(abs(control.intrinsicContentSize.width - picker.fittingSize.width) < 1)
            #expect(abs(control.intrinsicContentSize.height - picker.fittingSize.height) < 1)
        }
    }
}
