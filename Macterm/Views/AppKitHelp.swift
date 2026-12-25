import AppKit
import SwiftUI

extension View {
    /// A help text that AppKit shows. Macterm uses it in place of SwiftUI's `.help`
    /// (issue 1198); the SwiftLint rule `no_swiftui_help` refuses `.help(`.
    ///
    /// With the app's tooltip delay (350 ms, `MactermApp.init`), SwiftUI's `.help`
    /// did not show when the pointer came onto a view from inside the window: AppKit
    /// never ordered the tooltip window in. In the macOS VM, with the pointer in
    /// 4 pt steps, it showed at 0 of 20 tries on the folder line of the project
    /// card, and at 0 of 5 on the icon of a sidebar tab, the remove and add buttons
    /// of Edit Cards, and three controls of Settings. Only the New Tab button of a
    /// project row showed it (5 of 5). An AppKit `toolTip` on a view over the same
    /// bounds showed at 20 of 20 tries.
    ///
    /// The view over the content takes no clicks, drags or right-clicks, so a
    /// button, a text selection, a drag or a menu under it works as before. The
    /// text is also the accessibility hint, as with `.help`. An empty text adds no
    /// view, so a control that is hidden can pass an empty text and show no help.
    /// The drag image of a sidebar row leaves the view out
    /// (`HiddenInSidebarDragImage`): `ImageRenderer` draws a native view as a
    /// yellow box (UI review 1218).
    ///
    /// A string literal is localized, as with `.help` and `Text`. A `String` value
    /// goes to `appKitHelp(verbatim:)`. That overload has a label, because Swift
    /// gives a literal to an unlabeled `String` overload, and the literal is then
    /// not localized.
    func appKitHelp(_ text: LocalizedStringResource) -> some View {
        modifier(AppKitHelp(text: String(localized: text)))
    }

    /// A help text that is already a string: a path, a name, or a `String` that
    /// `String(localized:)` made. It shows as it is.
    func appKitHelp(verbatim text: String) -> some View {
        modifier(AppKitHelp(text: text))
    }
}

/// The modifier of `View.appKitHelp(_:)`.
struct AppKitHelp: ViewModifier {
    let text: String

    func body(content: Content) -> some View {
        content
            .overlay {
                if !text.isEmpty {
                    // A drag image draws a native view as a yellow box.
                    HiddenInSidebarDragImage {
                        AppKitHelpArea(text: text).accessibilityHidden(true)
                    }
                }
            }
            .accessibilityHint(Text(verbatim: text))
    }
}

/// The view of `View.appKitHelp(_:)`: it carries the `toolTip`, and gives every
/// mouse event to the views under it.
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

    /// Transparent to the mouse: the views under it get the clicks, the drags
    /// and the right-clicks.
    override func hitTest(_: NSPoint) -> NSView? {
        nil
    }

    /// The view that `appKitHelp` modifies gives the hint to VoiceOver.
    override func isAccessibilityElement() -> Bool {
        false
    }
}
