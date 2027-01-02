import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The panes of the settings window. Titles are the user-visible sidebar
/// labels — Title Case, matching the macOS convention the rest of the app's
/// menus follow. The raw value is an identifier; `title` is the label in the
/// user's language. `groups` has their order in the sidebar.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general = "General"
    case updates = "Updates"
    case appearance = "Appearance"
    case animations = "Animations"
    case quickTerminal = "Quick Terminal"
    case widgets = "Widgets"
    case keymaps = "Keymaps"
    case passwords = "Password Manager"
    case extensions = "Extensions"
    case intelligence = "Intelligence"

    var id: String { rawValue }

    /// The groups of the sidebar, in order, with a gap between them and no
    /// header, as in System Settings. Each pane is in one group.
    /// The groups and their order are Ethan's (issue 1607). Where
    /// Intelligence is not listed, its group starts with Quick Terminal.
    static let groups: [[SettingsPane]] = [
        [.general, .appearance, .animations],
        [.intelligence, .quickTerminal, .widgets, .passwords],
        [.extensions, .keymaps, .updates],
    ]

    /// The groups with the panes that this Mac lists. A group with none is
    /// left out, so it makes no gap.
    static var visibleGroups: [[SettingsPane]] {
        groups.map { $0.filter(\.isVisible) }.filter { !$0.isEmpty }
    }

    /// The panes that this Mac lists, in sidebar order.
    static var visible: [SettingsPane] { visibleGroups.flatMap(\.self) }

    /// Intelligence is macOS 26 and later only: every feature in it needs
    /// that system.
    var isVisible: Bool {
        self != .intelligence || ProjectMemory.isSupported
    }

    var title: String { String(localized: titleResource) }

    var titleResource: LocalizedStringResource {
        switch self {
        case .general: LocalizedStringResource("General", comment: "Settings pane")
        case .appearance: LocalizedStringResource("Appearance", comment: "Settings pane")
        case .animations: LocalizedStringResource("Animations", comment: "Settings pane")
        case .intelligence: LocalizedStringResource("Intelligence", comment: "Settings pane")
        case .quickTerminal: LocalizedStringResource("Quick Terminal", comment: "Settings pane")
        case .widgets: LocalizedStringResource("Widgets", comment: "Settings pane")
        case .passwords: LocalizedStringResource("Password Manager", comment: "Settings pane")
        case .extensions: LocalizedStringResource("Extensions", comment: "Settings pane")
        case .keymaps: LocalizedStringResource("Keymaps", comment: "Settings pane")
        case .updates: LocalizedStringResource("Updates", comment: "Settings pane")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintpalette"
        case .animations: "wand.and.sparkles"
        case .intelligence: "apple.intelligence"
        case .quickTerminal: "rectangle.bottomthird.inset.filled"
        case .widgets: "widget.small"
        case .keymaps: "keyboard"
        case .extensions: "puzzlepiece.extension"
        case .passwords: "key"
        case .updates: "arrow.triangle.2.circlepath"
        }
    }
}

/// Sidebar-style preferences window, mirroring the macOS System Settings
/// shape: a source list of panes on the left, the selected pane's `Form` on
/// the right. `NavigationSplitView` is the native container — it also places
/// the pane title over the detail column, which nothing else does (see
/// `PinnedSidebar`).
struct SettingsView: View {
    @State private var navigation: SettingsNavigation

    init(navigation: SettingsNavigation = SettingsNavigation()) {
        _navigation = State(initialValue: navigation)
    }

    /// Sidebar width — the names of the panes are short, and a result has two lines, so there's nothing to
    /// gain from resizing it, and dragging it narrow just truncates them.
    static let sidebarWidth: CGFloat = 190

    /// Floor for the content column — enough for the widest pane's controls
    /// (the Keymaps rows) without horizontal clipping.
    static let detailMinWidth: CGFloat = 440

    static let windowMinHeight: CGFloat = 520

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            SettingsSidebar(navigation: navigation)
                .navigationSplitViewColumnWidth(Self.sidebarWidth)
                .hidingSidebarToggle()
        } detail: {
            SettingsPaneView(pane: navigation.pane)
                .formStyle(.grouped)
                .navigationTitle(navigation.pane.title)
                .frame(minWidth: Self.detailMinWidth)
        }
        .environment(navigation)
        // The search needs the answer also while another pane shows. The user
        // gives the permission in System Settings, so it can only change while
        // this app is inactive.
        .task { await NotificationStatus.shared.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await NotificationStatus.shared.refresh() }
        }
        .background(PinnedSidebar(width: Self.sidebarWidth))
        .frame(
            minWidth: Self.sidebarWidth + Self.detailMinWidth,
            idealWidth: Self.sidebarWidth + Self.detailMinWidth,
            minHeight: Self.windowMinHeight,
            idealHeight: 600
        )
    }
}

/// The form of `pane`. The style of the form comes from the view around it.
struct SettingsPaneView: View {
    let pane: SettingsPane

    var body: some View {
        switch pane {
        case .general: GeneralSettings()
        case .appearance: AppearanceSettings()
        case .animations: AnimationsSettings()
        case .intelligence: IntelligenceSettings()
        case .quickTerminal: QuickTerminalSettings()
        case .widgets: WidgetsSettings()
        case .keymaps: KeymapSettings()
        case .extensions: ExtensionsSettings()
        case .passwords: PasswordsSettings()
        case .updates: UpdatesSettings()
        }
    }
}

// MARK: - Pinned sidebar + window chrome

/// Fixes the sidebar's width, stops it collapsing, and applies the main
/// window's titlebar chrome.
///
/// None of this is expressible in SwiftUI: `navigationSplitViewColumnWidth`
/// and `columnVisibility` are documented *preferences* the framework may
/// override ("SwiftUI may use a different width for your column"). The
/// properties that bind live on `NSSplitViewItem`, reached through the
/// `NSSplitViewController` SwiftUI builds.
///
/// Finding that controller is the trick: it's not in this probe's responder
/// chain (the probe sits in a `.background`, a sibling subtree) and not a child
/// of the window's root view controller. It *owns* the split view, so the route
/// is a view-tree walk down to the `NSSplitView`, then a responder walk up.
/// Replacing the split view's delegate is not an option — AppKit raises
/// "a SplitView managed by a SplitViewController cannot have its delegate
/// modified" and the app dies.
///
/// The pin is re-applied from two notifications, not just SwiftUI updates.
/// `NSWindow.didResizeNotification` covers a window resize. The important one
/// is `NSSplitView.didResizeSubviewsNotification`, which covers a **divider
/// drag** — dragging never resizes the window, so without it a drag to the far
/// left collapsed the sidebar to zero and nothing put it back. SwiftUI's split
/// view controller can collapse the column from its own state even with
/// `canCollapse` false, so restoring it there is the backstop.
///
/// **Why a shield rather than constraints alone.** The constraints above do
/// lock the column — with every re-assert disabled, drags left, right, and past
/// the window edge all left it at exactly its pinned width. But they don't
/// *stay* applied: SwiftUI re-applies its own column metrics on events we can't
/// enumerate (a window move fires neither a resize nor an `updateNSView`), and
/// once it does the drag affordance returns and the column can collapse until
/// the next re-assert. Observed directly: no handle on a freshly opened window,
/// handle back after moving the window or switching panes, and a collapsed
/// sidebar springing back on the next focus change.
///
/// `DividerShield` doesn't depend on any of that — it sits over the divider and
/// takes the mouse before AppKit sees it, so it holds no matter what SwiftUI
/// resets underneath. The constraints stay as the underlying truth; the shield
/// makes the behavior deterministic.
///
/// Alternatives that don't work: the split view's delegate owns the divider's
/// effective rect, and AppKit raises rather than let a controller-managed
/// delegate be replaced; a plain (non-`.sidebar`) item drops the affordance but
/// moves the pane title off the detail column, and
/// `NSTrackingSeparatorToolbarItem` doesn't move it back — it aligns toolbar
/// item groups, not the window title.
private struct PinnedSidebar: NSViewRepresentable {
    let width: CGFloat

    func makeNSView(context _: Context) -> NSView {
        // Zero-size and hidden: a handle into the hierarchy, never visible
        // chrome.
        let probe = NSView(frame: .zero)
        probe.isHidden = true
        return probe
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // The split view doesn't exist on the first pass; a later update lands
        // once it does. Every call is idempotent.
        DispatchQueue.main.async {
            guard let window = nsView.window else { return }
            SettingsWindowChrome.apply(to: window)
            context.coordinator.pin(window: window, width: width)
        }
    }

    func makeCoordinator() -> Pinner {
        Pinner()
    }

    /// Pairs the resize observer with a removal. Teardown lives here, a
    /// `@MainActor` hook, rather than in `deinit` — which is `nonisolated`
    /// under Swift 6 and can't touch the coordinator's non-Sendable observer
    /// (the same reason `HotkeyCaptureView` tears down this way).
    static func dismantleNSView(_: NSView, coordinator: Pinner) {
        coordinator.tearDown()
    }

    @MainActor
    final class Pinner {
        private var observers: [any NSObjectProtocol] = []
        private var width: CGFloat = 0
        /// Guards the re-assert: un-collapsing inside a resize notification
        /// posts another one, which would recurse.
        private var isReasserting = false

        func pin(window: NSWindow, width: CGFloat) {
            self.width = width
            apply(in: window)
            guard observers.isEmpty else { return }
            let center = NotificationCenter.default
            // A window resize.
            observers.append(center.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] note in
                guard let window = note.object as? NSWindow else { return }
                MainActor.assumeIsolated { self?.apply(in: window) }
            })
            // A divider drag. This is the one that matters for the snap-to-zero:
            // dragging the divider never resizes the WINDOW, so the window
            // notification above doesn't fire and nothing undoes the collapse.
            guard let split = window.contentView?.firstSplitView else { return }
            observers.append(center.addObserver(
                forName: NSSplitView.didResizeSubviewsNotification,
                object: split,
                queue: .main
            ) { [weak self, weak window] _ in
                guard let window else { return }
                MainActor.assumeIsolated { self?.apply(in: window) }
            })
        }

        func tearDown() {
            for observer in observers {
                NotificationCenter.default.removeObserver(observer)
            }
            observers.removeAll()
        }

        private func apply(in window: NSWindow) {
            guard !isReasserting,
                  let split = window.contentView?.firstSplitView,
                  let controller = split.owningSplitViewController,
                  let sidebar = controller.splitViewItems.first
            else { return }
            isReasserting = true
            defer { isReasserting = false }
            // Equal min and max leave no range for a drag to land in, and a
            // high holding priority makes a window resize take width from the
            // detail column instead of this one.
            sidebar.canCollapse = false
            sidebar.minimumThickness = width
            sidebar.maximumThickness = width
            sidebar.holdingPriority = .required
            // Undo a collapse that slipped through anyway. SwiftUI's split view
            // controller can collapse the column from its own state even with
            // `canCollapse` false, so this is the backstop — reached from the
            // divider-drag notification, which is when it actually happens.
            if sidebar.isCollapsed { sidebar.isCollapsed = false }
            // And restore the width if the drag left it anywhere else.
            let current = sidebar.viewController.view.frame.width
            if abs(current - width) > 0.5 {
                split.setPosition(width, ofDividerAt: 0)
            }
            positionShield(over: split)
        }

        /// Keeps an invisible shield over the divider so it shows no resize
        /// cursor and starts no drag — the affordance stock Settings' sidebar
        /// doesn't have either.
        ///
        /// The shield is a sibling of the split view, never a subview:
        /// `NSSplitView` treats its subviews as panes, so adding it there would
        /// create a third column.
        private func positionShield(over split: NSSplitView) {
            guard let host = split.superview else { return }
            let shield = self.shield ?? {
                let view = DividerShield()
                self.shield = view
                return view
            }()
            if shield.superview !== host { host.addSubview(shield) }
            // Cover the divider plus a hair on each side: AppKit's drag region
            // is slightly wider than the drawn hairline.
            let padding: CGFloat = 3
            let dividerInSplit = NSRect(
                x: width,
                y: 0,
                width: max(split.dividerThickness, 1),
                height: split.bounds.height
            )
            shield.frame = host.convert(dividerInSplit, from: split).insetBy(dx: -padding, dy: 0)
            // Stay above the split view so the divider never sees the mouse.
            if host.subviews.last !== shield {
                shield.removeFromSuperview()
                host.addSubview(shield, positioned: .above, relativeTo: nil)
            }
            shield.window?.invalidateCursorRects(for: shield)
        }

        private var shield: DividerShield?
    }
}

