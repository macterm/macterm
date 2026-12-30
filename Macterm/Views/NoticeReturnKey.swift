import AppKit
import SwiftUI

/// Return closes a notice, as Escape does.
///
/// SwiftUI gives the one button of an alert one key: Escape with the `.cancel`
/// role, or Return with no role. The notices keep the role, and while one
/// shows, Return presses its button.
private struct NoticeReturnKey: ViewModifier {
    let isShown: Bool
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onChange(of: isShown, initial: true) { _, shown in monitorReturn(shown) }
            .onDisappear { monitorReturn(false) }
    }

    private func monitorReturn(_ on: Bool) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard on else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Only a sheet with one button, and that one on Escape, is a
            // notice. A held or a modified Return presses nothing.
            guard case .return = AlertKeys.Key(event), !event.isARepeat,
                  event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]),
                  let sheet = event.window, sheet.sheetParent != nil
            else { return event }
            let buttons = Self.buttons(in: sheet.contentView)
            guard buttons.count == 1, buttons[0].keyEquivalent == "\u{1b}" else { return event }
            buttons[0].performClick(nil)
            return nil
        }
    }

    private static func buttons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        if let button = view as? NSButton { return button.isHidden ? [] : [button] }
        return view.subviews.flatMap { buttons(in: $0) }
    }
}

extension View {
    /// For the view that has an `.alert` with only an OK button.
    func returnClosesNotice(_ isShown: Bool) -> some View {
        modifier(NoticeReturnKey(isShown: isShown))
    }
}
