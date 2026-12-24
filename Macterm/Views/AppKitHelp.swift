import AppKit
import SwiftUI

extension View {
    /// A help text that AppKit shows, in place of SwiftUI's `.help` (issue 1198).
    ///
    /// With the app's tooltip delay (350 ms, `MactermApp.init`), SwiftUI did not show
    /// a `.help` text on some views when the pointer came onto them from inside the
    /// window: AppKit never ordered the tooltip window in. An AppKit `toolTip` on a
    /// view over the same bounds shows. Use this modifier where a VM test finds that
    /// a `.help` text does not show (`Macterm/Views/AGENTS.md` lists them). Keep
    /// `.help` everywhere else.
    ///
    /// The view over the text takes no clicks, so a button, a text selection or a
    /// menu under it works as before. The text is also the accessibility hint, as
    /// with `.help`.
    func appKitHelp(_ text: String) -> some View {
        overlay(AppKitHelpArea(text: text).accessibilityHidden(true))
            .accessibilityHint(Text(verbatim: text))
    }
}

/// The view of `View.appKitHelp(_:)`: it carries the `toolTip`, and gives every
/// click to the views under it.
struct AppKitHelpArea: NSViewRepresentable {
    let text: String

    func makeNSView(context _: Context) -> AppKitHelpView {
        let view = AppKitHelpView()
        view.help = text
        return view
    }

    func updateNSView(_ view: AppKitHelpView, context _: Context) {
        view.help = text
    }
}

final class AppKitHelpView: NSView {
    /// The `toolTip` of the view. An empty text shows no tooltip.
    var help: String {
        get { toolTip ?? "" }
        set {
            let tip = newValue.isEmpty ? nil : newValue
            if toolTip != tip { toolTip = tip }
        }
    }

    /// Transparent to the mouse: the views under it get the clicks.
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// The view that `appKitHelp` modifies gives the hint to VoiceOver.
    override func isAccessibilityElement() -> Bool {
        false
    }
}