/// Invisible cover over the split view's divider. The divider itself can't be
/// made non-interactive — that lives on the split view's delegate, and AppKit
/// forbids replacing a controller-managed one — so the mouse is intercepted
/// before it reaches the divider instead. Drawing nothing, it changes only the
/// cursor and the drag, not the look.
private final class DividerShield: NSView {
    /// Claim every point in bounds, so the divider underneath never receives a
    /// hover or a click.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        return frame.contains(superview.convert(point, from: superview.superview)) ? self : nil
    }

    override func resetCursorRects() {
        // Plain arrow: no resize affordance.
        addCursorRect(bounds, cursor: .arrow)
    }

    // Swallow clicks so no drag ever begins.
    override func mouseDown(with _: NSEvent) {}
    override func mouseDragged(with _: NSEvent) {}
    override func mouseUp(with _: NSEvent) {}
}

/// The main window's titlebar chrome, applied to the settings window so the two
/// match: separator-less, content extending underneath, and an empty unified
/// toolbar. Having a toolbar at all is what makes AppKit lay out the taller
/// titlebar and inset the traffic lights (~23pt, measured identical to the
/// main window; without one they sit at ~16pt).
///
/// The titlebar is never set transparent. A transparent titlebar draws no
/// scroll-edge band, so a scrolled pane's text ran under the pane title.
/// The flag read false again each time the window became key, and this
/// function set it to true again on the next SwiftUI update, so the band came
/// and went (measured on macOS 27).
@MainActor
private enum SettingsWindowChrome {
    static func apply(to window: NSWindow) {
        window.titlebarSeparatorStyle = .none
        window.styleMask.insert(.fullSizeContentView)
        // `.unified`, not `.unifiedCompact` — compact shrinks the titlebar back
        // to its toolbar-less height, losing the spacing the toolbar buys.
        if window.toolbar == nil {
            window.toolbar = NSToolbar(identifier: "SettingsToolbar")
        }
        // Icon-only, matching the main window's locked display mode — the
        // default reserves an extra label row, which reads as unexplained
        // padding under the titlebar.
        window.toolbar?.displayMode = .iconOnly
        window.toolbarStyle = .unified
        // A hard floor at the AppKit level. SwiftUI's `.frame(minWidth:)` is a
        // layout preference the split view can satisfy by collapsing the
        // sidebar instead of refusing to shrink.
        window.minSize = NSSize(
            width: SettingsView.sidebarWidth + SettingsView.detailMinWidth,
            height: SettingsView.windowMinHeight
        )
    }

    /// Makes the titlebar draggable again after a `Slider` drag.
    ///
    /// Once a slider's tracking loop ends, a titlebar drag stops moving this
    /// window — the press reaches `NSThemeFrame` and nothing moves — until
    /// something makes AppKit hand the window server its drag state again: a
    /// click in the content, a pane switch, a programmatic move. `isMovable`
    /// still reads true and the hit test lands on the toolbar throughout, so
    /// nothing readable is wrong; flipping `isMovable` and back is the public
    /// call that re-sends it (measured: the flip restores the drag, attaching
    /// a debugger alone does not). Restores the prior value rather than
    /// assuming true.
    static func refreshWindowDrag(of window: NSWindow) {
        let movable = window.isMovable
        window.isMovable = !movable
        window.isMovable = movable
    }
}

// MARK: - Shared styling

/// Secondary text is plain `Text`, which ignores the `isEnabled` environment
/// that makes native controls draw themselves dimmed inside `.disabled(_:)`
/// scopes — so a description under a disabled control stayed full-strength
/// while the control faded. Reading `\.isEnabled` here (the same value the
/// built-in controls consult) lets the text follow its group's state. It sets
/// the color only: in a control's label, the grouped form gives the font.
struct SettingsDescription: ViewModifier {
    /// The space above a control's description, under its title. A section's
    /// footnote does not get it.
    static let gap: CGFloat = 2

    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isEnabled ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tertiary))
    }
}

/// Primary text that should fade with its `.disabled(_:)` scope. Grouped-form
/// rows draw a control's string-initializer label themselves, outside the
/// control's own disabled rendering — the popup dims, its label doesn't — so
/// controls pass an explicit label `Text` carrying this modifier instead. The
/// label closure evaluates inside the control's scope, where `isEnabled` is
/// already false.
private struct DimsWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
    }
}

extension View {
    /// The description of one control, as System Settings draws it: the
    /// second `Text` of the control's label, which a grouped form shows under
    /// the title, a little lower than the form puts it. It sets the color
    /// and the gap only; the form gives the font.
    func settingsDescription() -> some View {
        modifier(SettingsDescription()).padding(.top, SettingsDescription.gap)
    }

    /// Secondary text in a row that Macterm lays out itself: a section's
    /// footnote, the description in a row with no native subtitle, a status
    /// line. The font of a native subtitle, and its dimmed color.
    func settingsSecondaryText() -> some View {
        font(.subheadline).modifier(SettingsDescription())
    }

    /// Fades primary text to match a disabled control — see `DimsWhenDisabled`.
    func dimsWhenDisabled() -> some View {
        modifier(DimsWhenDisabled())
    }

    @ViewBuilder
    func hidingSidebarToggle() -> some View {
        if #available(macOS 15.0, *) {
            toolbar(removing: .sidebarToggle)
        } else {
            self
        }
    }

    // Drops the sidebar collapse button — there's nothing to reveal when the
    // pane list is the only way to navigate, and the sidebar can't collapse.
    // The API landed in macOS 15; on 14 the pinned `columnVisibility` already
    // makes the button inert, so the older system keeps a harmless no-op
    // control rather than a broken one.
}

/// A number with a field and a stepper, as in System Settings. The field
/// sets the value when the user presses Return or leaves it, clamped to
/// `range`, so a typed value does not reload the config at each key.
private struct SettingsNumberField<Value: Strideable & Comparable, Format: ParseableFormatStyle>: View
    where Format.FormatInput == Value, Format.FormatOutput == String, Value.Stride: ExpressibleByIntegerLiteral
{
    let entry: SettingsEntry
    @Binding var value: Value
    let range: ClosedRange<Value>
    let format: Format

    private var clamped: Binding<Value> {
        Binding(
            get: { value },
            set: { value = min(max($0, range.lowerBound), range.upperBound) }
        )
    }

    var body: some View {
        let title = String(localized: entry.title)
        LabeledContent {
            HStack(spacing: 4) {
                TextField(title, value: clamped, format: format)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 52)
                Stepper(title, value: clamped, in: range, step: 1)
                    .labelsHidden()
            }
        } label: {
            SettingsRowLabel(entry)
        }
        .settingsRow(entry)
    }
}

/// The one shape for a slider row: fixed-width leading label, the track, and
/// a fixed-width trailing readout. Every slider in Settings renders through
/// this so all tracks start and end at the same x, across rows *and* panes —
/// per-row label widths, or min/max labels on the slider itself, are how
/// tracks drift out of alignment.
private struct SettingsSlider: View {
    /// Wide enough for the longest label ("Background opacity"); shared so
    /// no pane picks its own column and breaks the cross-pane alignment.
    static let labelWidth: CGFloat = 126
    static let valueWidth: CGFloat = 52

    let entry: SettingsEntry
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    let display: (Double) -> String
    /// The slider's description. A slider row has no native subtitle, so it
    /// goes under the row in the same style.
    var description: String?
    /// Called with true when a drag (or a click on the track) starts and
    /// with false when it ends, before the deferred work below.
    var onEditingChanged: ((Bool) -> Void)?

    @State private var host = HostWindow()

    var body: some View {
        // The `Slider` dims itself inside a `.disabled(_:)` scope, but the
        // flanking `Text`s are not controls and wouldn't follow on their own.
        VStack(alignment: .leading, spacing: 2 + SettingsDescription.gap) {
            HStack {
                Text(entry.title)
                    .frame(width: Self.labelWidth, alignment: .leading)
                    .dimsWhenDisabled()
                if let step {
                    Slider(value: $value, in: range, step: step, onEditingChanged: editingChanged)
                } else {
                    Slider(value: $value, in: range, onEditingChanged: editingChanged)
                }
                Text(display(value))
                    .monospacedDigit()
                    .frame(width: Self.valueWidth, alignment: .trailing)
                    .dimsWhenDisabled()
            }
            if let description {
                Text(description)
                    .settingsSecondaryText()
            }
        }
        .background(HostWindowReader(host: host))
        .settingsRow(entry)
    }

    /// Once a drag ends, restore the window's titlebar drag — see
    /// `SettingsWindowChrome.refreshWindowDrag`. Deferred a turn so the
    /// slider's tracking loop has fully unwound first.
    private func editingChanged(_ editing: Bool) {
        onEditingChanged?(editing)
        guard !editing else { return }
        DispatchQueue.main.async {
            guard let window = host.window else { return }
            SettingsWindowChrome.refreshWindowDrag(of: window)
        }
    }
}

/// A slider of a terminal setting. The value beside the track follows the
/// drag. The setting changes when the drag ends. Each change reloads the
/// whole ghostty config for every surface on the main thread: about 8 ms
/// with 1 pane and 52 ms with 16 panes. A change that is not a drag applies
/// at once. The reload gives open panes the new value too
/// (`GhosttyApp.reloadConfig`).
private struct TerminalSettingSlider: View {
    let entry: SettingsEntry
    @Binding var value: Double
    let range: ClosedRange<Double>
    /// The value that a drag moves to, for example a whole point.
    let round: (Double) -> Double
    let display: (Double) -> String

    @State private var draft: Double?
    @State private var isDragging = false

    private var shown: Binding<Double> {
        Binding(
            get: { draft ?? value },
            set: { newValue in
                draft = round(newValue)
                if !isDragging { commit() }
            }
        )
    }

    var body: some View {
        SettingsSlider(
            entry: entry,
            value: shown,
            range: range,
            // No step: a stepped slider draws a tick mark for each step.
            // The binding rounds.
            step: nil,
            display: display,
            onEditingChanged: { editing in
                isDragging = editing
                // After the tracking loop of the slider, as `SettingsSlider` does.
                if !editing { DispatchQueue.main.async { commit() } }
            }
        )
        .onDisappear {
            isDragging = false
            commit()
        }
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        if draft != value { value = draft }
    }
}

/// An `Int` setting on a `TerminalSettingSlider` that moves by whole steps.
private func wholeNumber(_ binding: Binding<Int>) -> Binding<Double> {
    Binding(get: { Double(binding.wrappedValue) }, set: { binding.wrappedValue = Int($0.rounded()) })
}

/// A slider row for one terminal padding (`TerminalSettings.paddingRange`,
/// in points).
private struct TerminalPaddingSlider: View {
    let entry: SettingsEntry
    @Binding var value: Int

    var body: some View {
        TerminalSettingSlider(
            entry: entry,
            value: wholeNumber($value),
            range: Double(TerminalSettings.paddingRange.lowerBound) ... Double(TerminalSettings.paddingRange.upperBound),
            round: { $0.rounded() },
            display: { String(Int($0.rounded())) }
        )
    }
}

/// The window a view is in, for the few AppKit calls SwiftUI has no route to.
/// A class so the reader can fill it in without an update cycle.
@MainActor
private final class HostWindow {
    weak var window: NSWindow?
}

private struct HostWindowReader: NSViewRepresentable {
    let host: HostWindow

    func makeNSView(context _: Context) -> NSView {
        let view = Probe()
        view.host = host
        return view
    }

    func updateNSView(_ nsView: NSView, context _: Context) {
        (nsView as? Probe)?.host = host
        host.window = nsView.window
    }

    private final class Probe: NSView {
        weak var host: HostWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            host?.window = window
        }
    }
}

/// Readout for a 0…1 anchor slider: the endpoints and midpoint show their
/// names — the readout is what documents which way the axis runs — and
/// anything in between shows the percent. Stepped slider values accumulate
/// floating-point error, hence the tolerance.
private func anchorName(_ value: Double, zero: String, one: String) -> String {
    if abs(value) < 0.001 { return zero }
    if abs(value - 1) < 0.001 { return one }
    if abs(value - 0.5) < 0.001 {
        return String(localized: "Center", comment: "Settings → Quick Terminal: the middle of a position slider")
    }
    return "\(Int((value * 100).rounded()))%"
}

