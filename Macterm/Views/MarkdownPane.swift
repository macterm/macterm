import AppKit
import SwiftUI

/// A pane that shows a Markdown file (design/019 §2): the document view of
/// issue 1006, in place of a terminal. It splits, zooms, moves and closes as
/// a terminal pane does. The content of this host owns the view
/// (`DocumentContent`), so a tab switch keeps its place.
struct MarkdownPane: View {
    let pane: Pane
    let surface: PaneSurface
    let document: DocumentContent
    let focused: Bool
    let isZoomed: Bool
    let onFocus: () -> Void
    let onSplitRequest: (SplitDirection, SplitPosition) -> Void
    let onZoomRequest: () -> Void
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    var body: some View {
        if let url = pane.markdownURL {
            VStack(spacing: 0) {
                MarkdownDocument(
                    pane: pane,
                    surface: surface,
                    document: document,
                    url: url,
                    focused: focused,
                    isZoomed: isZoomed,
                    onFocus: onFocus,
                    onSplitRequest: onSplitRequest,
                    onZoomRequest: onZoomRequest
                )
                .overlay(alignment: .topTrailing) {
                    // The row of the Zoomed pill: Edit, Back after a link,
                    // Zoomed, then the badge of a lost connection, as in a
                    // terminal pane. What's New and a file that cannot be
                    // opened have no Edit.
                    HStack(spacing: 6) {
                        if !pane.showsWhatsNew, document.canEdit {
                            ModePill(
                                title: String(localized: "Edit", comment: "Pill of a Markdown pane: open the file in the editor"),
                                systemImage: "pencil",
                                help: String(localized: "Open the file in the editor")
                            ) { act { document.markdownView?.edit() } }
                        }
                        if document.canGoBack {
                            ModePill(
                                title: String(localized: "Back", comment: "Pill of a Markdown pane after a link"),
                                systemImage: "chevron.backward",
                                help: String(localized: "Go back to the earlier file")
                            ) { act { document.markdownView?.goBack() } }
                                .transition(.opacity)
                        }
                        if isZoomed {
                            ZoomIndicator { act(onZoomRequest) }
                                .transition(.opacity)
                        }
                        if let badge = pane.remoteLinkBadge {
                            RemoteLinkPill(badge: badge)
                                .transition(.opacity)
                        }
                    }
                    .modifier(PanePillRow(surface: surface, barHeight: document.findBarHeight))
                    // The find bar shows and goes at once, so the row moves at
                    // once too. With an animation it slides across Done.
                    .animation(nil, value: document.findBarHeight)
                    .animation(reduceMotion ? nil : PaletteMotion.animation, value: pane.remoteLinkBadge)
                    .animation(reduceMotion ? nil : PaletteMotion.animation, value: document.canGoBack)
                }
                if pane.showsWhatsNew {
                    WhatsNewSessionsBar()
                }
            }
            .onChange(of: pane.id, initial: true) { _ = RemoteHosts.shared.host(of: pane) }
        } else {
            MarkdownPanePlaceholder(file: pane.markdownFile ?? "", onFocus: onFocus)
        }
    }

    /// The action of a pill. A click on a SwiftUI button over the document
    /// takes the keys from it and gives them to no view, so ⌘F then did nothing
    /// (issue 1292). The document gets them back before the action, because
    /// the action can give them to another pane (the editor).
    private func act(_ action: () -> Void) {
        document.markdownView?.focus()
        action()
    }
}

/// The bar under What's New (design 019 §7): one line and End Old Sessions,
/// only while old v1 sessions run on the user's hosts. It stays at the
/// bottom edge while the document scrolls. A click hides it, and closing
/// the pane ends nothing.
private struct WhatsNewSessionsBar: View {
    @Environment(AppState.self)
    private var appState: AppState?

    var body: some View {
        // The quick terminal's hosting view carries no environment.
        if let state = appState ?? QuickTerminalService.shared.appDelegate?.appState, state.showsEndOldSessionsBar {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Text("The old sessions on your remote hosts still run.")
                    Spacer()
                    Button("End Old Sessions") { state.endOldHostSessions() }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(.bar)
        }
    }
}

/// A pane whose file has no URL (`Pane.markdownURL` is nil). The pane shows
/// the path, and a click focuses it.
private struct MarkdownPanePlaceholder: View {
    let file: String
    let onFocus: () -> Void

