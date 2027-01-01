import AppKit

/// An accessibility element of a SwiftUI view.
struct AccessibilityElement {
    let role: String
    let text: String
    let frame: NSRect
}

extension NSView {
    /// The accessibility elements in the view, in their order. SwiftUI makes
    /// them only while an assistive app runs, which the environment value
    /// `accessibilityEnabled` says for one view.
    var accessibilityElements: [AccessibilityElement] {
        /// SwiftUI's elements answer the selectors, but do not have the
        /// protocol of AppKit.
        func get(_ name: String, of element: NSObject) -> Any? {
            element.responds(to: Selector(name)) ? element.value(forKey: name) : nil
        }
        func children(of element: NSObject) -> [AccessibilityElement] {
            (get("accessibilityChildren", of: element) as? [NSObject] ?? []).flatMap { child in
                [AccessibilityElement(
                    role: get("accessibilityRole", of: child) as? String ?? "",
                    text: (get("accessibilityLabel", of: child) ?? get("accessibilityValue", of: child)) as? String ?? "",
                    frame: (get("accessibilityFrame", of: child) as? NSValue)?.rectValue ?? .zero
                )] + children(of: child)
            }
        }
        return children(of: self)
    }
}