// MARK: - General

/// A scroll speed on its slider: a multiple of libghostty's own speed.
private func scrollSpeed(_ value: Double) -> String {
    String(localized: "\(value, format: .number.precision(.fractionLength(0 ... 1)))×", comment: "Settings → a scroll speed")
}

enum GeneralEntries {
    static let fullDiskAccess = SettingsEntry(
        "Full Disk Access is off",
        description: """
        macOS asks for each folder when a terminal command reads Documents, Downloads, \
        or other protected places. One Full Disk Access grant covers all of them.
        """,
        words: "permission, privacy, files",
        isShown: { FullDiskAccess.isGranted() == false }
    )
    static let notifications = SettingsEntry(
        "Macterm has no notification permission",
        description: "Macterm cannot tell you when a command finishes, or when a program in a pane sends a notification.",
        words: "alert, bell, sound, badge, permission",
        isShown: { NotificationStatus.shared.isBlocked }
    )
    /// The banners, which show only while a permission is missing.
    static let permissions = SettingsSection(nil, [fullDiskAccess, notifications])

    static let settingsFile = SettingsSection("Settings File", words: "config, configuration, YAML, sync, dotfiles")

    static let autoTiling = SettingsEntry(
        "Auto-tile panes",
        description: "Gives all panes the same size when you split or close a pane.",
        words: "autotile, equal, balance, resize, even"
    )
    static let panes = SettingsSection("Panes", [autoTiling])

    static let newTabFolder = SettingsEntry("New tab folder", words: "directory, working directory, path, cwd")
    static let newSplitFolder = SettingsEntry("New split folder", words: "directory, working directory, path, cwd, new pane")
    static let newTabsAndSplits = SettingsSection("New Tabs and Splits", [newTabFolder, newSplitFolder])

    static let copyOnSelect = SettingsEntry(
        "Copy on select",
        description: "Copies selected text to the clipboard.",
        words: "selection, clipboard, highlight"
    )
    static let focusFollowsMouse = SettingsEntry(
        "Focus follows mouse",
        description: "Focuses the pane under the pointer in the active window.",
        words: "hover, pointer, sloppy focus, activate"
    )
    static let trackpadSpeed = SettingsEntry("Trackpad speed", words: "scroll speed, sensitivity, touchpad")
    static let wheelSpeed = SettingsEntry("Mouse wheel speed", words: "scroll speed, sensitivity")
    static let mouse = SettingsSection("Mouse and Trackpad", [copyOnSelect, focusFollowsMouse, trackpadSpeed, wheelSpeed])

    static let confirmClose = SettingsEntry(
        "Ask before closing",
        description: "Asks before a close, a quit or a restart ends a program.",
        words: "confirm, confirmation, close, quit, exit, warn"
    )
    static let closing = SettingsSection("Closing", [confirmClose])

    static let scratchTabLifetime = SettingsEntry(
        "Close unused tabs",
        description: "Closes a scratch tab that you do not use for this time. A tab with a running program stays open.",
        words: "auto close, expire, timeout, idle, clean up"
    )
    static let scratchTabs = SettingsSection("Scratch Tabs", [scratchTabLifetime])

    static let textFilePlacement = SettingsEntry("Open in", words: "editor, text file, new tab, new split")
    static let markdownPane = SettingsEntry(
        "Open Markdown files in a Markdown pane",
        description: "Applies to files that you Command-click, open with Macterm or `macterm open`, or select in the Files screen.",
        words: "md, preview, render, README"
    )
    static let textFileDefaults = SettingsEntry(
        "Set Macterm as Default App…",
        otherDescriptions: [isTextFileDefault, isNotTextFileDefault],
        words: "default editor, file association"
    )
    /// The two forms of the caption of `textFileDefaults`.
    static let isTextFileDefault: LocalizedStringResource = """
    Finder opens text files with Macterm. Macterm opens them in the editor that \
    $VISUAL or $EDITOR names in your shell.
    """
    static let isNotTextFileDefault: LocalizedStringResource = """
    Set Macterm as the default app for text files. It opens them in the editor that \
    $VISUAL or $EDITOR names in your shell.
    """
    static let textFiles = SettingsSection("Opening Text Files", [textFilePlacement, markdownPane, textFileDefaults])

    static let reconnect = SettingsEntry(
        "Reconnect panes after a dropped connection",
        description: "Connects a disconnected pane again by itself. A login that needs an answer waits until you type in the pane.",
        words: "network, SSH, retry, disconnect"
    )
    static let remoteProjects = SettingsSection("Remote Projects", [reconnect], words: "SSH, host, server")

    static let layoutFolder = SettingsEntry("Folder", words: "directory, path, YAML")
    static let layouts = SettingsSection("Layouts", [layoutFolder], words: "template, arrangement, startup", startsWithList: true)

    static let appLanguage = SettingsEntry("Language", words: "locale, translation, Korean, Chinese, English")
    static let language = SettingsSection("Language", [appLanguage])

    static let sections = [
        permissions, settingsFile, panes, newTabsAndSplits, mouse, closing, scratchTabs, textFiles, remoteProjects, layouts, language,
    ]
}

private struct GeneralSettings: View {
    @Environment(AppState.self)
    private var appState
    /// Every control binds to `Preferences` directly, never through a
    /// `@State` copy: the settings file can change under an open window.
    @Bindable private var preferences = Preferences.shared

    /// The text file types that Set Macterm as Default App sets, and the ones whose default
    /// app is another app (nil: not known yet). Read again on activation,
    /// because Finder's Get Info changes a default while this app is inactive.
    private static let textFileTypes = TextFileDefaults.contentTypes()
    @State private var textFileTypesNotOpenedHere: [UTType]? = Self.firstTextFileAnswer()
    @State private var textFileCheck: Task<Void, Never>?
    @State private var isConfirmingTextFileDefaults = false
    @State private var isSettingTextFileDefaults = false

    /// Why session persistence is inactive, or nil when there is nothing to
    /// report. Missing binary is a dev-build state; an over-budget socket path
    /// is an environment problem (very long home/TMPDIR paths push past
    /// sun_path). The unit-test host turns zmx off on purpose
    /// (`ZmxBypass.unitTestHost`), so it reports nothing: a Settings window
    /// that macOS restores there must not name a cause that is not true.
    private var zmxUnavailableReason: String? {
        if !SessionClient.live.isBundled() {
            return String(localized: "Session persistence is off. The zmx binary is not in the app. Run `mise run setup` and build again.")
        }
        switch SessionClient.liveBypass {
        case .socketPathTooLong:
            return String(
                localized: "Session persistence is off. The zmx socket path of this system is too long. Terminals run with no persistence."
            )
        case .unitTestHost,
             nil:
            return nil
        }
    }

    /// Re-probed when the app becomes active, so returning from System
    /// Settings after flipping the toggle clears the banner. `nil` (no
    /// evidence) hides it — never nag about a grant we can't disprove.
    @State
    private var hasFullDiskAccess: Bool? = FullDiskAccess.isGranted()