    var body: some View {
        Text(verbatim: file)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture(perform: onFocus)
    }
}

/// The document view of one host, in a container that SwiftUI can make and
/// drop: the view itself belongs to the content.
private struct MarkdownDocument: NSViewRepresentable {
    let pane: Pane
    let surface: PaneSurface
    let document: DocumentContent
    let url: URL
    let focused: Bool
    let isZoomed: Bool
    let onFocus: () -> Void
    let onSplitRequest: (SplitDirection, SplitPosition) -> Void
    let onZoomRequest: () -> Void
    @Environment(AppState.self)
    private var appState: AppState?
    @Environment(ProjectStore.self)
    private var projectStore: ProjectStore?
    @Environment(\.modelWriter)
    private var writer

    final class Coordinator {
        var wasFocused = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> MarkdownHostView {
        let host = MarkdownHostView()
        guard let view = document.ensureMarkdownView() else { return host }
        configure(view)
        host.adopt(view)
        context.coordinator.wasFocused = focused
        if focused {
            // The host is not in its window yet.
            DispatchQueue.main.async { [surface] in FocusRestoration.restoreFocusWhenAttached(surface) }
        }
        return host
    }

    func updateNSView(_ host: MarkdownHostView, context: Context) {
        guard let view = document.ensureMarkdownView() else { return }
        configure(view)
        host.adopt(view)
        // Another window followed a link in this pane, or a client changed
        // the file (`pane.set`). A file on a lost host comes later, with
        // `onNavigate`.
        let isOther = view.url != url
        view.open(url)
        if isOther {
            // Not in this update: the pill of the body reads the value.
            DispatchQueue.main.async { [weak view, weak document] in
                guard let view else { return }
                document?.canGoBack = view.canGoBack
            }
        }
        host.updateBackground()
        let wasFocused = context.coordinator.wasFocused
        context.coordinator.wasFocused = focused
        if focused, !wasFocused {
            pane.markSeen()
            FocusRestoration.restoreFocusWhenAttached(surface)
        }
    }

    static func dismantleNSView(_: MarkdownHostView, coordinator _: Coordinator) {
        // The content owns the document view; `PaneSurface.destroy` ends it.
    }

    private func configure(_ view: MarkdownView) {
        let pane = pane
        view.onFocus = { [weak view] in
            if let window = view?.window { FocusRestoration.terminalTookKeys(in: window) }
            onFocus()
        }
        view.onNavigate = { [weak view, weak document, weak writer] in
            guard let view else { return }
            document?.canGoBack = view.canGoBack
            // The model has the file already. What's New keeps its name
            // there, not a path into this build of the app.
            if view.url == pane.markdownURL { return }
            // Back can go to What's New after a client changed the file.
            let file = view.url == WhatsNew.fileURL() ? Pane.whatsNewFile : view.url.path(percentEncoded: false)
            writer?.paneSet(pane.id, markdown: file)
        }
        view.openInEditor = { [weak appState, weak projectStore] url in
            // The quick terminal's hosting view carries no environment.
            let delegate = QuickTerminalService.shared.appDelegate
            guard let state = appState ?? delegate?.appState else { return }
            let projects = (projectStore ?? delegate?.projectStore)?.projects ?? []
            state.openInEditor(url.path(percentEncoded: false), from: pane, projects: projects)
        }
        view.onEscape = {}
        view.contextMenu = { view in
            MarkdownPaneMenu.make(
                for: view,
                isZoomed: isZoomed,
                opensFile: !pane.showsWhatsNew,
                onSplit: onSplitRequest,
                onZoom: onZoomRequest
            )
        }
    }
}

/// The container of a document view. Each host that SwiftUI makes for the
/// same pane asks for the view; the one in a window keeps it, as
/// `ScrollHostView` does for a terminal.
final class MarkdownHostView: NSView {
    private weak var document: MarkdownView?

    /// The window's background shows through the text (design/019 §2). If
    /// the contrast of the system text color to it is less than 4.5, the pane
    /// draws the system text background. `window-theme` can give this result,
    /// and so can the tint of a program.
    static func needsTextBackground(text: NSColor, window: NSColor) -> Bool {
        guard let text = text.usingColorSpace(.sRGB), let window = window.usingColorSpace(.sRGB) else { return false }
        return text.contrastRatio(with: window) < 4.5
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // The document view can be larger than a host that has no size yet.
        clipsToBounds = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(configDidChange), name: .mactermConfigDidChange, object: nil
        )
    }

