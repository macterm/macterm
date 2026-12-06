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
/// drew through the footer. AppKit gives the same hard edge effect to the
/// scroll views of a split view item through the item's accessory
/// (`NSSplitViewItemAccessoryViewController.preferredScrollEdgeEffectStyle`).
/// The accessory also adds its height to the item's safe area, so the last
/// row scrolls fully above the footer.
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
            report(true)
        }

        func detach() {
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
            if #available(macOS 26.1, *) {
                accessory.preferredScrollEdgeEffectStyle = .hard
            }
            item.addBottomAlignedAccessoryViewController(accessory)
            self.host = host
            self.accessory = accessory
            self.item = item
            logger.debug("footer in the sidebar's bottom accessory")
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
    }
}
