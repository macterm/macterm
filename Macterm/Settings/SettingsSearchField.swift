import AppKit
import SwiftUI

/// AppKit's search field for a Settings list (saved passwords, keybinds,
/// extensions) and for the search of Settings — SwiftUI has no standalone one on macOS outside
/// `.searchable`, which would put it in the Settings window's toolbar.
/// Every one is a `.large` control, for room around its text; a picker
/// beside one takes `.large` too, so the two line up. The size goes through
/// SwiftUI's environment: SwiftUI sets a hosted control's `controlSize` from
/// it, over any size that `makeNSView` sets.
struct SettingsSearchField: View {
    @Binding var text: String
    let prompt: LocalizedStringResource
    /// Only the field of the sidebar has them.
    var keys: SearchFieldKeys?

    var body: some View {
        NativeSearchField(text: $text, prompt: prompt, keys: keys)
            .controlSize(.large)
    }
}

/// What the keys of a search field do for the list under it, while the
/// focus stays in the field. Command-F puts the focus in such a field.
struct SearchFieldKeys {
    /// The Up (-1) and Down (1) Arrow keys.
    let move: (Int) -> Void
    /// Return.
    let submit: () -> Void
    /// Escape in an empty field. With text in the field, it clears the text.
    let leave: () -> Void
    /// The window of the field closed. SwiftUI keeps the state of a closed
    /// Settings window.
    let windowClosed: () -> Void
}

private struct NativeSearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: LocalizedStringResource
    let keys: SearchFieldKeys?

    func makeNSView(context: Context) -> NSSearchField {
        let field = keys == nil ? NSSearchField() : SidebarSearchField()
        field.placeholderString = String(localized: prompt)
        field.sendsSearchStringImmediately = true
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.keys = keys
        (field as? SidebarSearchField)?.windowClosed = keys?.windowClosed
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        var keys: SearchFieldKeys?

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }

        func control(_: NSControl, textView _: NSTextView, doCommandBy command: Selector) -> Bool {
            guard let keys else { return false }
            switch command {
            case #selector(NSResponder.moveUp): keys.move(-1)
            case #selector(NSResponder.moveDown): keys.move(1)
            case #selector(NSResponder.insertNewline): keys.submit()
            case #selector(NSResponder.cancelOperation) where text.wrappedValue.isEmpty: keys.leave()
            default: return false
            }
            return true
        }
    }
}

/// Takes the focus at Command-F in its window, and tells when the window
/// closes.
private final class SidebarSearchField: NSSearchField {
    var windowClosed: (() -> Void)?

    private var closeObserver: NSObjectProtocol?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        closeObserver = newWindow.map { window in
            NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowWillClose() }
            }
        }
    }

    private func windowWillClose() {
        // The next open starts with the focus where it always is.
        if currentEditor() != nil { window?.makeFirstResponder(nil) }
        windowClosed?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers == .command, event.characters?.lowercased() == "f" else { return super.performKeyEquivalent(with: event) }
        selectText(nil)
        return true
    }
}