    @objc
    private func configDidChange() {
        updateBackground()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    /// Takes the document view. A host that SwiftUI just made has no size
    /// when it goes into its window, and gets it in the window's layout. The
    /// view keeps its size until then (`resizeSubviews`), which is the size
    /// of the pane in the usual case, so a tab switch does not wrap the text
    /// at no width and then at the width of the pane again (issue 1612).
    func adopt(_ view: MarkdownView) {
        document = view
        guard view.superview !== self, window != nil || view.superview == nil else { return }
        view.removeFromSuperview()
        view.autoresizingMask = []
        view.setFrameOrigin(.zero)
        if !bounds.isEmpty { view.setFrameSize(bounds.size) }
        addSubview(view)
        updateBackground()
    }

    /// The document view has the host's size, but never no size.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        guard let document, document.superview === self, !bounds.isEmpty else { return }
        document.frame = bounds
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, let document { adopt(document) }
        updateBackground()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    func updateBackground() {
        guard let window else { return }
        var color: NSColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if Self.needsTextBackground(text: .labelColor, window: MactermTheme.nsBg(for: window)) {
                color = NSColor.textBackgroundColor.usingColorSpace(.sRGB)
            }
        }
        layer?.backgroundColor = color?.cgColor
    }
}

/// The right-click menu of a Markdown pane (design/019 §2): Back, Forward,
/// Copy, Open in Editor and Open with Default App (neither for What's New, and
/// no default app for a file on a host), Reload,
/// then the split items of a terminal pane, and Reset Zoom while the document
/// is zoomed.
@MainActor
enum MarkdownPaneMenu {
    static func make(
        for view: MarkdownView,
        isZoomed: Bool,
        opensFile: Bool = true,
        onSplit: @escaping (SplitDirection, SplitPosition) -> Void,
        onZoom: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionMenuItem(String(localized: "Back"), enabled: view.canGoBack) { [weak view] in view?.goBack() })
        menu.addItem(ActionMenuItem(String(localized: "Forward"), enabled: view.canGoForward) { [weak view] in view?.goForward() })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(String(localized: "Copy"), enabled: view.hasSelection) { [weak view] in
            view?.textView.copy(nil)
        })
        // What's New is a file of the app: the user does not edit it.
        if opensFile {
            menu.addItem(ActionMenuItem(String(localized: "Open in Editor"), enabled: view.canEdit) { [weak view] in view?.edit() })
        }
        // An app of this Mac cannot open a file on a host.
        if opensFile, view.url.isFileURL {
            menu.addItem(ActionMenuItem(String(localized: "Open with Default App"), enabled: view.canEdit) { [weak view] in
                guard let view else { return }
                NSWorkspace.shared.open(view.url)
            })
        }
        menu.addItem(ActionMenuItem(String(localized: "Reload")) { [weak view] in view?.reload() })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(String(localized: "Split Right"), hotkey: .splitRight) { onSplit(.horizontal, .second) })
        menu.addItem(ActionMenuItem(String(localized: "Split Left")) { onSplit(.horizontal, .first) })
        menu.addItem(ActionMenuItem(String(localized: "Split Down"), hotkey: .splitDown) { onSplit(.vertical, .second) })
        menu.addItem(ActionMenuItem(String(localized: "Split Up")) { onSplit(.vertical, .first) })
        menu.addItem(.separator())
        menu.addItem(ActionMenuItem(
            isZoomed ? String(localized: "Restore Pane") : String(localized: "Zoom Pane"),
            hotkey: .zoomPane,
            action: onZoom
        ))
        // The pinch zoom of the document, as in the menu of a terminal pane.
        if view.isZoomed {
            menu.addItem(ActionMenuItem(String(localized: "Reset Zoom"), hotkey: .resetZoom) { [weak view] in view?.resetZoom() })
        }
        return menu
    }
}

/// A menu item that runs a closure.
@MainActor
final class ActionMenuItem: NSMenuItem {
    private let run: () -> Void

    /// `hotkey` shows the current binding of that action at the right edge.
    init(_ title: String, enabled: Bool = true, hotkey: HotkeyAction? = nil, action run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(runAction), keyEquivalent: "")
        target = self
        isEnabled = enabled
        if let hotkey { HotkeyMenuSync.apply(hotkey, to: self) }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    @objc
    private func runAction() {
        run()
    }
}
