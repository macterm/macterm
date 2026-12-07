import AppKit
import os
import SwiftUI

private let logger = Logger(subsystem: appBundleID, category: "SidebarFooterAccessory")

/// The sidebar's footer as a bottom accessory of the sidebar's split view
/// item, for our own outline view (design 016, ui-review 0799).
///
/// A SwiftUI `safeAreaBar` gives its scroll edge effect (the blur and the
/// line at the top of the footer) only to a SwiftUI scroll view. The
/// `List` is one; our outline view's `NSScrollView` is not, so its rows
/// drew through the footer. AppKit gives the same edge effect to the
/// scroll views of a split view item through the item's accessory
/// (`NSSplitViewItemAccessoryViewController.preferredScrollEdgeEffectStyle`).
/// The accessory also adds its height to the item's safe area, so the last
/// row scrolls fully above the footer.
///
/// The style follows the rows (ui-review 0809, `edgeStyle(hasRowsUnder:)`).
/// The `List` shows its line only while rows are under the footer, in a key
/// window, and always in a window that is not key. AppKit's hard style
/// always draws the line, and its soft style blurs the rows under the
/// footer less than the `List` does. Both styles look the same when no row
/// is under the footer, except for the line. So the accessory is hard while
/// rows are under the footer, and soft while none are: AppKit's soft edge
/// then hides the line in a key window and shows it in a window that is
/// not key, as the `List` does.
///
/// The probe goes in the background of the outline view. It finds the
/// sidebar item of its window, and only an item that holds the probe: the
/// overlay sidebar is not in that item, so it keeps the SwiftUI bar. When
/// it finds no item, `isInstalled` stays false and the sidebar draws the
/// SwiftUI bar (fail closed).
@available(macOS 26.0, *)
struct SidebarFooterAccessory: NSViewRepresentable {
    /// The space that the accessory itself puts around its view. Measured
    /// on macOS 27.3: 10 pt at each side and 9 pt above and below.
    static let margins = EdgeInsets(top: 9, leading: 10, bottom: 9, trailing: 10)

    /// The footer's padding in the accessory, so that the button and the
    /// line at the top of the footer are where the `List`'s bar puts them.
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

    let footer: AnyView
    /// False when the user hides the New Project button.
    let isOn: Bool
    @Binding var isInstalled: Bool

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
        private var isInstalled: Binding<Bool>?

        func update(view: ProbeView, footer: AnyView, isOn: Bool, isInstalled: Binding<Bool>) {
            self.view = view
            self.footer = footer
            self.isOn = isOn
            self.isInstalled = isInstalled
            refresh()
        }

        func refresh() {
            guard isOn, let view, let item = Self.sidebarItem(holding: view) else {
                detach()
                return
            }
            if let host, self.item === item {
                host.rootView = footer
            } else {
                detach()
                install(in: item)
            }
            followRows(in: item)
            report(true)
        }

        func detach() {
            stopFollowing()
            if let accessory, let item,
               let index = item.bottomAlignedAccessoryViewControllers.firstIndex(of: accessory)
            {
                item.removeBottomAlignedAccessoryViewController(at: index)
            }
            accessory = nil
            host = nil
            item = nil
            report(false)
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
            let style: NSScrollEdgeEffectStyle = hasRowsUnder ? .hard : .soft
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

        /// The sidebar item of the window's split view, when it holds `view`.
        private static func sidebarItem(holding view: NSView) -> NSSplitViewItem? {
            guard let split = view.window?.contentView?.firstSplitView,
                  let item = split.owningSplitViewController?.splitViewItems.first,
                  item.behavior == .sidebar,
                  view.isDescendant(of: item.viewController.view)
            else { return nil }
            return item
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
