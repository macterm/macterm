import AppKit
import os
import SwiftUI

private let logger = Logger(subsystem: appBundleID, category: "SidebarFooterAccessory")

/// The sidebar's footer as a bottom accessory of the sidebar's split view
/// item (design 016, ui-review 0799).
///
/// A SwiftUI `safeAreaBar` gives its scroll edge effect (the blur and the
/// line at the top of the footer) only to a SwiftUI scroll view, such as
/// the `List` that the sidebar had before. Our outline view's
/// `NSScrollView` is not one, so its rows drew through the footer. AppKit
/// gives the same edge effect to the scroll views of a split view item
/// through the item's accessory
/// (`NSSplitViewItemAccessoryViewController.preferredScrollEdgeEffectStyle`).
/// The accessory also adds its height to the item's safe area, so the last
/// row scrolls fully above the footer.
///
/// The style follows the rows (ui-review 0809, `edgeStyle(hasRowsUnder:)`).
/// The old `List` showed its line only while rows were under the footer,
/// in a key window, and always in a window that is not key. AppKit's hard
/// style always draws the line, and its soft style blurs the rows under
/// the footer less than the `List` did. Both styles look the same when no
/// row is under the footer, except for the line. So the accessory is hard
/// while rows are under the footer, and soft while none are: AppKit's soft
/// edge then hides the line in a key window and shows it in a window that
/// is not key, as the `List` did. Before macOS 26.1 AppKit has no style to
/// set, so the accessory keeps AppKit's default.
///
/// The overlay sidebar has no accessory: its rows end at the SwiftUI bar
/// (`SidebarContent.rowsEndAtFooter`, issue 0938).
///
/// The probe goes in the background of the outline view. It finds the
/// split view item that holds it: the window's sidebar item. When it finds
/// no item, `isInstalled` becomes false and the sidebar draws the SwiftUI
/// bar (fail closed). `isInstalled` is nil until the probe is in a window,
/// and the sidebar then draws neither. SwiftUI takes the probe out of its
/// window for a moment while it lays out the sidebar, and puts it back.
/// Then the accessory stays and the probe reports nothing. So no frame has
/// two buttons (issue 1325).
@available(macOS 26.0, *)
struct SidebarFooterAccessory: NSViewRepresentable {
    /// The space that the accessory itself puts around its view. Measured
    /// on macOS 27.3: 10 pt at each side and 9 pt above and below.
    static let margins = EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10)

    /// The footer's padding in the accessory, so that the button and the
    /// line at the top of the footer are where the SwiftUI bar puts them.
    static let footerPadding = EdgeInsets(
        top: SidebarFooter.barPadding.top - margins.top,
        leading: SidebarFooter.barPadding.leading - margins.leading,
        bottom: SidebarFooter.barPadding.bottom - margins.bottom,
        trailing: SidebarFooter.barPadding.trailing - margins.trailing
    )

    /// True when a row is under the footer: the rows go on below the
    /// bottom of the visible area, less the footer's inset. `visibleBottom`
    /// is the bottom of the clip view's bounds in the rows' (flipped)
    /// coordinates. Half a point of slack for a fractional scroll position.
    static func hasRowsUnder(documentHeight: CGFloat, visibleBottom: CGFloat, bottomInset: CGFloat) -> Bool {
        documentHeight > visibleBottom - bottomInset + 0.5
    }

    /// The edge style of the footer: hard, with its line, while rows are
    /// under the footer, and soft while none are (ui-review 0809).
    @available(macOS 26.1, *)
    static func edgeStyle(hasRowsUnder: Bool) -> NSScrollEdgeEffectStyle {
        hasRowsUnder ? .hard : .soft
    }

    let footer: AnyView
    /// False in the overlay sidebar, which keeps the SwiftUI bar.
    let isOn: Bool
    @Binding var isInstalled: Bool?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onWindowChange = { [weak coordinator = context.coordinator] in coordinator?.refresh() }
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) {
        context.coordinator.update(view: view, footer: footer, isOn: isOn, isInstalled: $isInstalled)
    }

    static func dismantleNSView(_: ProbeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    /// Transparent to the mouse: it only finds the split view item.
    final class ProbeView: NSView {
        var onWindowChange: (() -> Void)?

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindowChange?()
        }
    }

    @MainActor
    final class Coordinator {
        private weak var view: ProbeView?
        private weak var item: NSSplitViewItem?
        private var accessory: NSSplitViewItemAccessoryViewController?
        private var host: NSHostingView<AnyView>?
        private weak var scroll: NSScrollView?
        private var observers: [NSObjectProtocol] = []
        private var footer = AnyView(EmptyView())
        private var isOn = false
        private var isInstalled: Binding<Bool?>?

        func update(view: ProbeView, footer: AnyView, isOn: Bool, isInstalled: Binding<Bool?>) {
            self.view = view
            self.footer = footer
            self.isOn = isOn
            self.isInstalled = isInstalled
            refresh()
        }

        func refresh() {
            guard isOn else {
                detach()
                return
            }
            guard let view, view.window != nil else { return }
            guard let item = Self.item(holding: view) else {
                detach()
                return
            }
            if let host, self.item === item {
                host.rootView = footer
            } else {
                detach(reports: false)
                install(in: item)
            }
            followRows(in: item)
            report(true)
        }

        /// Removes the accessory. `reports` is false when the accessory goes
        /// in again at once: a report of false then would draw the bar for a
        /// frame.
        func detach(reports: Bool = true) {
            stopFollowing()
            if let accessory, let item,
               let index = item.bottomAlignedAccessoryViewControllers.firstIndex(of: accessory)
            {
                item.removeBottomAlignedAccessoryViewController(at: index)
            }
            accessory = nil
            host = nil
            item = nil
            if reports { report(false) }
        }

        private func install(in item: NSSplitViewItem) {
            let host = NSHostingView(rootView: footer)
            let accessory = NSSplitViewItemAccessoryViewController()
            accessory.view = host
            item.addBottomAlignedAccessoryViewController(accessory)
            self.host = host
            self.accessory = accessory
            self.item = item
            logger.debug("footer in the sidebar's bottom accessory")
        }

        /// Follows the outline view's scroll position and rows, and sets
        /// the edge style from them. The scroll view can come after the
        /// probe, so each refresh looks for it again until it is found.
        private func followRows(in item: NSSplitViewItem) {
            guard scroll == nil,
                  let scroll = Self.outlineScrollView(in: item.viewController.view)
            else {
                updateEdgeStyle()
                return
            }
            self.scroll = scroll
            let clip = scroll.contentView
            clip.postsBoundsChangedNotifications = true
            clip.postsFrameChangedNotifications = true
            let center = NotificationCenter.default
            let names: [(Notification.Name, NSView?)] = [
                (NSView.boundsDidChangeNotification, clip),
                (NSView.frameDidChangeNotification, clip),
                (NSView.frameDidChangeNotification, scroll.documentView),
            ]
            for (name, object) in names {
                guard let object else { continue }
                observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updateEdgeStyle() }
                })
            }
            updateEdgeStyle()
        }

        private func stopFollowing() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers = []
            scroll = nil
        }

        private func updateEdgeStyle() {
            guard #available(macOS 26.1, *), let accessory else { return }
            var hasRowsUnder = true
            if let scroll, let document = scroll.documentView {
                hasRowsUnder = SidebarFooterAccessory.hasRowsUnder(
                    documentHeight: document.frame.height,
                    visibleBottom: scroll.contentView.bounds.maxY,
                    bottomInset: scroll.contentInsets.bottom
                )
            }
            let style = SidebarFooterAccessory.edgeStyle(hasRowsUnder: hasRowsUnder)
            if accessory.preferredScrollEdgeEffectStyle != style {
                accessory.preferredScrollEdgeEffectStyle = style
            }
        }

        /// A state change from inside a view update is not allowed, so the
        /// sidebar learns it on the next turn of the run loop.
        private func report(_ installed: Bool) {
            guard let binding = isInstalled else { return }
            DispatchQueue.main.async {
                if binding.wrappedValue != installed { binding.wrappedValue = installed }
            }
        }

        /// The item of the nearest split view controller above `view` that
        /// holds `view`: the window's sidebar item. Nil when no such item
        /// holds it, or when the view is in no window.
        static func item(holding view: NSView) -> NSSplitViewItem? {
            guard view.window != nil else { return nil }
            var ancestor = view.superview
            while let current = ancestor {
                if let controller = (current as? NSSplitView)?.owningSplitViewController {
                    return controller.splitViewItems.first { view.isDescendant(of: $0.viewController.view) }
                }
                ancestor = current.superview
            }
            return nil
        }

        /// The outline view's scroll view (`SidebarOutline.scrollViewID`).
        private static func outlineScrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.identifier == SidebarOutline.scrollViewID {
                return scroll
            }
            for subview in view.subviews {
                if let scroll = outlineScrollView(in: subview) { return scroll }
            }
            return nil
        }
    }
}