    var body: some View {
        SettingsForm(.general) {
            SettingsFileBanner()

            if hasFullDiskAccess == false {
                FullDiskAccessBanner()
            }

            if NotificationStatus.shared.isBlocked {
                NotificationPermissionBanner()
            }

            SettingsFileSection()

            Section(GeneralEntries.panes) {
                Toggle(isOn: $preferences.autoTilingEnabled) {
                    SettingsRowLabel(GeneralEntries.autoTiling)
                }
                .settingsRow(GeneralEntries.autoTiling)
            }
            .inSettingsFile()

            Section(GeneralEntries.newTabsAndSplits) {
                Picker(selection: $preferences.terminalNewTabFolder) {
                    ForEach(WorkingFolder.allCases) { folder in
                        Text(folder.displayName).tag(folder)
                    }
                } label: {
                    SettingsRowLabel(GeneralEntries.newTabFolder)
                }
                .settingsRow(GeneralEntries.newTabFolder)
                Picker(selection: $preferences.terminalNewSplitFolder) {
                    ForEach(WorkingFolder.allCases) { folder in
                        Text(folder.displayName).tag(folder)
                    }
                } label: {
                    SettingsRowLabel(GeneralEntries.newSplitFolder)
                }
                .settingsRow(GeneralEntries.newSplitFolder)
            }
            .inSettingsFile()

            Section(GeneralEntries.mouse) {
                Toggle(isOn: $preferences.terminalCopiesOnSelect) {
                    SettingsRowLabel(GeneralEntries.copyOnSelect)
                }
                .settingsRow(GeneralEntries.copyOnSelect)
                Toggle(isOn: $preferences.terminalFocusFollowsMouse) {
                    SettingsRowLabel(GeneralEntries.focusFollowsMouse)
                }
                .settingsRow(GeneralEntries.focusFollowsMouse)
                TerminalSettingSlider(
                    entry: GeneralEntries.trackpadSpeed,
                    value: $preferences.terminalTrackpadScrollSpeed,
                    range: TerminalBehavior.trackpadScrollRange,
                    round: { ($0 * 10).rounded() / 10 },
                    display: scrollSpeed
                )
                TerminalSettingSlider(
                    entry: GeneralEntries.wheelSpeed,
                    value: $preferences.terminalWheelScrollSpeed,
                    range: TerminalBehavior.wheelScrollRange,
                    round: { $0.rounded() },
                    display: scrollSpeed
                )
            }
            .inSettingsFile()

            Section(GeneralEntries.closing) {
                Picker(selection: $preferences.confirmCloseSurface) {
                    ForEach(ConfirmCloseSurface.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                } label: {
                    SettingsRowLabel(GeneralEntries.confirmClose)
                }
                .settingsRow(GeneralEntries.confirmClose)
            }
            .inSettingsFile()

            Section(GeneralEntries.scratchTabs) {
                Picker(selection: $preferences.scratchTabLifetime) {
                    ForEach(ScratchTabLifetime.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                } label: {
                    SettingsRowLabel(GeneralEntries.scratchTabLifetime)
                }
                .settingsRow(GeneralEntries.scratchTabLifetime)
            }
            .inSettingsFile()

            Section(GeneralEntries.textFiles, docs: .textFiles) {
                Picker(selection: $preferences.textFilePlacement) {
                    ForEach(TextFilePlacement.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                } label: {
                    SettingsRowLabel(GeneralEntries.textFilePlacement)
                }
                .inSettingsFile()
                .settingsRow(GeneralEntries.textFilePlacement)
                Toggle(isOn: $preferences.previewMarkdownFiles) {
                    SettingsRowLabel(GeneralEntries.markdownPane)
                }
                .inSettingsFile()
                .settingsRow(GeneralEntries.markdownPane)
                HStack {
                    Text(textFileDefaultsCaption)
                        .settingsSecondaryText()
                    Spacer()
                    if textFileTypesNotOpenedHere?.isEmpty != true {
                        Button {
                            // The alert gives the count, so the check must be complete.
                            Task {
                                await finishTextFileCheck()
                                isConfirmingTextFileDefaults = textFileTypesNotOpenedHere?.isEmpty == false
                            }
                        } label: {
                            Text(GeneralEntries.textFileDefaults.title)
                        }
                        .disabled(isSettingTextFileDefaults)
                    }
                }
                // Until the answer is known, the row keeps its place and says nothing.
                .opacity(textFileTypesNotOpenedHere == nil ? 0 : 1)
                .disabled(textFileTypesNotOpenedHere == nil)
                .accessibilityHidden(textFileTypesNotOpenedHere == nil)
                .settingsRow(GeneralEntries.textFileDefaults)
            }

            Section(GeneralEntries.remoteProjects, docs: .remoteProjects) {
                Toggle(isOn: $preferences.reconnectRemotePanes) {
                    SettingsRowLabel(GeneralEntries.reconnect)
                }
                .settingsRow(GeneralEntries.reconnect)
            }
            .inSettingsFile()

            LayoutFilesSection()

            // Shells always keep running after quit and reattach on the next
            // launch — there's no setting, so the section exists only to report
            // that persistence is unavailable. It can be silently so (Supacode
            // shipped the same probe and users only noticed via a buried log
            // line), which is the whole reason to say it in the UI at all.
            if let zmxUnavailableReason {
                Section("Session Persistence") {
                    Label {
                        Text(zmxUnavailableReason)
                            .foregroundStyle(.secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    .font(.system(size: 11))
                    .settingsNotice()
                }
            }

            Section(GeneralEntries.language) {
                Picker(selection: $preferences.appLanguage) {
                    Text(
                        "System",
                        comment: "A choice in Settings that follows macOS: its language or its accent color"
                    )
                    .tag(String?.none)
                    // Each language in its own name, so a user who cannot
                    // read the current language still finds their own.
                    ForEach(AppLanguage.available, id: \.self) { code in
                        Text(verbatim: AppLanguage.nativeName(of: code)).tag(String?.some(code))
                    }
                } label: {
                    SettingsRowLabel(GeneralEntries.appLanguage)
                }
                .settingsRow(GeneralEntries.appLanguage)
            }
        }
        .settingsLateRows([hasFullDiskAccess == false, NotificationStatus.shared.isBlocked])
        // Granting FDA happens in System Settings, so the state can only have
        // changed while this app was inactive — re-probe on every activation
        // rather than polling.
        .onReceive(
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
        ) { _ in
            hasFullDiskAccess = FullDiskAccess.isGranted()
            refreshTextFileDefaults()
        }
        .onAppear { refreshTextFileDefaults() }
        .alert("Make Macterm the default app for text files?", isPresented: $isConfirmingTextFileDefaults) {
            Button("Cancel", role: .cancel) {}
                .keyboardShortcut(.cancelAction)
            Button("Set as Default") { makeTextFileDefaults() }
                .keyboardShortcut(.defaultAction)
        } message: {
            Text("""
            Finder opens \(textFileTypesNotOpenedHere?.count ?? 0) more text file types with Macterm. \
            To change a type back, select a file in Finder, choose File → Get Info, and change Open with.
            """)
        }
    }

    private var textFileDefaultsCaption: LocalizedStringResource {
        textFileTypesNotOpenedHere?.isEmpty == true ? GeneralEntries.isTextFileDefault : GeneralEntries.isNotTextFileDefault
    }

    /// The answer of the last check in this run. A check of all types asks
    /// Launch Services about 100 questions, which took 0.4 s.
    private static var lastTextFileAnswer: [UTType]?

    /// What the pane shows until the check of all types is complete: the last
    /// answer, or the first type when another app opens it, which is enough
    /// for the button to show. When Macterm opens the first type, the answer
    /// is not known.
    private static func firstTextFileAnswer() -> [UTType]? {
        if let lastTextFileAnswer { return lastTextFileAnswer }
        let first = TextFileDefaults.typesNotOpenedHere(Array(textFileTypes.prefix(1)))
        return first.isEmpty ? nil : first
    }

    private func refreshTextFileDefaults() {
        let types = Self.textFileTypes
        textFileCheck?.cancel()
        textFileCheck = Task {
            let answer = await Task.detached { TextFileDefaults.typesNotOpenedHere(types) }.value
            guard !Task.isCancelled else { return }
            Self.lastTextFileAnswer = answer
            textFileTypesNotOpenedHere = answer
        }
    }

    /// Waits for the last check: an activation can start a new one meanwhile.
    private func finishTextFileCheck() async {
        while let check = textFileCheck {
            await check.value
            if check == textFileCheck { return }
        }
    }

    private func makeTextFileDefaults() {
        guard let types = textFileTypesNotOpenedHere else { return }
        isSettingTextFileDefaults = true
        Task {
            _ = await TextFileDefaults.makeDefault(types)
            refreshTextFileDefaults()
            await finishTextFileCheck()
            isSettingTextFileDefaults = false
        }
    }
}

extension View {
    /// The pointing hand over a path that a click opens — every file link in
    /// Settings. macOS 14 has no link pointer and keeps the arrow.
    @ViewBuilder
    func linkPointer(_ isActive: Bool = true) -> some View {
        if #available(macOS 15.0, *), isActive {
            pointerStyle(.link)
        } else {
            self
        }
    }
}

// MARK: - Notification permission

/// Whether macOS drops the notifications of Macterm: for the banner of General
/// and for the search. It starts false, because macOS gives the answer later,
/// and a banner that shows late is better than one that goes away.
@MainActor @Observable
final class NotificationStatus {
    static let shared = NotificationStatus()

    var isBlocked = false

    func refresh() async {
        isBlocked = await NotificationHandler.isDelivering() == false
    }
}

// MARK: - Full Disk Access banner

/// Shown in General settings while macOS hasn't granted the app Full Disk
/// Access. Without it, TCC prompts folder by folder (Documents, Downloads, …)
/// as terminal commands first touch each one; one FDA grant covers them all —
/// and persists across updates, now that releases are signed with a stable
/// certificate. FDA can't be requested programmatically (there is no prompt to
/// trigger), so the button deep-links to the System Settings pane and
/// `GeneralSettings` re-probes when the app becomes active again.
private struct FullDiskAccessBanner: View {
    var body: some View {
        Section {
            SettingsWarningBlock(
                entry: GeneralEntries.fullDiskAccess,
                settingsURL: FullDiskAccess.settingsURL
            )
        }
    }
}

/// Shown when macOS does not deliver Macterm's notifications.
///
/// The permission is one-shot: macOS presents its prompt the first time an app
/// asks and never again, so once it has been answered — or dismissed — the app
/// cannot re-raise it, and a denied Macterm is silent with nothing on screen to
/// explain why. System Settings is the only way back, which is what makes this
/// worth a banner rather than a log line.
private struct NotificationPermissionBanner: View {
    var body: some View {
        Section {
            SettingsWarningBlock(
                entry: GeneralEntries.notifications,
                settingsURL: NotificationHandler.settingsURL
            )
        }
    }
}

// MARK: - Appearance

enum AppearanceEntries {
    static let lightTheme = SettingsEntry("Light theme", words: "light mode, color scheme, colour")
    static let darkTheme = SettingsEntry("Dark theme", words: "dark mode, color scheme, colour, night")
    static let font = SettingsEntry("Font", words: "typeface, font family, monospace")
    static let fontSize = SettingsEntry("Font size", words: "text size, bigger, smaller, larger, zoom")
    static let lineHeight = SettingsEntry("Line height", words: "line spacing, leading, cell height")
    static let ligatures = SettingsEntry("Font ligatures", words: "typography, font features")
    static let paddingX = SettingsEntry("Horizontal padding", words: "margin, inset, left, right, spacing")
    static let paddingY = SettingsEntry("Vertical padding", words: "margin, inset, top, bottom, spacing")
    static let displayP3 = SettingsEntry(
        "Display P3 colors",
        description: "Reads the colors of the theme and of programs as Display P3. They are more saturated on a wide-color display.",
        words: "wide gamut, color space, vivid, sRGB"
    )
    static let terminal = SettingsSection(
        "Terminal",
        [lightTheme, darkTheme, font, fontSize, lineHeight, ligatures, paddingX, paddingY, displayP3]
    )

    static let cursorShape = SettingsEntry("Shape", words: "caret, block, bar, underline")
    static let cursorBlink = SettingsEntry("Blink", words: "blinking, caret, flash")
    static let cursor = SettingsSection("Cursor", [cursorShape, cursorBlink])

    static let opacity = SettingsEntry("Background opacity", words: "transparent, transparency, translucent, alpha, see-through")
    static let glass = SettingsEntry("Liquid Glass", words: "material, translucent, vibrancy", isShown: { WindowAppearance.glassSupported })
    static let blur = SettingsEntry("Background blur", otherDescriptions: [blurOff], words: "frosted, translucent")
    /// The caption of `blur` while the blur works.
    static let blurOff: LocalizedStringResource = "Set blur to 0 to turn it off."
    static let adaptiveBackground = SettingsEntry(
        "Adaptive background",
        description: "The background matches the color of each full-screen program.",
        words: "tint, match, color, vim"
    )
    static let window = SettingsSection("Window", [opacity, glass, blur, adaptiveBackground])

    static let iconTheme = SettingsEntry(
        "Color theme",
        description: "The Dock icon has these colors while Macterm runs. This has no effect in the Clear or Tinted icon style.",
        words: "Dock icon, logo, icon color"
    )
    static let appIcon = SettingsSection("App Icon", [iconTheme])

    static let peekSidebar = SettingsEntry("Peek sidebar when hidden", words: "reveal, hover, auto-hide")
    static let peekStyle = SettingsEntry("Peek style", words: "overlay, resize, sidebar")
    static let tabIcon = SettingsEntry("Tab icon", words: "glyph, symbol, agent, program")
    static let iconSize = SettingsEntry("Icon size", words: "small, medium, large, sidebar")
    static let projectColor = SettingsEntry("Default project color", words: "tag, tint, accent color")
    static let sidebarTabPreview = SettingsEntry("Show tab preview on hover", words: "thumbnail, popover, sidebar")
    static let sidebar = SettingsSection(
        "Sidebar",
        [peekSidebar, peekStyle, tabIcon, iconSize, projectColor, sidebarTabPreview]
    )

    static let tabPreviews = SettingsEntry("Show tab previews", words: "thumbnail, switcher, screenshot")
    static let recentTabs = SettingsEntry("Recent tabs limit", words: "history, switcher, count")
    static let tabSwitching = SettingsSection("Tab Switching", [tabPreviews, recentTabs])

    static let showToolbar = SettingsEntry("Show toolbar", words: "title bar, titlebar, hide, header")
    static let tabSwitcher = SettingsEntry("Tab switcher", words: "tab bar, tab strip")
    static let tabSwitcherPosition = SettingsEntry("Tab switcher position", words: "tab bar, left, right, center")
    /// Only where the button can show (`ProjectMemory.isEnabled`).
    static let insightsButton = SettingsEntry(
        "Show Project Insights button",
        words: "summary, panel, AI",
        isShown: { ProjectMemory.isEnabled }
    )
    static let toolbar = SettingsSection("Toolbar", [showToolbar, tabSwitcher, tabSwitcherPosition, insightsButton])

    static let sections = [terminal, cursor, window, appIcon, sidebar, tabSwitching, toolbar]
}

private struct AppearanceSettings: View {
    /// See `GeneralSettings`.
    @Bindable private var preferences = Preferences.shared
    /// The themes of the two theme menus, read when the pane shows, so a
    /// theme added to the themes folder shows at the next open.
    @State private var themeCatalog = TerminalThemeCatalog(themes: [])
    /// The monospaced font families of the Mac, read when the pane shows.
    @State private var fontCatalog = TerminalFontCatalog(families: [])

    /// Inverted view of `Preferences.hideTitleBar`: the control reads as
    /// "Show toolbar" (on by default), the preference stores the hide.
    private var showToolbar: Binding<Bool> {
        Binding(
            get: { !preferences.hideTitleBar },
            set: { preferences.hideTitleBar = !$0 }
        )
    }

    var body: some View {
        SettingsForm(.appearance) {
            SettingsFileBanner()

            Section(AppearanceEntries.terminal) {
                LabeledContent {
                    TerminalThemePopUp(
                        isLightSide: true,
                        selection: $preferences.terminalLightTheme,
                        catalog: themeCatalog,
                        colorSpace: preferences.terminalBehavior.colorSpace
                    )
                    .fixedSize()
                } label: {
                    SettingsRowLabel(AppearanceEntries.lightTheme)
                }
                .settingsRow(AppearanceEntries.lightTheme)
                LabeledContent {
                    TerminalThemePopUp(
                        isLightSide: false,
                        selection: $preferences.terminalDarkTheme,
                        catalog: themeCatalog,
                        colorSpace: preferences.terminalBehavior.colorSpace
                    )
                    .fixedSize()
                } label: {
                    SettingsRowLabel(AppearanceEntries.darkTheme)
                }
                .settingsRow(AppearanceEntries.darkTheme)
                LabeledContent {
                    TerminalFontPopUp(selection: $preferences.terminalFontFamily, catalog: fontCatalog)
                        .fixedSize()
                } label: {
                    SettingsRowLabel(AppearanceEntries.font)
                }
                .settingsRow(AppearanceEntries.font)
                SettingsNumberField(
                    entry: AppearanceEntries.fontSize,
                    value: $preferences.terminalFontSize,
                    range: TerminalSettings.fontSizeRange,
                    format: .number.precision(.fractionLength(0 ... 1))
                )
                TerminalSettingSlider(
                    entry: AppearanceEntries.lineHeight,
                    value: wholeNumber($preferences.terminalLineHeight),
                    range: Double(TerminalBehavior.lineHeightRange.lowerBound) ... Double(TerminalBehavior.lineHeightRange.upperBound),
                    round: { ($0 / 5).rounded() * 5 },
                    display: {
                        String(localized: "\(Int($0.rounded()))%", comment: "Settings → Line height, in percent of the font's height")
                    }
                )
                Toggle(isOn: $preferences.terminalFontLigatures) {
                    SettingsRowLabel(AppearanceEntries.ligatures)
                }
                .settingsRow(AppearanceEntries.ligatures)
                TerminalPaddingSlider(entry: AppearanceEntries.paddingX, value: $preferences.terminalPaddingX)
                TerminalPaddingSlider(entry: AppearanceEntries.paddingY, value: $preferences.terminalPaddingY)
                Toggle(isOn: $preferences.terminalDisplayP3Colors) {
                    SettingsRowLabel(AppearanceEntries.displayP3)
                }
                .settingsRow(AppearanceEntries.displayP3)
            }
            .inSettingsFile()
            .task {
                // About 900 small files: read off the main thread.
                let directories = TerminalThemeCatalog.directories
                themeCatalog = await Task.detached { TerminalThemeCatalog.load(directories: directories) }.value
            }
            .task {
                fontCatalog = await Task.detached { TerminalFontCatalog.load() }.value
            }

            Section(AppearanceEntries.cursor) {
                CursorPreviews()
                    .settingsPart(of: AppearanceEntries.cursor)
                Picker(selection: $preferences.terminalCursorShape) {
                    ForEach(CursorShape.allCases) { shape in
                        Text(shape.displayName).tag(shape)
                    }
                } label: {
                    SettingsRowLabel(AppearanceEntries.cursorShape)
                }
                .settingsRow(AppearanceEntries.cursorShape)
                Picker(selection: $preferences.terminalCursorBlink) {
                    ForEach(CursorBlink.allCases) { blink in
                        Text(blink.displayName).tag(blink)
                    }
                } label: {
                    SettingsRowLabel(AppearanceEntries.cursorBlink)
                }
                .settingsRow(AppearanceEntries.cursorBlink)
            }
            .inSettingsFile()

            Section(AppearanceEntries.window) {
                SettingsSlider(
                    entry: AppearanceEntries.opacity,
                    value: $preferences.windowOpacity,
                    range: 0.0 ... 1.0,
                    step: nil,
                    display: { "\(Int(($0 * 100).rounded()))%" }
                )

                // Liquid glass (NSGlassEffectView) exists only on macOS 26+;
                // hide the control entirely on older systems where it'd be
                // inert rather than show a dead picker. "None" off / a style on
                // are folded into one picker over the two underlying prefs.
                if WindowAppearance.glassSupported {
                    Picker(selection: glassSelection) {
                        Text("None").tag(WindowGlassStyle?.none)
                        ForEach(WindowGlassStyle.allCases) { style in
                            Text(style.displayName).tag(WindowGlassStyle?.some(style))
                        }
                    } label: {
                        SettingsRowLabel(AppearanceEntries.glass, dims: true)
                    }
                    .disabled(preferences.windowOpacity >= 0.999)
                    .settingsRow(AppearanceEntries.glass)
                }

                SettingsSlider(
                    entry: AppearanceEntries.blur,
                    value: wholeNumber($preferences.windowBlurRadius),
                    range: 0 ... 100,
                    step: nil,
                    display: { "\(Int($0.rounded()))%" },
                    description: blurDescription
                )
                .disabled(preferences.windowOpacity >= 0.999 || preferences.windowGlassEnabled)

                Toggle(isOn: $preferences.adaptiveTerminalChromeEnabled) {
                    SettingsRowLabel(AppearanceEntries.adaptiveBackground)
                }
                .settingsRow(AppearanceEntries.adaptiveBackground)
            }
            .inSettingsFile()

            Section(AppearanceEntries.appIcon) {
                AdaptiveIconPreview.ThemePicker(preferences: preferences)
                    .settingsRow(AppearanceEntries.iconTheme)
                AdaptiveIconPreview.Footnote()
                    .settingsPart(of: AppearanceEntries.appIcon)
            }
            .inSettingsFile()

            Section(AppearanceEntries.sidebar) {
                Toggle(isOn: $preferences.peekSidebarWhenHidden) {
                    SettingsRowLabel(AppearanceEntries.peekSidebar)
                }
                .settingsRow(AppearanceEntries.peekSidebar)

                Group {
                    Picker(selection: $preferences.sidebarPeekStyle) {
                        ForEach(SidebarPeekStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    } label: {
                        SettingsRowLabel(AppearanceEntries.peekStyle, dims: true)
                    }
                }
                .disabled(!preferences.peekSidebarWhenHidden)
                .padding(.leading, 16)
                .settingsRow(AppearanceEntries.peekStyle)

                Picker(selection: $preferences.tabIconSymbol) {
                    ForEach(Preferences.tabIconChoices, id: \.self) { name in
                        iconPickerLabel(name).tag(name)
                    }
                } label: {
                    SettingsRowLabel(AppearanceEntries.tabIcon)
                }
                .settingsRow(AppearanceEntries.tabIcon)

                Picker(selection: $preferences.sidebarIconSize) {
                    ForEach(SidebarIconSize.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                } label: {
                    SettingsRowLabel(AppearanceEntries.iconSize)
                }
                .settingsRow(AppearanceEntries.iconSize)

                DefaultProjectColorPicker(preferences: preferences)
                    .settingsRow(AppearanceEntries.projectColor)

                Toggle(isOn: $preferences.showSidebarTabPreview) {
                    SettingsRowLabel(AppearanceEntries.sidebarTabPreview)
                }
                .settingsRow(AppearanceEntries.sidebarTabPreview)
            }
            .inSettingsFile()

            Section(AppearanceEntries.tabSwitching) {
                Toggle(isOn: $preferences.showTabSwitcherOverlay) {
                    SettingsRowLabel(AppearanceEntries.tabPreviews)
                }
                .settingsRow(AppearanceEntries.tabPreviews)

                Picker(selection: $preferences.recentTabCandidates) {
                    ForEach(Preferences.recentTabCandidateRange, id: \.self) { count in
                        Text(verbatim: "\(count)").tag(count)
                    }
                    Text("Unlimited").tag(Preferences.unlimitedRecentTabCandidates)
                } label: {
                    SettingsRowLabel(AppearanceEntries.recentTabs)
                }
                .settingsRow(AppearanceEntries.recentTabs)
            }
            .inSettingsFile()

            Section(AppearanceEntries.toolbar) {
                Toggle(isOn: showToolbar) {
                    SettingsRowLabel(AppearanceEntries.showToolbar)
                }
                .settingsRow(AppearanceEntries.showToolbar)

                Group {
                    Picker(selection: $preferences.tabSwitcherVisibility) {
                        ForEach(TabSwitcherVisibility.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    } label: {
                        SettingsRowLabel(AppearanceEntries.tabSwitcher, dims: true)
                    }
                    .settingsRow(AppearanceEntries.tabSwitcher)

                    Picker(selection: $preferences.tabSwitcherPosition) {
                        ForEach(TabSwitcherPosition.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    } label: {
                        SettingsRowLabel(AppearanceEntries.tabSwitcherPosition, dims: true)
                    }
                    .settingsRow(AppearanceEntries.tabSwitcherPosition)

                    // Only where the button can show (`ProjectMemory.isEnabled`).
                    if ProjectMemory.isEnabled {
                        Toggle(isOn: $preferences.showProjectInsightsButton) {
                            SettingsRowLabel(AppearanceEntries.insightsButton, dims: true)
                        }
                        .settingsRow(AppearanceEntries.insightsButton)
                    }
                }
                .disabled(preferences.hideTitleBar)
            }
            .inSettingsFile()
        }
    }

    /// One picker over the two glass prefs: `nil` ("None") means disabled, a
    /// concrete style means enabled with that material. The remembered style is
    /// preserved across a None round-trip — picking None only flips the enabled
    /// flag, so re-selecting glass restores the last material.
    private var glassSelection: Binding<WindowGlassStyle?> {
        Binding(
            get: { preferences.windowGlassEnabled ? preferences.windowGlassStyle : nil },
            set: { selection in
                if let selection { preferences.windowGlassStyle = selection }
                preferences.windowGlassEnabled = selection != nil
            }
        )
    }

    private var blurDescription: String? {
        if preferences.windowOpacity >= 0.999 {
            return WindowAppearance.glassSupported
                ? String(localized: "Blur and Liquid Glass work only when opacity is below 100%.")
                : String(localized: "Blur works only when opacity is below 100%.")
        }
        if preferences.windowGlassEnabled { return nil }
        return String(localized: AppearanceEntries.blurOff)
    }

    @ViewBuilder
    private func iconPickerLabel(_ name: String) -> some View {
        switch name {
        case Preferences.noIcon:
            Text("None")
        case Preferences.numberIconCircleFill:
            Label("Number — filled circle", systemImage: "1.circle.fill")
        case Preferences.numberIconCircle:
            Label("Number — circle", systemImage: "1.circle")
        case Preferences.numberIconSquareFill:
            Label("Number — filled square", systemImage: "1.square.fill")
        case Preferences.numberIconSquare:
            Label("Number — square", systemImage: "1.square")
        case Preferences.numberIconPlain:
            Label("Number", systemImage: "number")
        default:
            Label(name, systemImage: name)
        }
    }
}

// MARK: - Animations

enum AnimationsEntries {
    static let smoothScrolling = SettingsEntry("Smooth scrolling", words: "pixel scroll, momentum, inertia")
    static let snapToRow = SettingsEntry(
        "Snap to whole row",
        description: "Scrolling moves one whole row at a time. Each row slides into place.",
        words: "line by line, step, align"
    )
    static let scrolling = SettingsSection("Scrolling", [smoothScrolling, snapToRow])

    static let smoothCursor = SettingsEntry(
        "Smooth cursor",
        description: "The cursor glides between positions. It does not jump.",
        words: "caret, glide, motion"
    )
    static let cursorMorph = SettingsEntry(
        "Morph cursor while moving",
        description: "A block cursor becomes a comet while it moves. A faster move makes a longer comet.",
        words: "caret, comet, stretch"
    )
    static let cursorTrail = SettingsEntry(
        "Cursor trail",
        description: "A fading streak follows the cursor on larger moves.",
        words: "caret, smear, ghost, tail"
    )
    static let cursor = SettingsSection("Cursor", [smoothCursor, cursorMorph, cursorTrail])

    static let animateSplits = SettingsEntry("Animate splits", words: "motion, transition")
    static let splits = SettingsSection("Splits", [animateSplits])

    static let sections = [scrolling, cursor, splits]
}

/// Motion: what moves, and how. Smooth scrolling and split animations are on
/// by default; the two cursor effects stay opt-in, since they change how the
/// focused cursor is drawn.
private struct AnimationsSettings: View {
    @Bindable private var preferences = Preferences.shared

    var body: some View {
        SettingsForm(.animations) {
            SettingsFileBanner()

            Section(AnimationsEntries.scrolling, docs: .animations) {
                PreviewSurface(kind: .scroll)
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .accessibilityLabel(Text("Scroll preview"))
                    .settingsPart(of: AnimationsEntries.scrolling)

                Toggle(isOn: $preferences.smoothScrolling) {
                    SettingsRowLabel(AnimationsEntries.smoothScrolling)
                }
                .settingsRow(AnimationsEntries.smoothScrolling)

                Group {
                    Toggle(isOn: $preferences.snapScrollToRow) {
                        SettingsRowLabel(AnimationsEntries.snapToRow, dims: true)
                    }
                }
                .disabled(!preferences.smoothScrolling)
                .padding(.leading, 16)
                .settingsRow(AnimationsEntries.snapToRow)
            }
            .inSettingsFile()

            Section(AnimationsEntries.cursor, docs: .animations) {
                PreviewSurface(kind: .cursor)
                    .frame(maxWidth: .infinity)
                    .frame(height: PreviewSurfaceText.fittedHeight(settings: preferences.terminalSettings))
                    .accessibilityLabel(Text("Cursor preview"))
                    .settingsPart(of: AnimationsEntries.cursor)

                Toggle(isOn: $preferences.smoothCursor) {
                    SettingsRowLabel(AnimationsEntries.smoothCursor)
                }
                .settingsRow(AnimationsEntries.smoothCursor)

                Group {
                    Toggle(isOn: $preferences.cursorMorph) {
                        SettingsRowLabel(AnimationsEntries.cursorMorph, dims: true)
                    }
                }
                .disabled(!preferences.smoothCursor)
                .padding(.leading, 16)
                .settingsRow(AnimationsEntries.cursorMorph)

                Toggle(isOn: $preferences.cursorTrail) {
                    SettingsRowLabel(AnimationsEntries.cursorTrail)
                }
                .settingsRow(AnimationsEntries.cursorTrail)
            }
            .inSettingsFile()

            Section(AnimationsEntries.splits, docs: .animations) {
                Toggle(isOn: $preferences.animatedSplits) {
                    SettingsRowLabel(AnimationsEntries.animateSplits)
                }
                .settingsRow(AnimationsEntries.animateSplits)
            }
            .inSettingsFile()
        }
    }
}

// MARK: - Quick Terminal

enum QuickTerminalEntries {
    static let shortcut = SettingsEntry("Shortcut", words: "global, hotkey, keybinding, summon")
    static let keybind = SettingsSection(nil, [shortcut])

    static let positionMode = SettingsEntry("Mode", words: "placement, location, remember")
    static let positionX = SettingsEntry("X", words: "horizontal, left, right, placement")
    static let positionY = SettingsEntry("Y", words: "vertical, top, bottom, placement")
    static let position = SettingsSection("Position", [positionMode, positionX, positionY])

    static let sizeMode = SettingsEntry("Mode", words: "dimensions, resize, remember")
    static let width = SettingsEntry("Width", words: "wide, horizontal, dimensions")
    static let height = SettingsEntry("Height", words: "tall, vertical, dimensions")
    static let size = SettingsSection("Size", [sizeMode, width, height])

    static let sections = [keybind, position, size]
}

private struct QuickTerminalSettings: View {
    @Bindable private var preferences = Preferences.shared

    /// The Y slider reads Top…Bottom; placement fractions run bottom-up, so
    /// this is the inverted view of `quickTerminalFixedY`.
    private var fixedYTopDown: Binding<Double> {
        Binding(get: { 1 - preferences.quickTerminalFixedY }, set: { preferences.quickTerminalFixedY = 1 - $0 })
    }

    var body: some View {
        SettingsForm(.quickTerminal) {
            Section {
                SettingsInfoPanel(
                    symbol: "rectangle.bottomthird.inset.filled",
                    title: String(localized: "Quick Terminal", comment: "Settings pane"),
                    caption: String(
                        localized: """
                        A terminal that drops down over any app when you press its shortcut. Its shells keep \
                        running when you quit Macterm.
                        """
                    ),
                    docs: .quickTerminal
                )
            }

            SettingsFileBanner()

            Section {
                LabeledContent {
                    Text(HotkeyRegistry.displayString(
                        for: HotkeyRegistry.selectedShortcutString(for: .toggleQuickTerminal)
                    ))
                } label: {
                    SettingsRowLabel(QuickTerminalEntries.shortcut)
                }
                .settingsRow(QuickTerminalEntries.shortcut)
            }

            Section(QuickTerminalEntries.position, docs: .quickTerminalGeometry) {
                Picker(selection: $preferences.quickTerminalPositionMode) {
                    ForEach(QuickTerminalAdjustMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                } label: {
                    SettingsRowLabel(QuickTerminalEntries.positionMode)
                }
                .settingsRow(QuickTerminalEntries.positionMode)

                SettingsSlider(
                    entry: QuickTerminalEntries.positionX,
                    value: $preferences.quickTerminalFixedX,
                    range: 0 ... 1,
                    step: 0.05,
                    display: {
                        anchorName(
                            $0,
                            zero: String(localized: "Left", comment: "Settings → Quick Terminal: the left end of the X position slider"),
                            one: String(localized: "Right", comment: "Settings → Quick Terminal: the right end of the X position slider")
                        )
                    }
                )
                .disabled(preferences.quickTerminalPositionMode != .fixed)

                SettingsSlider(
                    entry: QuickTerminalEntries.positionY,
                    value: fixedYTopDown,
                    range: 0 ... 1,
                    step: 0.05,
                    display: {
                        anchorName(
                            $0,
                            zero: String(localized: "Top", comment: "Settings → Quick Terminal: the top end of the Y position slider"),
                            one: String(localized: "Bottom", comment: "Settings → Quick Terminal: the bottom end of the Y position slider")
                        )
                    }
                )
                .disabled(preferences.quickTerminalPositionMode != .fixed)
            }
            .inSettingsFile()

            Section(QuickTerminalEntries.size, docs: .quickTerminalGeometry) {
                Picker(selection: $preferences.quickTerminalSizeMode) {
                    ForEach(QuickTerminalAdjustMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                } label: {
                    SettingsRowLabel(QuickTerminalEntries.sizeMode)
                }
                .settingsRow(QuickTerminalEntries.sizeMode)

                SettingsSlider(
                    entry: QuickTerminalEntries.width,
                    value: $preferences.quickTerminalWidthFraction,
                    range: 0.2 ... 1.0,
                    step: 0.05,
                    display: { "\(Int(($0 * 100).rounded()))%" }
                )
                .disabled(preferences.quickTerminalSizeMode != .fixed)

                SettingsSlider(
                    entry: QuickTerminalEntries.height,
                    value: $preferences.quickTerminalHeightFraction,
                    range: 0.2 ... 1.0,
                    step: 0.05,
                    display: { "\(Int(($0 * 100).rounded()))%" }
                )
                .disabled(preferences.quickTerminalSizeMode != .fixed)
            }
            .inSettingsFile()
        }
    }
}

// MARK: - Keymaps

enum KeymapEntries {
    static let optionAsAlt = SettingsEntry(
        "Option as Alt",
        description: "An Option key that does not send Alt types special characters.",
        words: "meta, modifier, Emacs, readline, special characters"
    )
    static let optionKey = SettingsSection(nil, [optionAsAlt])

    static let copyModeKeymap = SettingsEntry(
        "Keymap",
        description: "The keys that move the cursor and select text in copy mode. A change applies the next time the mode starts.",
        words: "vi, vim, Emacs, keyboard selection"
    )
    static let copyMode = SettingsSection("Copy Mode", [copyModeKeymap])

    static let passthroughPrograms = SettingsEntry(
        "Programs",
        description: "A keybind with Pass to TUI selected goes to these programs. The action does not run. Separate the names with commas.",
        words: "neovim, tmux, forward, ignore, TUI"
    )
    static let passthrough = SettingsSection("Passthrough Programs", [passthroughPrograms])

    /// The pane has a search of its own for the single keybinds.
    static let keybinds = SettingsSection("Keybinds", words: "hotkey, keybinding, shortcut, hot keys, key binding, keyboard")

    static let sections = [optionKey, copyMode, passthrough, keybinds]
}

private struct KeymapSettings: View {
    @Environment(AppState.self)
    private var appState

    /// The chords and flags by row id: `HotkeyAction.id`s and the custom
    /// palettes' `PaletteHotkeys.rowID`s together, so the conflict check
    /// sees both tables.
    private let keybinds = Preferences.shared.keybinds

    @State
    private var query = ""
    /// The blocks the user folded. A search folds in its own set, cleared
    /// with each change of the query, so its matches always show and the
    /// folds of the plain list come back when the search ends.
    @State
    private var collapsed: Set<KeymapGroup> = []
    @State
    private var collapsedInSearch: Set<KeymapGroup> = []

    /// A block of the table that folds: one command category, or the
    /// palettes of the installed extensions.
    private enum KeymapGroup: Hashable {
        case category(AppCommand.Category)
        case extensions
    }

    private static let extensionsTitle = String(
        localized: "Extensions",
        comment: "Settings → Keymaps: the group of the keybinds of extension palettes"
    )

    /// Observed so a chord the system refuses to register shows its reason
    /// under the row the moment the toggle or the rebind lands.
    private let globalHotkeys = GlobalHotkeys.shared

    /// Column geometry, shared by every row so the keybind buttons line up
    /// down the table.
    ///
    /// Alignment holds only because every row ends in the SAME children — a
    /// flexible spacer, then two fixed-width boxes — with an explicit
    /// `columnGap`. Both are load-bearing: SwiftUI's default `HStack` spacing
    /// varies with the *types* of the adjacent views (two Texts space
    /// differently than a Text and a Button), and because the spacer pins
    /// everything after it to the trailing edge, one extra child or one wider
    /// trailing view shifts that row's columns out of line with the others.
    /// Don't add a control to a row without giving it a box here. Put a glyph
    /// that comes and goes before the spacer, next to the title.
    private static let columnGap: CGFloat = 8
    private static let keybindColumn: CGFloat = 140
    /// Narrower than the menu button (21 pt, with 4 pt of its own space at
    /// the right of the image). SwiftUI does not compress the button: it
    /// centers it on the box, so the image ends 1 pt inside the row's
    /// trailing inset (measured). A box of 24 pt left about 5 pt of space
    /// there, and a button sized to 16 pt moves the image 3 pt to the left.
    private static let menuColumn: CGFloat = 16
    /// How far the rows of a category sit in from its header row.
    private static let groupIndent: CGFloat = 16

    /// Short enough for a menu item; the precise rule lives in the item's
    /// tooltip rather than a description line under every row.
    fileprivate static let passthroughTitle = String(
        localized: "Pass to TUI",
        comment: "Settings → Keymaps: the row menu item that gives a chord to a full-screen program"
    )
    fileprivate static let passthroughHelp = String(localized: """
    When one of the programs listed at the top of this tab is running in the \
    focused pane, send this chord to it instead of running the action. \
    Everywhere else the action still runs.
    """)

    fileprivate static let globalTitle = String(
        localized: "Global",
        comment: "Settings → Keymaps: the row menu item that registers a chord system-wide"
    )
    fileprivate static let globalHelp = String(localized: """
    Register this chord system-wide, so it runs the action while another app \
    is frontmost. The chord then belongs to Macterm everywhere — no other app \
    can see it, and it can no longer pass through to a program.
    """)

    /// What every row reads, built once for each render of the body: a scan
    /// of every binding for each row parsed about ten thousand chords, which
    /// slowed the pane to open.
    private struct RowContext {
        /// The bindings that share each chord, keyed by
        /// `HotkeyRegistry.conflictKey`, in table order.
        let chords: [String: [(rowID: String, title: String)]]
    }

    private func rowContext() -> RowContext {
        RowContext(chords: bindingsByChord())
    }

    /// The bindings — actions and custom palettes — that share each chord,
    /// keyed by `HotkeyRegistry.conflictKey`, in table order.
    private func bindingsByChord() -> [String: [(rowID: String, title: String)]] {
        var table: [String: [(rowID: String, title: String)]] = [:]
        for action in HotkeyAction.allCases {
            guard let key = HotkeyRegistry.conflictKey(for: keybinds.chord(action.id)) else { continue }
            table[key, default: []].append((action.id, action.title))
        }
        for entry in appState.customPalettes.entries {
            let rowID = PaletteHotkeys.rowID(paletteID: entry.id)
            guard let key = HotkeyRegistry.conflictKey(for: keybinds.chord(rowID)) else { continue }
            table[key, default: []].append((rowID, entry.pill.title))
        }
        return table
    }

    /// Titles of the *other* bindings that share the row `rowID`'s chord,
    /// for the inline conflict message.
    private func conflictPartners(
        forRow rowID: String,
        in table: [String: [(rowID: String, title: String)]]
    ) -> [String] {
        guard let key = HotkeyRegistry.conflictKey(for: keybinds.chord(rowID)) else { return [] }
        return (table[key] ?? []).filter { $0.rowID != rowID }.map(\.title)
    }

    /// The extension palettes the search matches, best first (`Search.rank`,
    /// as every Settings list), in their own Extensions block after every
    /// category.
    private var matchingCustomPalettes: [CustomPaletteStore.Entry] {
        Search.rank(appState.customPalettes.entries, by: query) { entry in
            let rowID = PaletteHotkeys.rowID(paletteID: entry.id)
            let shortcut = keybinds.chord(rowID)
            var fields = [entry.pill.title, Self.extensionsTitle, HotkeyRegistry.displayString(for: shortcut)]
            if !HotkeyRegistry.displaySymbols(for: shortcut).isEmpty { fields.append(shortcut) }
            return fields
        }
    }

    /// Bindable actions grouped by the category of the `AppCommand` they back,
    /// so the keymaps list mirrors the command palette's sectioning instead of
    /// being one long flat list. Categories and actions appear in
    /// `AppCommand.allCases` declaration order (`HotkeyAction.inCommandOrder`),
    /// the palette's own. While searching, only the matches (`Search.rank`
    /// over `HotkeyAction.searchFields`), best first: a category comes in
    /// where its best match ranks, and one left with none drops out.
    private var actionsByCategory: [(category: AppCommand.Category, actions: [HotkeyAction])] {
        var order: [AppCommand.Category] = []
        var grouped: [AppCommand.Category: [HotkeyAction]] = [:]
        let matching = Search.rank(HotkeyAction.inCommandOrder, by: query) {
            $0.searchFields(shortcut: keybinds.chord($0.id))
        }
        for action in matching {
            let category = action.appCommand.category
            if grouped[category] == nil { order.append(category) }
            grouped[category, default: []].append(action)
        }
        return order.map { ($0, grouped[$0] ?? []) }
    }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let context = rowContext()
        return SettingsForm(.keymaps) {
            SettingsFileBanner()
            optionKeySection
            copyModeSection
            passthroughSection

            let groups = actionsByCategory
            let palettes = matchingCustomPalettes
            // One block: the search at its top, then every category as a
            // row that folds open on its keybinds, so the list reads as one
            // table and a long one can be read a category at a time.
            Section(KeymapEntries.keybinds) {
                SettingsSearchField(text: $query, prompt: "Search by action or keybind")
                    .settingsFirstPart(of: KeymapEntries.keybinds)
                if isSearching, groups.isEmpty, palettes.isEmpty {
                    Text("No keybinds match “\(query.trimmingCharacters(in: .whitespaces))”.")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .settingsPart(of: KeymapEntries.keybinds)
                }
                let rows = tableRows(groups: groups, palettes: palettes)
                if !rows.isEmpty { table(rows, context: context).settingsPart(of: KeymapEntries.keybinds) }
            }
        }
        .onChange(of: query) { collapsedInSearch = [] }
        .onAppear { appState.customPalettes.reloadIfChanged() }
    }

    /// A row of the table: the header of a block, or one keybind.
    private enum TableRow: Identifiable {
        case header(KeymapGroup, title: String)
        case action(HotkeyAction)
        case palette(CustomPaletteStore.Entry)

        enum ID: Hashable {
            case group(KeymapGroup)
            case binding(HotkeyBinding)
        }

        var id: ID {
            switch self {
            case let .header(group, _): .group(group)
            case let .action(action): .binding(.action(action))
            case let .palette(entry): .binding(.palette(entry.id))
            }
        }
    }

    /// The rows of the open blocks and the headers of all, in order.
    private func tableRows(
        groups: [(category: AppCommand.Category, actions: [HotkeyAction])],
        palettes: [CustomPaletteStore.Entry]
    ) -> [TableRow] {
        var rows: [TableRow] = []
        for group in groups {
            let id = KeymapGroup.category(group.category)
            rows.append(.header(id, title: group.category.title))
            if isExpanded(id).wrappedValue { rows += group.actions.map(TableRow.action) }
        }
        if !palettes.isEmpty {
            rows.append(.header(.extensions, title: Self.extensionsTitle))
            if isExpanded(.extensions).wrappedValue { rows += palettes.map(TableRow.palette) }
        }
        return rows
    }

    /// The table is one row of the form: an `NSTableView` that reuses its
    /// cells (`KeymapTable`, issue 1609). A grouped form builds all of its
    /// rows at once, also the ones out of view: the 73 keybinds were 1700
    /// AppKit views, and the pane took half a second to open (issue 1438).
    /// The table builds the rows in view, with the space and the separators
    /// of the rows of the form.
    private func table(_ rows: [TableRow], context: RowContext) -> some View {
        let first = rows.first?.id
        let last = rows.last?.id
        return KeymapTable(
            rows,
            kind: { row in if case .header = row { "header" } else { "keybind" } },
            heightKey: { row in heightKey(of: row, isFirst: row.id == first, isLast: row.id == last, context: context) },
            row: { row in
                VStack(spacing: 0) {
                    tableRow(row, context: context)
                        .padding(.top, row.id == first ? 0 : Self.rowPadding)
                        .padding(.bottom, row.id == last ? 0 : Self.rowPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if row.id != last { Divider() }
                }
            }
        )
    }

    /// All that the height of a row depends on, so two rows with equal values
    /// have one height: a title can wrap, the flag glyphs take width, and a
    /// note adds lines.
    private struct TableRowHeight: Hashable {
        let isHeader: Bool
        let isFirst: Bool
        let isLast: Bool
        let title: String
        let global: Bool
        let passthrough: Bool
        /// The texts under a keybind: its conflict and the refusal of the
        /// system.
        let notes: [String]
    }

    private func heightKey(of row: TableRow, isFirst: Bool, isLast: Bool, context: RowContext) -> TableRowHeight {
        let binding: HotkeyBinding
        let title: String
        switch row {
        case let .header(_, header):
            return TableRowHeight(
                isHeader: true, isFirst: isFirst, isLast: isLast, title: header, global: false, passthrough: false, notes: []
            )
        case let .action(action): (binding, title) = (.action(action), action.title)
        case let .palette(entry): (binding, title) = (.palette(entry.id), entry.pill.title)
        }
        var notes = conflictPartners(forRow: binding.id, in: context.chords)
        if let refusal = globalHotkeys.refusals[binding] { notes.append(refusal.message) }
        return TableRowHeight(
            isHeader: false, isFirst: isFirst, isLast: isLast, title: title,
            global: globalBinding(binding).wrappedValue, passthrough: passthroughBinding(binding).wrappedValue, notes: notes
        )
    }

    /// The space of a grouped form above and below a row, measured. The form
    /// itself puts it above the first row and below the last one.
    private static let rowPadding: CGFloat = 10

    @ViewBuilder
    private func tableRow(_ row: TableRow, context: RowContext) -> some View {
        switch row {
        case let .header(group, title): groupHeader(title, isExpanded: isExpanded(group))
        case let .action(action): keymapRow(title: action.title, binding: .action(action), context: context)
        case let .palette(entry): keymapRow(title: entry.pill.title, binding: .palette(entry.id), context: context)
        }
    }

    private var optionKeySection: some View {
        Section {
            Picker(
                selection: Binding(
                    get: { Preferences.shared.terminalOptionAsAlt },
                    set: { Preferences.shared.terminalOptionAsAlt = $0 }
                )
            ) {
                ForEach(OptionAsAlt.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            } label: {
                SettingsRowLabel(KeymapEntries.optionAsAlt)
            }
            .inSettingsFile()
            .settingsRow(KeymapEntries.optionAsAlt)
        }
    }

    private var copyModeSection: some View {
        Section {
            Picker(
                selection: Binding(
                    get: { Preferences.shared.copyModeKeymap },
                    set: { Preferences.shared.copyModeKeymap = $0 }
                )
            ) {
                ForEach(CopyModeKeymap.allCases) { keymap in
                    Text(keymap.displayName).tag(keymap)
                }
            } label: {
                SettingsRowLabel(KeymapEntries.copyModeKeymap)
            }
            .inSettingsFile()
            .settingsRow(KeymapEntries.copyModeKeymap)
        } header: {
            SettingsSectionHeader(KeymapEntries.copyMode, docs: .copyMode)
        }
    }

    private var passthroughSection: some View {
        Section {
            TextField(
                text: Binding(
                    get: { Preferences.shared.passthroughPrograms },
                    set: { Preferences.shared.passthroughPrograms = $0 }
                ),
                prompt: Text(verbatim: "nvim, hx")
            ) {
                SettingsRowLabel(KeymapEntries.passthroughPrograms)
            }
            .inSettingsFile()
            .settingsRow(KeymapEntries.passthroughPrograms)
        } header: {
            SettingsSectionHeader(KeymapEntries.passthrough, docs: .keybinds)
        }
    }

    /// The row that folds a category: its name in the weight of a header,
    /// and a chevron after it that points down while the category is open.
    /// A row of its own and not a `DisclosureGroup`: inside a grouped form,
    /// a disclosure group draws no separators between its rows and does not
    /// indent them.
    private func groupHeader(_ title: String, isExpanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { isExpanded.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: title)
                    .fontWeight(.semibold)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Whether the block `group` shows its rows. A search reads and writes
    /// its own folds (`collapsedInSearch`).
    private func isExpanded(_ group: KeymapGroup) -> Binding<Bool> {
        let searching = isSearching
        return Binding(
            get: { !(searching ? collapsedInSearch : collapsed).contains(group) },
            set: { expanded in
                if searching {
                    if expanded { collapsedInSearch.remove(group) } else { collapsedInSearch.insert(group) }
                } else {
                    if expanded { collapsed.remove(group) } else { collapsed.insert(group) }
                }
            }
        )
    }

    private func globalBinding(_ binding: HotkeyBinding) -> Binding<Bool> {
        let isAlwaysGlobal = if case let .action(action) = binding { action.isAlwaysGlobal } else { false }
        return Binding(
            get: { isAlwaysGlobal || keybinds.global.contains(binding.id) },
            set: { keybinds.setGlobal($0, for: binding.id) }
        )
    }

    private func passthroughBinding(_ binding: HotkeyBinding) -> Binding<Bool> {
        Binding(
            get: { keybinds.passthrough.contains(binding.id) },
            set: { keybinds.setPassthrough($0, for: binding.id) }
        )
    }

    private func clearShortcut(_ binding: HotkeyBinding) {
        keybinds.setChord("none", for: binding.id)
        if HotkeyCaptureState.shared.recording == binding { HotkeyCaptureState.shared.recording = nil }
    }

    /// One row of the table: the title (with a glyph for each flag that is
    /// on, since the flags themselves live in the menu, and a warning glyph
    /// for a conflict), the keybind button, and the row's menu. Action rows
    /// and palette rows both come through here, so their columns cannot
    /// drift apart.
    @ViewBuilder
    private func keymapRow(
        title: String,
        binding: HotkeyBinding,
        context: RowContext
    ) -> some View {
        let rowID = binding.id
        let global = globalBinding(binding)
        let passthrough = passthroughBinding(binding)
        let isAlwaysGlobal = if case let .action(action) = binding { action.isAlwaysGlobal } else { false }
        let partners = conflictPartners(forRow: rowID, in: context.chords)
        let isCapturing = HotkeyCaptureState.shared.recording == binding
        let isUnmapped = HotkeyRegistry.displaySymbols(for: keybinds.chord(rowID)).isEmpty
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: Self.columnGap) {
                Text(title)
                flagGlyphs(global: global.wrappedValue, passthrough: passthrough.wrappedValue)
                // Before the spacer, so a conflict moves no column of its row.
                if !partners.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 0)

                KeybindButton(
                    shortcut: keybinds.chord(rowID),
                    isCapturing: isCapturing,
                    isUnmapped: isUnmapped,
                    onRecord: { HotkeyCaptureState.shared.recording = binding },
                    onClear: { clearShortcut(binding) }
                )
                .frame(width: Self.keybindColumn)
                .background(HotkeyCaptureView(
                    binding: binding,
                    isCapturing: isCapturing,
                    overhang: KeybindButton.badgeOverhang,
                    onClear: { clearShortcut(binding) },
                    onCapture: { keybinds.setChord($0, for: rowID) }
                ))

                KeymapRowMenu(
                    global: global,
                    // The quick terminal is global by construction — shown
                    // ticked so the row tells the truth, disabled because
                    // there is nothing to decide.
                    globalLocked: isAlwaysGlobal,
                    passthrough: passthrough,
                    // An unmapped row has no chord to make global or pass
                    // through, and a live item that does nothing reads as
                    // broken.
                    hasKeybind: !isUnmapped
                )
                .frame(width: Self.menuColumn)
            }

            if !partners.isEmpty {
                Text("Conflicts with \(partners.joined(separator: ", "))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            // A flagged chord the system would not give us. Said here rather
            // than left silent: the binding still works inside Macterm, so
            // nothing looks broken until the user tries it from another app —
            // where the keystroke never reaches us at all.
            if let refusal = globalHotkeys.refusals[binding] {
                Label {
                    Text(refusal.message)
                        .foregroundStyle(.secondary)
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                .font(.system(size: 11))
            }
        }
        .padding(.leading, Self.groupIndent)
        .inSettingsFile()
    }

    /// The flags that are on, as small gray glyphs after the title: with the
    /// toggles inside the row's menu, this is what keeps a Global or a
    /// Pass to TUI keybind visible at a glance.
    @ViewBuilder
    private func flagGlyphs(global: Bool, passthrough: Bool) -> some View {
        if global {
            Image(systemName: "globe")
                .font(.caption)
                .foregroundStyle(.secondary)
                .appKitHelp(verbatim: Self.globalTitle)
        }
        if passthrough {
            Image(systemName: "arrow.turn.down.right")
                .font(.caption)
                .foregroundStyle(.secondary)
                .appKitHelp(verbatim: Self.passthroughTitle)
        }
    }
}

/// The keybind of a Keymaps row: click to record a chord. A mapped one shows
/// a clear badge on its top-trailing corner while hovered or recording. The
/// recording case cannot ride on the hover: the click that starts it ends
/// the hover, which comes back only when the pointer leaves and re-enters.
/// The hover is this view's own state, so moving the pointer down the table
/// redraws one button and not the whole pane.
///
/// The hover comes from `RowHoverTracker`, never `.onHover` (see
/// `SidebarProjectHeader`). The badge is always in the view, and the hover
/// changes only its opacity: a view that comes and goes in a row of the
/// table changes the row's structure. The hover does not decide what a press
/// does (`ClearBadgeButton`). Not private, for `KeybindButtonTests`.
struct KeybindButton: View {
    let shortcut: String
    let isCapturing: Bool
    let isUnmapped: Bool
    let onRecord: () -> Void
    let onClear: () -> Void

    @Environment(\.isEnabled)
    private var isEnabled
    @State
    private var isHovered = false
    @State
    private var isBadgePressed = false

    var body: some View {
        Button(action: onRecord) {
            Text(verbatim: isCapturing
                ? String(localized: "Press keys...", comment: "Settings → Keymaps: the keybind button while it records a chord")
                : HotkeyRegistry.displayString(for: shortcut))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(textStyle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .accessibilityHint(Text("Click, then press the keys. Press Delete to clear the keybind."))
        .overlay {
            Color.clear
                .appKitHelp("Click, then press the keys. Press Delete to clear the keybind.")
                .padding(.trailing, isUnmapped ? 0 : Self.badgeWidth)
        }
        .overlay(alignment: .topTrailing) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(isBadgePressed ? .primary : .secondary)
                .background(Circle().fill(.background))
                .opacity(showsBadge ? 1 : 0)
                .accessibilityHidden(true)
                .overlay(ClearBadgeButton(isHidden: isUnmapped, isPressed: $isBadgePressed, action: onClear))
                .offset(x: Self.badgeOverhang, y: -Self.badgeOverhang)
                .appKitHelp(verbatim: isUnmapped ? "" : String(localized: "Clear the keybind"))
                .accessibilityHidden(isUnmapped)
        }
        // The tracked area reaches past the button by the badge's overhang,
        // so the pointer on the badge's outer part keeps it shown.
        .background(RowHoverTracker(isHovered: $isHovered).padding(-Self.badgeOverhang))
    }

    static let badgeOverhang: CGFloat = 5
    /// The width of the clear badge, measured. The keybind's help leaves out
    /// this strip at its trailing edge: where two help views overlap, AppKit
    /// shows either text (UI review 1218). Both help areas follow
    /// `isUnmapped`, not the hover: the pointer comes onto the badge before
    /// SwiftUI applies the hover, and AppKit keeps the help that it found
    /// first. The pointer over the badge is always a hover, so the badge
    /// shows where its help is.
    static let badgeWidth: CGFloat = 15

    /// A style of its own takes away the dim text of a button that is off.
    private var textStyle: AnyShapeStyle {
        if !isEnabled { return AnyShapeStyle(Color(nsColor: .disabledControlTextColor)) }
        return isUnmapped && !isCapturing ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }

    private var showsBadge: Bool {
        (isHovered || isCapturing) && !isUnmapped && isEnabled
    }
}

/// The part of the clear badge that takes the press. The badge that the user
/// sees is under it.
///
/// It has one rule. A press that activates the app or makes the window the key
/// window does only that. Each other press on the badge of a mapped keybind
/// clears it, also before the hover shows the badge. AppKit applies the rule to
/// each mouse-down (`acceptsFirstMouse`), so no state of the view can be late.
/// `allowsWindowActivationEvents(false)` on a SwiftUI button also dropped the
/// first press after the window was activated (UI review 1231), and macOS 14
/// does not have it. Not private, for `KeybindButtonTests`.
struct ClearBadgeButton: NSViewRepresentable {
    let isHidden: Bool
    @Binding
    var isPressed: Bool
    let action: () -> Void

    func makeNSView(context _: Context) -> PressButton {
        PressButton()
    }

    func updateNSView(_ button: PressButton, context: Context) {
        button.isHidden = isHidden
        button.isEnabled = context.environment.isEnabled
        (button.cell as? PressCell)?.onHighlight = { isPressed = $0 }
        button.onPress = action
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: PressButton, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    final class PressButton: NSButton {
        var onPress: () -> Void = {}

        init() {
            super.init(frame: .zero)
            cell = PressCell()
            title = ""
            isTransparent = true
            target = self
            action = #selector(press)
            setAccessibilityLabel(String(localized: "Clear the keybind"))
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
            false
        }

        /// The circle of the badge. The field under it takes the other presses,
        /// and all presses while there is no keybind to clear.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard !isHidden, NSBezierPath(ovalIn: bounds).contains(convert(point, from: superview)) else { return nil }
            return self
        }

        @objc
        private func press() {
            onPress()
        }
    }

    /// The button draws nothing, so the badge under it shows the press. AppKit
    /// reports a press to the cell only, also when the pointer leaves the
    /// button and comes back.
    final class PressCell: NSButtonCell {
        var onHighlight: (Bool) -> Void = { _ in }

        override func highlight(_ flag: Bool, withFrame cellFrame: NSRect, in controlView: NSView) {
            super.highlight(flag, withFrame: cellFrame, in: controlView)
            onHighlight(flag)
        }
    }
}

/// The ⋯ menu of a Keymaps row: Global and Pass to TUI. Clearing is a bare
/// Delete while the row records (`HotkeyCaptureView`) or the keybind's clear
/// badge (`KeybindButton`), not an item here: a menu indents every title to
/// its checkmark column, so a Clear Keybind item could not sit flush left.
///
/// AppKit, not a SwiftUI `Menu`: on macOS 26 and later a menu drops its
/// checkmark column while no item is checked, so the titles sat flush left
/// and jumped right the moment an option went on. A blank `offStateImage`
/// on every item keeps the column, and SwiftUI has no way to set one
/// (`showsStateColumn` is already true and does not help).
private struct KeymapRowMenu: NSViewRepresentable {
    var global: Binding<Bool>
    var globalLocked: Bool
    var passthrough: Binding<Bool>
    var hasKeybind: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    /// One image for every row. The pane makes a menu for each keybind, and
    /// the symbol lookup was a measurable part of opening it.
    private static let faceImage = NSImage(
        systemSymbolName: "ellipsis.circle",
        accessibilityDescription: String(localized: "Keybind options")
    )

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.imagePosition = .imageOnly
        (button.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        button.toolTip = String(localized: "Keybind options")
        // A pull-down shows its first item as the button and never lists it.
        let face = NSMenuItem()
        face.image = Self.faceImage
        button.menu?.addItem(face)
        button.menu?.autoenablesItems = false
        button.menu?.delegate = context.coordinator
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        button.isEnabled = context.environment.isEnabled
    }

    @MainActor
    final class Coordinator: NSObject, NSMenuDelegate {
        var parent: KeymapRowMenu

        init(_ parent: KeymapRowMenu) {
            self.parent = parent
        }

        /// Built at each open, so the checkmarks read the bindings as they
        /// are now and not as they were when the row was drawn.
        func menuNeedsUpdate(_ menu: NSMenu) {
            while menu.numberOfItems > 1 {
                menu.removeItem(at: 1)
            }
            let globalItem = item(KeymapSettings.globalTitle, help: KeymapSettings.globalHelp, action: #selector(toggleGlobal))
            globalItem.state = parent.global.wrappedValue ? .on : .off
            globalItem.isEnabled = parent.hasKeybind && !parent.globalLocked
            let passthroughItem = item(
                KeymapSettings.passthroughTitle,
                help: KeymapSettings.passthroughHelp,
                action: #selector(togglePassthrough)
            )
            passthroughItem.state = parent.passthrough.wrappedValue ? .on : .off
            passthroughItem.isEnabled = parent.hasKeybind
            menu.addItem(globalItem)
            menu.addItem(passthroughItem)
        }

        private func item(_ title: String, help: String?, action: Selector) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.toolTip = help
            item.offStateImage = NSImage(size: item.onStateImage?.size ?? NSSize(width: 12, height: 12))
            return item
        }

        @objc
        private func toggleGlobal() {
            parent.global.wrappedValue.toggle()
        }

        @objc
        private func togglePassthrough() {
            parent.passthrough.wrappedValue.toggle()
        }
    }
}

// MARK: - Updates

enum UpdatesEntries {
    static let channelChoice = SettingsEntry(
        "Update channel",
        otherDescriptions: UpdateChannel.allCases.map(\.summaryText),
        words: "beta, stable, nightly, prerelease"
    )
    static let check = SettingsEntry(
        "Check for Updates Now",
        description: "Macterm checks for updates each day and downloads them automatically.",
        words: "upgrade, download, new version, auto-update"
    )
    static let channel = SettingsSection("Channel", [channelChoice, check])

    static let currentVersion = SettingsEntry("Current version", words: "build, about")
    static let releaseNotes = SettingsEntry("Release notes", words: "changelog, what's new, changes")
    static let version = SettingsSection("Version", [currentVersion, releaseNotes])

    static let sections = [channel, version]
}

private struct UpdatesSettings: View {
    /// `Updater` is `@Observable`; read the singleton directly (Observation
    /// tracks the `canCheckForUpdates` read in `body`).
    private var updater: Updater { .shared }
    @State
    private var updateChannel: String = Updater.shared.updateChannel.rawValue

    var body: some View {
        SettingsForm(.updates) {
            // The channel governs which updates any check can see, so the
            // manual check is in the same section. Updates have no toggle:
            // `UpdatePolicy` keeps them automatic.
            Section(UpdatesEntries.channel) {
                Picker(selection: $updateChannel) {
                    ForEach(UpdateChannel.allCases) { option in
                        Text(option.displayName).tag(option.rawValue)
                    }
                } label: {
                    Text(UpdatesEntries.channelChoice.title)
                    Text((UpdateChannel(rawValue: updateChannel) ?? .stable).summary)
                        .settingsDescription()
                }
                .onChange(of: updateChannel) { _, v in
                    updater.updateChannel = UpdateChannel(rawValue: v) ?? .stable
                }
                .settingsRow(UpdatesEntries.channelChoice)

                // This row has no title, so the description is the label.
                // `settingsDescription()` would show it in the title font.
                // `.disabled` is on the button only: a Debug build never
                // starts the updater, and the description stays true while a
                // check runs, so it must not dim.
                LabeledContent {
                    Button {
                        updater.checkForUpdates()
                    } label: {
                        Text(UpdatesEntries.check.title)
                    }
                    .disabled(!updater.canCheckForUpdates)
                } label: {
                    UpdatesEntries.check.description.map { Text($0).settingsSecondaryText() }
                }
                .settingsRow(UpdatesEntries.check)
            }

            Section(UpdatesEntries.version) {
                LabeledContent {
                    Text(verbatim: Self.bundleVersionString)
                } label: {
                    SettingsRowLabel(UpdatesEntries.currentVersion)
                }
                .settingsRow(UpdatesEntries.currentVersion)
                Link(destination: ReleaseNotes.current) { Text(UpdatesEntries.releaseNotes.title) }
                    .settingsRow(UpdatesEntries.releaseNotes)
            }
        }
    }

    private static var bundleVersionString: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        let commit = Bundle.main.infoDictionary?["GitCommit"] as? String ?? ""
        // Hide the placeholder — it only survives into dev builds that don't
        // go through scripts/build.sh (swift run, Xcode previews, etc.).
        let looksReal = !commit.isEmpty && commit != "GIT_COMMIT_PLACEHOLDER"
        return looksReal ? "\(short) (\(commit))" : short
    }
}
