import AppKit
import CoreText
import GhosttyKit
import os
import QuartzCore

private let logger = Logger(subsystem: appBundleID, category: "GhosttyTerminalNSView")

final class GhosttyTerminalNSView: NSView, ScrollbarSurface {
    /// In a `.fullSizeContentView` window AppKit keeps a titlebar-height drag
    /// band at the top (the area above `contentLayoutRect`), and a click there
    /// moves the window whenever the hit-tested view answers true — NSView's
    /// default for non-opaque views. With Hide Title Bar on (#226) the
    /// terminal's top rows sit inside that band, so the default turned clicks
    /// there into window drags and the surface never saw them. Ghostty solves
    /// this by overriding `contentLayoutRect` on its NSWindow subclass; we
    /// don't own SwiftUI's window class, so we answer per-view instead — same
    /// idea as Ghostty's `NonDraggableHostingView`. Unconditional: a click on
    /// the terminal should always be terminal input, never a window drag.
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: - Accessibility

    /// Expose the focused terminal as an editable text target to accessibility
    /// clients such as VoiceOver and dictation tools, matching Ghostty.app.
    override func isAccessibilityElement() -> Bool {
        true
    }

    override func accessibilityRole() -> NSAccessibility.Role? {
        .textArea
    }

    override func accessibilityHelp() -> String? {
        String(localized: "Terminal content area")
    }

    override func accessibilityValue() -> Any? {
        cachedAccessibilityScreenContents()
    }

    override func accessibilitySelectedTextRange() -> NSRange {
        selectedRange()
    }

    override func accessibilitySelectedText() -> String? {
        selectedText()
    }

    /// The text of the surface's selection, nil when there is none.
    func selectedText() -> String? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let pointer = text.text else { return nil }
        let selectedText = String(cString: pointer)
        return selectedText.isEmpty ? nil : selectedText
    }

    override func accessibilityNumberOfCharacters() -> Int {
        cachedAccessibilityScreenContents().count
    }

    override func accessibilityVisibleCharacterRange() -> NSRange {
        NSRange(location: 0, length: cachedAccessibilityScreenContents().count)
    }

    override func accessibilityLine(for index: Int) -> Int {
        let content = cachedAccessibilityScreenContents()
        return String(content.prefix(index)).components(separatedBy: .newlines).count - 1
    }

    override func accessibilityString(for range: NSRange) -> String? {
        let content = cachedAccessibilityScreenContents()
        guard let swiftRange = Range(range, in: content) else { return nil }
        return String(content[swiftRange])
    }

    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        guard let surface, let plainString = accessibilityString(for: range) else { return nil }
        var attributes: [NSAttributedString.Key: Any] = [:]
        if let fontRaw = ghostty_surface_quicklook_font(surface) {
            let font = Unmanaged<CTFont>.fromOpaque(fontRaw)
            attributes[.font] = font.takeUnretainedValue()
            font.release()
        }
        return NSAttributedString(string: plainString, attributes: attributes)
    }

    private func cachedAccessibilityScreenContents() -> String {
        let now = ContinuousClock.now
        if let cache = accessibilityScreenContentsCache, now < cache.expiresAt {
            return cache.contents
        }
        let contents = readText(scrollback: true) ?? ""
        accessibilityScreenContentsCache = (contents, now + .milliseconds(500))
        return contents
    }

    /// Weak registry of every live instance so global operations (e.g. config
    /// reload) can iterate without a central cache.
    @MainActor private static let liveViews = NSHashTable<GhosttyTerminalNSView>.weakObjects()
    @MainActor
    static func allLiveViews() -> [GhosttyTerminalNSView] {
        liveViews.allObjects
    }

    nonisolated(unsafe) private(set) var surface: ghostty_surface_t?
    private let workingDirectory: String
    /// The command the shell runs when it starts (`PaneStartCommand`). nil
    /// for a plain shell.
    let start: PaneStartCommand?
    /// Shell binary to launch as the surface's program. nil → libghostty's
    /// default (resolved from the ghostty config / login shell).
    private let shell: String?
    /// Extra environment variables for the spawned shell.
    private let env: [String: String]?
    /// The pane's session name. The surface's shell runs in the server's
    /// session of this name, so it survives app quit and the same name
    /// attaches again on relaunch. For a remote pane the same name names the
    /// session on the host's server.
    ///
    /// Empty for a pane that shows a Markdown file. No caller makes a view
    /// for one; if one does, the view makes no surface (`createSurface`).
    let sessionName: String
    /// Stable identity for view-lifetime coordination. Unlike an object address,
    /// this cannot be reused when a surface is destroyed and recreated.
    let paneID: UUID

    /// The parsed `[user@]host:dir` spec when this pane belongs to a remote
    /// project (#104); nil for local panes. A remote surface runs from a
    /// channel on the host's link (`RemotePaneDriver`), never from a local
    /// session.
    let remoteSpec: ProjectPath?

    /// Whether this surface belongs to a remote project. Read by the poll
    /// and title paths, which must not treat the local `ssh` client as the
    /// pane's real foreground process.
    var isRemote: Bool { remoteSpec != nil }

    /// Whether this surface runs from a session of the local server (a
    /// channel surface). False for a plain shell (no bundled server, or a
    /// bypass), also when a palette command wraps that shell. Its own
    /// `foregroundPID` and tty are then the pane's real ones.
    var runsInLocalSession: Bool { remoteSpec == nil && channelRuntime != nil }

    /// The channel that feeds this surface, when it runs from one
    /// (`startChannel`). Read on libghostty's io thread by the manual
    /// callbacks: set before the first byte, cleared before the surface is
    /// freed.
    nonisolated(unsafe) private var channelRuntimeStorage: ChannelRuntime?
    private let channelRuntimeLock = NSLock()
    nonisolated var channelRuntime: ChannelRuntime? {
        get {
            channelRuntimeLock.lock()
            defer { channelRuntimeLock.unlock() }
            return channelRuntimeStorage
        }
        set {
            channelRuntimeLock.lock()
            channelRuntimeStorage = newValue
            channelRuntimeLock.unlock()
        }
    }

    /// Whether the pane's session sends the facts of this surface's output
    /// (marks, bell, title). Then libghostty's callbacks for them do
    /// nothing here: the pane hears the session once (`Pane.receiveLinkEvent`).
    /// False with no session, and as `PaneLink.sendsFacts(to:)` says for a
    /// plain ssh shell and a v1 session.
    var sessionSendsFacts: Bool {
        guard let host = channelRuntime?.host, let link = host.link else { return false }
        return link.sendsFacts(to: host)
    }

    /// Whether the pane's session sends this surface's folder
    /// (`PaneLink.sendsFolder(to:)`). False with no session.
    var sessionSendsFolder: Bool {
        guard let host = channelRuntime?.host, let link = host.link else { return false }
        return link.sendsFolder(to: host)
    }

    /// Whether libghostty's OSC 9 and OSC 777 notification posts for the
    /// pane from this surface. Not when the session sends `notification`.
    /// A session of an older build sends none: then only the surface of the
    /// channel that the link reads posts, so the pane posts each one once.
    var postsOwnNotifications: Bool {
        guard sessionSendsFacts, let host = channelRuntime?.host, let link = host.link else { return true }
        return !host.sessionSendsNotifications && link.readsMessages(from: host)
    }

    /// The pane's session ended (its shell exited, or it is gone). Set on the
    /// main actor before `onProcessExit` runs.
    var sessionEnded = false

    /// Heap buffers backing the `const char*` fields of the surface config —
    /// notably `initial_input`, which libghostty writes to the pty
    /// asynchronously after the child spawns, so the buffer must outlive
    /// `ghostty_surface_new`. Retained here and freed in `destroySurface`.
    nonisolated(unsafe) private var configCStrings: [UnsafeMutablePointer<CChar>] = []

    /// Fires on each OSC title with the reported string: the session's
    /// `title` message, or libghostty's when the session sends none.
    /// Whether the string is *used* for naming is the pane's call
    /// (`Pane.receiveReportedTitle` gates on the session's foreground).
    var onTitleChange: ((String) -> Void)?

    /// Deliver a title reported by libghostty (OSC 0/2 / `SET_TITLE`).
    /// Called by `GhosttyCallbacks`. A surface whose session sends its title
    /// takes that one, which the session coalesces.
    func surfaceDidReportTitle(_ title: String) {
        guard !sessionSendsFacts else { return }
        onTitleChange?(title)
    }

    func surfaceDidUpdateScrollbar(total: UInt64, offset: UInt64, len: UInt64) {
        // Renderer-driven, so it's suppressed while occluded. It feeds only the
        // overlay scrollbar UI.
        lastScrollbarSnapshot = ScrollbarSnapshot(total: total, offset: offset, len: len)
        onScrollbarUpdate?(total, offset, len)
    }

    func surfaceDidRender() {
        onTerminalRender?()
    }

    /// The background that a program set (OSC 11, or OSC 21), until it
    /// resets it. It is stronger evidence than pixel inference. A reload of
    /// the config does not drop it: a config update changes only the default.
    /// A reset is the `reset` flag of libghostty's report, never a report
    /// whose numbers are the config's: those numbers are read in the color
    /// space of the Display P3 setting, and on the side of a split theme that
    /// the surface had then.
    private(set) var reportedBackgroundColor: NSColor?
    var sampledDominantBackgroundColor: NSColor?

    /// Whether the finished frame carries something the *viewer* drew over the
    /// screen model rather than something the terminal painted.
    ///
    /// Selection is the only such overlay libghostty exposes, and it lands in
    /// the frame as an ordinary cell background at the same opacity a TUI's own
    /// paint gets — so no statistic over the composite can separate the two,
    /// and only the terminal's own answer can. Any future overlay belongs here
    /// beside it rather than in the sampler.
    /// Whether this surface is showing a session whose pty is sized by a
    /// DIFFERENT pane — a zmx non-leader mirror (#345).
    ///
    /// Distinct from `hasViewerOverlay` even though both make a frame
    /// untrustworthy to infer from: nothing is drawn over the screen model
    /// here, the model itself was laid out for another pane's geometry, so the
    /// painted region says more about the leader's window than about what this
    /// terminal's background is. Pushed in by `TerminalPane.configure` because
    /// the NSView has no back-reference to its `Pane`, the same seam the
    /// keybind-passthrough policy uses.
    var rendersForeignGeometry = false

    /// A remote pane whose connection is lost: the surface takes the config
    /// with the disabled cursor (`GhosttyApp.config(disabledCursor:)`), so
    /// that the cursor says the pane takes no input. Set from the pane
    /// (`Pane.looksRemoteLinkLost`: lost, or on a quiet roaming link) by
    /// `TerminalSurface`.
    var isCursorDisabled = false {
        didSet {
            guard isCursorDisabled != oldValue else { return }
            applyCursorConfig()
        }
    }

    private func applyCursorConfig() {
        guard let surface, let config = GhosttyApp.shared.config(disabledCursor: isCursorDisabled) else { return }
        ghostty_surface_update_config(surface, config)
    }

    var hasViewerOverlay: Bool {
        guard let surface else { return false }
        return ghostty_surface_has_selection(surface)
    }

    /// The color space of the colors that a program reports (OSC 11). See
    /// `GhosttyApp.programColorSpace`.
    var programColorSpace: NSColorSpace {
        GhosttyApp.shared.programColorSpace
    }

    /// Reads the numbers of the reported color again in `space`, after a
    /// change of the color space (`AdaptiveTerminalChrome.colorSpaceDidChange`):
    /// the renderer reads the same numbers in the new space.
    func readReportedColor(in space: NSColorSpace) {
        guard let color = reportedBackgroundColor else { return }
        reportedBackgroundColor = color.withNumbers(in: space)
    }

    /// The places in this view that the frame on its layer paints. The renderer
    /// draws from the top left corner of the layer, also while the frame has
    /// another size than the view. Read one time for each frame, and only when
    /// a tint can have a hole here (`AdaptiveTerminalChrome.presentation`).
    func framePaint(minimumAlpha: UInt8) -> [CGRect] {
        if let last = lastFramePaint, last.frame == shownFrame, last.minimumAlpha == minimumAlpha {
            return last.pixels.map(rect(ofFramePixels:))
        }
        guard let frame = layer?.contents as? IOSurface, let size = surfaceSize else { return [] }
        let pixels = TerminalFramePaint.rects(
            in: frame,
            cell: (width: Int(size.cell_width_px), height: Int(size.cell_height_px)),
            minimumAlpha: minimumAlpha
        )
        lastFramePaint = FramePaint(frame: shownFrame, minimumAlpha: minimumAlpha, pixels: pixels)
        return pixels.map(rect(ofFramePixels:))
    }

    /// What `framePaint` read, and from which frame (`shownFrame`).
    private struct FramePaint {
        let frame: Int
        let minimumAlpha: UInt8
        let pixels: [CGRect]
    }

    private var lastFramePaint: FramePaint?

    private func rect(ofFramePixels pixels: CGRect) -> CGRect {
        TerminalFramePaint.rect(
            ofPixels: pixels, in: bounds, scale: max(layer?.contentsScale ?? 1, 1), map: pictureZoom.layerMap
        )
    }

    func surfaceDidChangeBackgroundColor(_ color: NSColor) {
        reportedBackgroundColor = color
        onBackgroundColorChange?(color)
    }

    /// A program reset the background (OSC 111, or a kitty reset): the
    /// report says so (`reset`), so Macterm reads no color from its numbers.
    func surfaceDidResetBackgroundColor() {
        let withdrawn = reportedBackgroundColor
        reportedBackgroundColor = nil
        AdaptiveTerminalChrome.shared.terminalBackgroundDidReset(withdrawn: withdrawn, in: self)
    }

    /// Deliver a throttled (~500ms) output heartbeat from the pty IO path
    /// (`GHOSTTY_ACTION_OUTPUT_ACTIVITY`, wired separately in
    /// `GhosttyCallbacks`). Unlike `surfaceDidUpdateScrollbar`, this fires
    /// regardless of occlusion — the renderer doesn't need to be running —
    /// so it also reaches background/occluded panes. It feeds the adaptive
    /// chrome and the password monitor, not the run state.
    func surfaceDidOutputActivity(total: UInt64, offset _: UInt64, len _: UInt64) {
        onOutputActivity?(total)
    }

    /// Apply the pointer shape libghostty computed for the current mouse
    /// position. Unknown shapes are ignored (keep the last cursor) — same
    /// policy as Ghostty.app.
    func surfaceDidChangeMouseShape(_ shape: ghostty_action_mouse_shape_e) {
        guard let cursor = Self.cursor(for: shape) else { return }
        onMouseShapeChange?(cursor)
    }

    /// The NSCursor for a libghostty mouse shape, or nil for shapes with no
    /// macOS counterpart. Mirrors Ghostty.app's mapping (Cursor.swift),
    /// including the macOS 15 directional resize variants.
    static func cursor(for shape: ghostty_action_mouse_shape_e) -> NSCursor? {
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_DEFAULT: return .arrow
        case GHOSTTY_MOUSE_SHAPE_TEXT: return .iBeam
        case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: return .iBeamCursorForVerticalLayout
        case GHOSTTY_MOUSE_SHAPE_POINTER: return .pointingHand
        case GHOSTTY_MOUSE_SHAPE_GRAB: return .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: return .closedHand
        case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: return .contextualMenu
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: return .crosshair
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: return .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_W_RESIZE:
            if #available(macOS 15.0, *) { return .columnResize(directions: .left) }
            return .resizeLeft
        case GHOSTTY_MOUSE_SHAPE_E_RESIZE:
            if #available(macOS 15.0, *) { return .columnResize(directions: .right) }
            return .resizeRight
        case GHOSTTY_MOUSE_SHAPE_N_RESIZE:
            if #available(macOS 15.0, *) { return .rowResize(directions: .up) }
            return .resizeUp
        case GHOSTTY_MOUSE_SHAPE_S_RESIZE:
            if #available(macOS 15.0, *) { return .rowResize(directions: .down) }
            return .resizeDown
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE:
            if #available(macOS 15.0, *) { return .rowResize }
            return .resizeUpDown
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE:
            if #available(macOS 15.0, *) { return .columnResize }
            return .resizeLeftRight
        default:
            return nil
        }
    }

    /// Forward a link-hover change (`GHOSTTY_ACTION_MOUSE_OVER_LINK`). An
    /// empty URL means the pointer left the link.
    func surfaceDidHoverLink(_ url: String?) {
        onLinkHover?(url?.isEmpty == true ? nil : url)
    }

    /// Forward a read-only change (`GHOSTTY_ACTION_READONLY`).
    func surfaceDidChangeReadOnly(_ isReadOnly: Bool) {
        onReadOnlyChange?(isReadOnly)
    }

    /// Record the actual payload resolved for a libghostty clipboard request.
    /// Unlike key-code inference, this distinguishes real content from an
    /// empty/whitespace clipboard or a remapped Command-V binding.
    func surfaceDidPasteText(_ text: String, at pastedAt: ContinuousClock.Instant) {
        owningPane?.typedAt = pastedAt
        PasswordPromptMonitor.shared.viewDidPaste(self, text: text)
    }

    var onFocus: (() -> Void)?
    var onInteraction: (() -> Void)?
    /// A modifier key alone went down or up while the view had the focus.
    /// It is not input to the pane. The ⌘ of the chord that opens the
    /// palette comes here, and it must not collapse the sidebar's set of
    /// rows before the palette records its target. `onInteraction`
    /// collapses the set, so this key does not call it.
    var onModifierKeys: (() -> Void)?
    /// The session's `lead` message: whether this client leads (its size is
    /// the pty's), or nil when the channel ended. `PaneSurface` keeps it.
    var onLead: ((Bool?) -> Void)?
    /// The surface has a real size for the first time: from here on a
    /// leadership claim can be sent (`sendLeadershipClaim` refuses before it).
    var onSurfaceSized: (() -> Void)?
    private var hasReportedSurfaceSize = false
    /// Whether a key event matching a passthrough-flagged binding should reach
    /// the program instead of being claimed as an app shortcut. Injected rather
    /// than computed here because the decision needs the PANE: a zmx-wrapped
    /// pane's program runs behind the daemon's pty, not this view's, and this
    /// view has no back-reference to its pane. See `KeybindPassthrough`.
    var yieldsToProgram: ((NSEvent) -> Bool)?
    /// The bundled CLI, which runs a wrapped start command
    /// (`PaneStartCommand.Mode.wrapped`). nil when the bundle has none.
    static var bundledCLI: String? {
        guard let cli = LocalServer.bundledExecutable?.path,
              FileManager.default.isExecutableFile(atPath: cli)
        else { return nil }
        return cli
    }

    var onProcessExit: (() -> Void)?
    var onSplitRequest: ((SplitDirection, SplitPosition) -> Void)?
    var onZoomRequest: (() -> Void)?
    var isZoomed: Bool = false
    var onSearchStart: ((String?) -> Void)?
    var onSearchEnd: (() -> Void)?
    var onSearchTotal: ((Int?) -> Void)?
    var onSearchSelected: ((Int?) -> Void)?
    var onDesktopNotification: ((String, String) -> Void)?
    /// Exit code (-1 unknown), duration in ns, and the command as typed
    /// at the prompt when libghostty has it (fork patch 0019), else nil.
    var onCommandFinished: ((Int16, UInt64, String?) -> Void)?
    var onTerminalRender: (() -> Void)?
    var onBackgroundColorChange: ((NSColor) -> Void)?
    var onAdaptiveBackgroundChange: ((NSColor?) -> Void)?
    /// The background of the program in the pane, with no transparency.
    var onProgramBackgroundChange: ((NSColor?) -> Void)?
    /// libghostty pushes scrollback geometry (all values in rows) whenever the
    /// viewport, scrollback size, or visible row count changes.
    /// `(total, offset, len)`: total rows including scrollback, the first
    /// visible row (0 = top of history), and the visible row count.
    var onScrollbarUpdate: ((UInt64, UInt64, UInt64) -> Void)?
    /// Fires on each throttled `OUTPUT_ACTIVITY` heartbeat with the surface's
    /// current total row count. Occlusion-independent — see
    /// `surfaceDidOutputActivity`.
    var onOutputActivity: ((UInt64) -> Void)?
    /// The link URL under the mouse (`GHOSTTY_ACTION_MOUSE_OVER_LINK`), nil
    /// when the pointer leaves it. Drives the pane's hover-URL banner.
    var onLinkHover: ((String?) -> Void)?
    /// The surface went read-only or back (`GHOSTTY_ACTION_READONLY`).
    /// Drives the pane's Read-Only pill.
    var onReadOnlyChange: ((Bool) -> Void)?
    /// A clicked link (`GHOSTTY_ACTION_OPEN_URL` from the link regex), given
    /// first refusal: true means it was handled — a local file opened in a
    /// Markdown pane, its default app or the user's editor (`AppState.openClickedLink`) — and
    /// false sends it to the system opener as before.
    var onOpenLink: ((String) -> Bool)?
    /// The pointer cursor libghostty wants over the grid
    /// (`GHOSTTY_ACTION_MOUSE_SHAPE`) — I-beam over text, a pointing hand
    /// over links. The hosting `SurfaceScrollView` applies it as its
    /// `documentCursor`.
    var onMouseShapeChange: ((NSCursor) -> Void)?
    /// The `prompt_surface_title` keybind: ask the user for a title. Macterm
    /// titles live on tabs, so this routes to the tab-rename flow.
    var onPromptTitle: (() -> Void)?
    /// The `set_tab_title` keybind: set (or, with nil, clear) the containing
    /// tab's custom title.
    var onSetTabTitle: ((String?) -> Void)?
    /// The pane's current display title, for `copy_title_to_clipboard`. The
    /// title is pane-derived state (program title / process name), so the
    /// pane supplies it.
    var titleProvider: (() -> String?)?
    var isFocused: Bool = false

    /// The focus sent to libghostty. A selected pane can stay first responder
    /// while its window is not key.
    private(set) var surfaceIsFocused = false {
        didSet {
            if let surface { ghostty_surface_set_focus(surface, surfaceIsFocused) }
            syncSecureInputFocus()
        }
    }

    /// Gives the pane the background of its program: the color, and the fill
    /// that the pane draws for it (`AdaptiveTerminalChrome.presentation`).
    func presentProgramBackground(_ color: NSColor?, fill: NSColor?) {
        onProgramBackgroundChange?(color?.withAlphaComponent(1))
        onAdaptiveBackgroundChange?(fill)
    }

    var currentPwd: String?

    /// True while libghostty reports the surface is at a password prompt
    /// (surface-target `GHOSTTY_ACTION_SECURE_INPUT`). libghostty reads its
    /// own pty, which under zmx is the attach client's and never at a prompt,
    /// so for a wrapped pane this stays false and `detectedPasswordInput`
    /// carries the prompt instead.
    var passwordInput: Bool = false {
        didSet { syncSecureInputScope() }
    }

    /// True while Macterm's own read of the pane's real tty finds a password
    /// prompt (`PasswordPromptMonitor`, honoring `macos-auto-secure-input`).
    var detectedPasswordInput: Bool = false {
        didSet { syncSecureInputScope() }
    }

    /// The pane this view belongs to, for the password monitor (which starts
    /// from the focused view and needs the pane's session and command).
    weak var owningPane: Pane?

    /// The surface that owns this view: one window's view of the pane.
    weak var owningSurface: PaneSurface?

    /// Whether this view is registered with the `SecureInput` manager, which
    /// shields keystrokes from event taps while a focused prompt is showing.
    private var secureInputScoped = false

    private func syncSecureInputScope() {
        let wanted = passwordInput || detectedPasswordInput
        guard wanted != secureInputScoped else { return }
        secureInputScoped = wanted
        let id = ObjectIdentifier(self)
        if wanted {
            SecureInput.shared.setScoped(id, focused: surfaceIsFocused)
        } else {
            SecureInput.shared.removeScoped(id)
        }
    }

    private var hasKeyboardFocus: Bool {
        window?.firstResponder === self
    }

    private var lastScrollbarSnapshot: ScrollbarSnapshot?

    /// The most recent `GHOSTTY_ACTION_SCROLLBAR` values (`total`/`offset`/`len`
    /// rows), or nil before the first scrollbar update. Read-only introspection
    /// for the control CLI's `pane inspect`; the same values drive the overlay
    /// scrollbar. See #112 — the scrollback `total` was the whole diagnostic.
    var scrollbarSnapshot: ScrollbarSnapshot? { lastScrollbarSnapshot }

    struct ScrollbarSnapshot: Equatable {
        let total: UInt64
        let offset: UInt64
        let len: UInt64

        /// `total > len` is the alt-screen guard: programs with no scrollback
        /// (less/vim, a fresh prompt) have nothing to scroll. Every consumer of
        /// the geometry (wheel handling, scroller clamping, the context menu,
        /// `pane inspect`) reads it from here so they can't disagree.
        var hasScrollback: Bool { total > len }

        /// The largest `offset` the viewport can take (0 without scrollback).
        var maxScrollableRow: UInt64 { hasScrollback ? total - len : 0 }

        /// `offset` is the first visible row counted from the top of scrollback.
        var canScrollUp: Bool { hasScrollback && offset > 0 }
        var canScrollDown: Bool { hasScrollback && offset < maxScrollableRow }
    }

    private var _markedRange: NSRange = .init(location: NSNotFound, length: 0)
    private var accessibilityScreenContentsCache: (
        contents: String,
        expiresAt: ContinuousClock.Instant
    )?
    private var keyTextAccumulator: [String] = []
    private var currentKeyEvent: NSEvent?

    /// The pane's copy mode. While it is on, `keyDown` and `sendKey` give it
    /// every key first; it answers with keybind actions on this surface.
    private(set) lazy var copyMode = CopyModeController { [weak self] action in
        self?.sendBindingAction(action)
    }

    /// The zoom of the pane's picture: a pinch scales it, a two-finger
    /// scroll pans it, and Reset Zoom ends it.
    private(set) lazy var pictureZoom = PaneZoomController(view: self)

    /// The popover of Explain Output (`explainOutput`). Made on first use.
    var explainPopover: ExplainPopover {
        if let madeExplainPopover { return madeExplainPopover }
        let made = ExplainPopover()
        madeExplainPopover = made
        return made
    }

    /// The popover if Explain ever ran in this pane: what the key path reads,
    /// so a keystroke never makes one.
    private(set) var madeExplainPopover: ExplainPopover?
    /// Where the last right click landed, in view coordinates: the menu's
    /// Explain item points its popover there.
    private var contextMenuPoint: NSPoint?
    /// The pasteboard whose content enables Paste in the menus. A test gives
    /// one of its own, so it does not read or write the user's.
    var pasteboard: NSPasteboard = .general

    init(
        paneID: UUID,
        workingDirectory: String,
        sessionName: String,
        start: PaneStartCommand? = nil,
        shell: String? = nil,
        env: [String: String]? = nil,
        remoteSpec: ProjectPath? = nil
    ) {
        self.paneID = paneID
        self.workingDirectory = workingDirectory
        self.sessionName = sessionName
        self.start = start
        self.shell = shell
        self.env = env
        self.remoteSpec = remoteSpec
        super.init(frame: .zero)
        setupTrackingArea()
        registerForDraggedTypes(Array(Self.dropTypes))
        Self.liveViews.add(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: - Surface lifecycle

    private var pendingSurfaceCreation = false

    /// Once destroySurface() has been called this view is "retired": it should
    /// never spontaneously recreate a surface (e.g. from viewDidMoveToWindow or
    /// from a stray updateNSView during SwiftUI teardown). Its surface can live
    /// until a feed in flight ends, and its callbacks do nothing then.
    nonisolated(unsafe) private(set) var isDestroyed = false

    /// True while a split animation slides this pane in (`AnimatedSplitView`):
    /// the surface, and with it the shell, waits for the final size. Each
    /// frame of the slide is a resize. zsh draws its prompt again after each
    /// one, from where the old width put it, and garbled the first lines of
    /// the pane (issue 0426).
    private(set) var holdsSurfaceCreation = false

    /// Holds the surface creation until `releaseSurfaceCreation()`. No effect
    /// on a view that has a surface.
    func holdSurfaceCreation() {
        guard surface == nil, !isDestroyed else { return }
        holdsSurfaceCreation = true
        logger.debug("hold surface creation for \(self.sessionName, privacy: .public)")
    }

    /// Ends the hold and creates the surface, if a creation waited for it.
    func releaseSurfaceCreation() {
        guard holdsSurfaceCreation else { return }
        holdsSurfaceCreation = false
        let size = "\(Int(bounds.width))x\(Int(bounds.height))"
        logger.debug("release surface creation at \(size, privacy: .public)pt for \(self.sessionName, privacy: .public)")
        if pendingSurfaceCreation { createSurface() }
    }

    /// False in the unit-test host (issue 1318). There, every surface has
    /// manual IO, with no pty and no process. This is true for each path
    /// that makes a surface: a tab, a split, the incubator, a view in a
    /// test's window. Without it, a test that runs `AppState.createTab`
    /// starts a login shell for each pane, in the test process. The app
    /// always runs its processes.
    static var surfacesRunProcesses: Bool {
        SessionClient.liveBypass != .unitTestHost
    }

    func createSurface() {
        guard !isDestroyed else { return }
        guard surface == nil, let app = GhosttyApp.shared.app else { return }
        guard !sessionName.isEmpty else {
            logger.error("no surface: pane \(self.paneID, privacy: .public) has no session")
            return
        }
        guard !holdsSurfaceCreation else {
            pendingSurfaceCreation = true
            return
        }
        let backingSize = convertToBacking(bounds).size
        guard backingSize.width > 0, backingSize.height > 0 else {
            pendingSurfaceCreation = true
            return
        }
        pendingSurfaceCreation = false

        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
        config.userdata = Unmanaged.passUnretained(self).toOpaque()
        config.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2.0)
        config.context = GHOSTTY_SURFACE_CONTEXT_SPLIT

        // The size the pty opens at (a fork field). Without it libghostty
        // starts the surface at a placeholder of 800×600 px and takes this
        // view's size from the `ghostty_surface_set_size` that follows
        // creation. The child reads its window size once at startup, so
        // `zmx attach` reported the placeholder grid (47×13 cells) whenever
        // that resize lost the race with its startup, which under launch
        // load it did. zmx then laid the reattach snapshot out for that
        // grid. Gated like every other size push: a sliver mid-layout keeps
        // the placeholder, which the first admitted size replaces as before.
        let initialWidthPx = UInt32(backingSize.width)
        let initialHeightPx = UInt32(backingSize.height)
        if SurfaceSizeGate.admits(
            widthPx: initialWidthPx, heightPx: initialHeightPx,
            cellWidthPx: Self.lastMeasuredCellSize.width, cellHeightPx: Self.lastMeasuredCellSize.height,
            padding: sizeGatePadding
        ) {
            config.initial_width_px = initialWidthPx
            config.initial_height_px = initialHeightPx
        }

        // Every `const char*` field and the env-var array must stay valid for
        // libghostty. `working_directory`/`command` are consumed during spawn,
        // but `initial_input` is written to the pty asynchronously (on a later
        // surface tick, after the child process is up — see the Ghostty config
        // reference: "written to the pty before any other input"). So these
        // buffers must outlive `ghostty_surface_new`, not just the call itself.
        // We `strdup` into heap buffers whose addresses are stable (unlike
        // pointers into a Swift Array, which move when the array grows) and
        // retain them on the instance until `destroySurface` frees them.
        configCStrings.forEach { free($0) }
        configCStrings = []
        func cString(_ s: String) -> UnsafePointer<CChar>? {
            guard let p = strdup(s) else { return nil }
            configCStrings.append(p)
            return UnsafePointer(p)
        }

        // A remote pane runs from a channel on the host's link
        // (`prepareChannel`, through the pane's `PaneLink`). The unit-test
        // host has no server to ask and never connects to a host: there the
        // pane's surface is empty (`surfacesRunProcesses`).
        let remoteChannel = remoteSpec != nil && Self.surfacesRunProcesses
        if remoteSpec != nil {
            // Nothing to set: no command and no environment on this Mac.
            // Never a local shell in a remote project.
        } else {
            // Canonicalize before libghostty sees it: the string is exported
            // VERBATIM as the shell's $PWD, and a trailing slash there is
            // fatal under nushell — nu refuses to start ("$env.PWD contains
            // trailing slashes"), killing the pane in ~150ms on ghostty's
            // abnormal-exit screen (the chdir itself is fine; only the string
            // in the env matters). zsh merely blanks its `%c`/`%1~` prompt
            // segment. This is the last line of defense: it covers panes
            // restored from snapshots persisted before ProjectStore
            // normalized on load, and any other path source (layout `cwd:`,
            // split inheritance). `normalizedForStorage`, not bare
            // `canonicalLocal`, so a non-local-shaped string passes through
            // untouched instead of being coerced relative to the app's cwd.
            config.working_directory = cString(ProjectPath.normalizedForStorage(workingDirectory))

            // Shell binary → the surface's program. nil leaves it to libghostty,
            // which takes the login shell from the password database. Deliberately never
            // `$SHELL`: that is the shell of whatever launched the app (often
            // `/bin/zsh` via launchd), not the user's, and using it once forced
            // every pane onto zsh.
            if let shell {
                config.command = cString(shell)
            }
        }

        // A local pane runs from a channel (`startChannel`) when the bundled
        // server can make its session: the server runs the launch that
        // libghostty resolves, so the shell persists. With no bundled server,
        // or a bypass (`SessionClient.liveBypass`), the pane is a plain,
        // unpersisted shell on the surface's own pty.
        // The argv element buffers come from `cString` (freed in
        // destroySurface); the pointer array is bound around the spawn below.
        let channelMode = remoteSpec == nil && SessionClient.live.runsSessions()
        let launch = PaneStartCommand.launch(
            start,
            remote: remoteSpec != nil,
            cli: Self.bundledCLI,
            shell: shell ?? CustomPaletteRunner.loginShell
        )
        let wrapperArgv: [UnsafePointer<CChar>?] = launch.wrapper.map { cString($0) }
        if let input = launch.input {
            config.initial_input = cString(input)
        }

        // Extra environment variables. The array of key/value structs points at
        // buffers owned above; hold it in a local that outlives the call.
        var envVars: [ghostty_env_var_s] = []
        let environment = (env ?? [:]).merging(launch.environment) { _, new in new }
        if !environment.isEmpty {
            for (key, value) in environment {
                guard let k = cString(key), let v = cString(value) else { continue }
                envVars.append(ghostty_env_var_s(key: k, value: v))
            }
        }

        // Sets env on the config and spawns. Split out so the optional
        // command-wrapper buffer scope (below) wraps both env-present and
        // env-absent paths without four-way nesting.
        var channelLaunch: PaneSession.Launch?
        func newSurface() {
            if !Self.surfacesRunProcesses {
                // No pty and no process. The writes go nowhere: the view
                // has no channel.
                Self.enableManualIO(&config)
            }
            if remoteChannel {
                Self.enableManualIO(&config)
                prepareChannel(launch: nil)
            }
            if channelMode {
                channelLaunch = Self.resolveLaunch(app: app, config: &config)
                channelLaunch?.runsProgramFirst = !launch.wrapper.isEmpty
                guard let channelLaunch else { return }
                Self.enableManualIO(&config)
                // Before the surface: `initial_input` goes out through
                // `manual_write` while the surface is made.
                prepareChannel(launch: channelLaunch)
            }
            surface = ghostty_surface_new(app, &config)
            observeFrames()
            if isCursorDisabled { applyCursorConfig() }
        }
        func makeSurface() {
            if envVars.isEmpty {
                newSurface()
            } else {
                envVars.withUnsafeMutableBufferPointer { buf in
                    config.env_vars = buf.baseAddress
                    config.env_var_count = buf.count
                    newSurface()
                }
            }
        }

        // The command_wrapper argv (a `const char* const*`) needs the pointer
        // array itself to have a stable base for the duration of the spawn;
        // bind it just around `makeSurface`. Empty wrapper → no palette command.
        if wrapperArgv.isEmpty {
            makeSurface()
        } else {
            wrapperArgv.withUnsafeBufferPointer { buf in
                config.command_wrapper = buf.baseAddress
                config.command_wrapper_count = buf.count
                makeSurface()
            }
        }
        guard let surface else {
            stopChannel()
            return
        }

        if channelLaunch != nil || remoteChannel {
            startChannel(surface: surface)
        }

        syncColorScheme()

        if let screen = window?.screen ?? NSScreen.main,
           let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32
        {
            ghostty_surface_set_display_id(surface, displayID)
        }
        syncSurfaceFocus(hasKeyboardFocus)
        syncOcclusion()
    }

    /// Tell libghostty whether this surface's pixels are actually on screen.
    /// An occluded surface — an off-screen tab parked in the `SurfaceIncubator`
    /// window, or a covered/minimized/hidden main window — parks its renderer's
    /// display link instead of drawing every frame. With many panes that idle
    /// redraw is the dominant background CPU cost. A local pane's output
    /// keeps coming while occluded, so off-screen output stays current and
    /// the tab is up to date the moment it's viewed. A remote pane's channel
    /// pauses instead (`PaneInputRoute.setVisible`), and its session's
    /// snapshot draws the screen when the pane shows again.
    ///
    /// The bool is "visible" (matches Ghostty's own `updateOcclusionState`):
    /// true when the surface's window reports `.visible`, false otherwise —
    /// including when the view has no window at all. A window that has not
    /// reported its occlusion yet counts as visible while it is on screen
    /// (`SurfaceVisibility`). `rendersForPreview` overrides that verdict for
    /// as long as it is set.
    private func syncOcclusion() {
        guard let surface else { return }
        let visible = SurfaceVisibility.isVisible(
            rendersForPreview: rendersForPreview,
            hiddenInLayout: hiddenInLayout,
            windowIsVisible: window?.isVisible ?? false,
            windowReportsVisible: window?.occlusionState.contains(.visible) ?? false,
            windowHasReportedOcclusion: window.map(WindowOcclusionReports.hasReported) ?? false
        )
        ghostty_surface_set_occlusion(surface, visible)
        reportsVisible = visible
        if let runtime = channelRuntime, runtime.visible != visible {
            runtime.visible = visible
            runtime.route.input.setVisible(visible)
        }
    }

    /// Set while the animated split layout keeps this pane mounted but
    /// invisible (a tile behind a zoomed pane). It stays in the window so
    /// unzoom can animate it back without a remount, so the window's own
    /// occlusion says "visible"; this override lets the renderer sleep the
    /// way an orphaned pane does. `rendersForPreview` still wins — the tab
    /// switcher samples zoomed-away panes too. The adaptive chrome is told as
    /// well, since a hidden pane must stop cutting the window tint
    /// (`AdaptiveTerminalChrome.layoutVisibilityDidChange`).
    var hiddenInLayout = false {
        didSet {
            guard oldValue != hiddenInLayout else { return }
            syncOcclusion()
            AdaptiveTerminalChrome.shared.layoutVisibilityDidChange(self)
        }
    }

    /// Keep the renderer drawing while this surface is off screen, so its
    /// frame can be sampled — what the tab switcher sets on every pane of the
    /// tabs it is offering while the gesture is held (`PanePreview`).
    ///
    /// Reported to libghostty as "visible": the renderer parks its display
    /// link the moment a surface is occluded and does not leave a frame
    /// behind, so an off-screen pane has no pixels to picture until it is
    /// told otherwise. Flipping it back on makes the renderer rebuild the
    /// cells and draw at once (its `.visible` mailbox message), so no separate
    /// refresh is needed, and clearing it re-derives occlusion from the window
    /// as before. The size of a view that no window draws comes from a
    /// window's pane area after that window settled it
    /// (`BackgroundTabLayout`).
    var rendersForPreview = false {
        didSet {
            guard oldValue != rendersForPreview else { return }
            syncOcclusion()
        }
    }

    /// The paste or clipboard read that waits for the user's answer.
    private(set) var clipboardRequest: ClipboardRequest?

    /// Ask the user about a clipboard request of this surface, and give
    /// libghostty the answer. `state` is the request's handle. The answer
    /// always reaches a live surface: `destroySurface` answers No first.
    func askAboutClipboard(
        _ question: ClipboardQuestion,
        contents: ClipboardContents,
        state: UnsafeMutableRawPointer,
        dialog: ClipboardDialog = .shared
    ) {
        // `clipboardRequest` must stay the one whose dialog is up.
        if dialog.isAsking {
            if let surface { ghostty_surface_deny_clipboard_request(surface, state) }
            return
        }
        let request = ClipboardRequest(question) { [weak self] allowed in
            guard let self, let surface else { return }
            clipboardRequest = nil
            guard allowed else {
                ghostty_surface_deny_clipboard_request(surface, state)
                return
            }
            let pastedAt = ContinuousClock.now
            contents.withConfirmedCompletion { ghostty_surface_complete_clipboard_request(surface, $0, state) }
            if question.kind == .paste { surfaceDidPasteText(contents.text ?? "", at: pastedAt) }
        }
        clipboardRequest = request
        dialog.ask(request)
    }

    // MARK: - Frames on the layer

    /// The last stamp that a frame of any terminal view got.
    private static var lastFrameStamp = 0

    /// The stamp of the frame on the layer, for `PanePreviewCapture`: a new
    /// value means a new frame. libghostty sets each frame as the layer's
    /// `contents` (`IOSurfaceLayer.setSurface`). It does so also for a frame
    /// in the IOSurface that the layer shows already, so the identity of the
    /// IOSurface does not show a new frame. Each frame of each view gets a
    /// new stamp, so a stamp never matches a frame of another view.
    private(set) var shownFrame = 0

    /// Whether `syncOcclusion` last reported the surface as visible when the
    /// frame came to the main thread. A sleeping renderer builds no cells. A
    /// size change draws the cells that it built last: the old grid at the
    /// new size, with the rest empty. The wake builds the cells again and
    /// draws them (libghostty's `.visible` message).
    private(set) var frameIsWhole = true

    /// The visibility that `syncOcclusion` last sent to libghostty. A new
    /// surface starts visible (`SurfaceVisibility`).
    private var reportsVisible = true

    private var frameObservation: NSKeyValueObservation?
    private weak var observedLayer: CALayer?

    /// Observe the layer that libghostty draws to. It sets the view's layer
    /// when it makes the surface, so this runs again before each size change.
    private func observeFrames() {
        guard surface != nil, let layer, layer !== observedLayer else { return }
        observedLayer = layer
        frameObservation = layer.observe(\.contents, options: []) { [weak self] _, _ in
            // libghostty sets the contents on the main thread.
            MainActor.assumeIsolated { self?.frameDidShow() }
        }
    }

    private func frameDidShow() {
        Self.lastFrameStamp += 1
        shownFrame = Self.lastFrameStamp
        frameIsWhole = reportsVisible
        if sampledDominantBackgroundColor != nil { AdaptiveTerminalChrome.shared.frameDidShow(in: self) }
    }

    func destroySurface() {
        isDestroyed = true
        clipboardRequest?.answer(false)
        let host = channelRuntime?.host
        stopChannel()
        // The selection dies with the surface; the mode must not outlive it.
        copyMode.reset()
        pictureZoom.surfaceDidEnd()
        // A composition in flight has nowhere left to commit — drop it before
        // the surface goes, so a reattached surface starts uncomposed rather
        // than inheriting a preedit that can never be resolved.
        discardMarkedText()
        let ending = surface
        let strings = configCStrings
        surface = nil
        configCStrings = []
        // A feed in flight still uses the surface, and the surface's callbacks
        // use this view: both stay until the feed ends.
        let free: @MainActor @Sendable () -> Void = { [self] in
            withExtendedLifetime(self) {
                if let ending { ghostty_surface_free(ending) }
                strings.forEach { Darwin.free($0) }
            }
        }
        if let host { host.afterFeed(free) } else { free() }
        frameObservation = nil
        observedLayer = nil
        surfaceIsFocused = false
        accessibilityScreenContentsCache = nil
    }

    /// PID of the foreground process running in this surface's pty (libghostty's
    /// `tcgetpgrp` on the pty master), or nil if there's no surface. When the
    /// user is idle at a shell prompt this is the shell itself; while a command
    /// runs it's that command. Used by `ProcessInspector` to capture a pane's
    /// running command for `saveLayout`.
    var foregroundPID: pid_t? {
        guard let surface else { return nil }
        let pid = ghostty_surface_foreground_pid(surface)
        return pid != 0 ? pid_t(pid) : nil
    }

    /// The slave tty path for this surface's pty, used by `ProcessInspector` to
    /// read terminal input mode (canonical shell command vs raw/cbreak TUI).
    var ttyName: String? {
        guard let surface else { return nil }
        let tty = ghostty_surface_tty_name(surface)
        defer { ghostty_string_free(tty) }
        guard let ptr = tty.ptr, tty.len > 0 else { return nil }
        let bytes = UnsafeBufferPointer(start: ptr, count: Int(tty.len)).map { UInt8(bitPattern: $0) }
        guard let name = String(bytes: bytes, encoding: .utf8), !name.isEmpty else { return nil }
        return name
    }

    deinit {
        stopChannel()
        if let surface { ghostty_surface_free(surface) }
        configCStrings.forEach { free($0) }
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
    }

    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Tear down previous window's observers.
        for token in windowObservers {
            NotificationCenter.default.removeObserver(token)
        }
        windowObservers.removeAll()

        guard let window else {
            // Detached from its window (e.g. pulled out of the incubator before
            // re-attaching). Mark occluded so the renderer doesn't draw to an
            // off-screen layer.
            syncSurfaceFocus(false)
            syncOcclusion()
            return
        }
        if let surface {
            // Reconnect existing surface to the new window
            let scale = Double(window.backingScaleFactor)
            ghostty_surface_set_content_scale(surface, scale, scale)
            applySurfaceSize(convertToBacking(bounds).size)
            syncSurfaceFocus(hasKeyboardFocus)
        } else {
            createSurface()
        }
        updateMetalLayerSize()

        // The per-view `viewDidChangeBackingProperties` override doesn't reliably
        // fire when the window moves between displays of different DPI. Listen
        // on the window directly so the surface picks up the new scale even
        // when AppKit doesn't propagate the call to every layer-backed subview.
        let handler: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMetalLayerSize() }
        }
        let backing = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeBackingPropertiesNotification,
            object: window,
            queue: .main,
            using: handler
        )
        let screen = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: window,
            queue: .main,
            using: handler
        )
        // Park the renderer when this view's window is covered, minimized, or
        // hidden; resume when it's revealed. The incubator window never reports
        // `.visible`, so off-screen tabs stay occluded for free.
        let occlusion = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                if let window { WindowOcclusionReports.noteReport(from: window) }
                self?.syncOcclusion()
                if let window, window.occlusionState.contains(.visible) {
                    AdaptiveTerminalChrome.shared.windowDidShow(window)
                }
            }
        }
        let focusChanged: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.syncSurfaceFocus(self.hasKeyboardFocus)
            }
        }
        let becameKey = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main, using: focusChanged
        )
        let resignedKey = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main, using: focusChanged
        )
        windowObservers = [backing, screen, occlusion, becameKey, resignedKey]
        syncOcclusion()
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { pictureZoom.viewWillResize() }
        super.setFrameSize(newSize)
        if pendingSurfaceCreation { createSurface() }
        updateMetalLayerSize()
        pictureZoom.viewDidResize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateMetalLayerSize()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        syncColorScheme()
    }

    /// Push the terminal's scheme into libghostty — `GhosttyApp.terminalScheme`,
    /// never this view's `effectiveAppearance`, which our own
    /// preferredColorScheme pins (issue #144).
    func syncColorScheme() {
        guard let surface else { return }
        let isDark = GhosttyApp.shared.terminalScheme == .dark
        ghostty_surface_set_color_scheme(surface, isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
    }

    private func updateMetalLayerSize() {
        guard let surface, window != nil else { return }
        observeFrames()
        let scaledSize = convertToBacking(bounds).size
        guard scaledSize.width > 0, scaledSize.height > 0 else { return }
        let scale = Double(window?.backingScaleFactor ?? 2.0)
        if let liveLayer = layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            liveLayer.contentsScale = CGFloat(scale)
            CATransaction.commit()
        }
        ghostty_surface_set_content_scale(surface, scale, scale)
        pictureZoom.contentScaleDidChange(to: CGFloat(scale))
        applySurfaceSize(scaledSize)
    }

    /// The one path from a view's size to `ghostty_surface_set_size`. A size that would leave
    /// the grid degenerate is refused (see `SurfaceSizeGate`): libghostty
    /// reflows scrollback into whatever grid it is given, and a two-column
    /// grid — a split animation's first frame, a window shrunk to the
    /// sidebar's width, a container collapsing mid tab switch — shreds every
    /// line and leaves the content above the viewport when the pane grows
    /// back. Keeping the last grid renders the pane clipped for as long as
    /// it is that small, with its content intact.
    /// The cell size the last size push measured on any surface, in backing
    /// pixels. Every surface shares the font config, so this is the metric
    /// `createSurface` judges a creation size by before that surface has a
    /// font of its own. Zero until the first push; the gate then admits any
    /// non-empty size.
    private(set) static var lastMeasuredCellSize: (width: UInt32, height: UInt32) = (0, 0)

    private func applySurfaceSize(_ backingSize: CGSize, padding: SurfaceSizeGate.Padding? = nil) {
        guard let surface else { return }
        let widthPx = UInt32(backingSize.width)
        let heightPx = UInt32(backingSize.height)
        let cells = ghostty_surface_size(surface)
        if cells.cell_width_px > 0, cells.cell_height_px > 0 {
            Self.lastMeasuredCellSize = (cells.cell_width_px, cells.cell_height_px)
        }
        guard SurfaceSizeGate.admits(
            widthPx: widthPx, heightPx: heightPx,
            cellWidthPx: cells.cell_width_px, cellHeightPx: cells.cell_height_px,
            padding: padding ?? sizeGatePadding
        )
        else {
            let size = "\(widthPx)x\(heightPx)"
            logger.debug("refusing degenerate surface size \(size, privacy: .public)px for \(self.sessionName, privacy: .public)")
            return
        }
        ghostty_surface_set_size(surface, widthPx, heightPx)
        if !hasReportedSurfaceSize {
            hasReportedSurfaceSize = true
            onSurfaceSized?()
        }
    }

    /// The padding of the settings at the surface's scale, for the size gate.
    /// A view with no window has the scale of its last window on its layer.
    var sizeGatePadding: SurfaceSizeGate.Padding {
        .init(Preferences.shared.terminalSettings, scale: Double(window?.backingScaleFactor ?? layer?.contentsScale ?? 2.0))
    }

    /// Call before an update of the config whose window padding is `padding`,
    /// and call the result after it. Where the view has no room for the
    /// smallest grid with that padding, the surface keeps its grid and draws
    /// clipped, as for a view that is too small (`SurfaceSizeGate`). A new
    /// font size in the same update is not held: libghostty applies it with
    /// the config.
    func holdReadableGrid(padding: SurfaceSizeGate.Padding) -> () -> Void {
        guard let surface else { return {} }
        let before = ghostty_surface_size(surface)
        guard before.cell_width_px > 0, before.cell_height_px > 0 else { return {} }
        let view = convertToBacking(bounds).size
        /// With no window, the backing size of the view is not known. The
        /// next window gives the surface its size.
        func viewIsAdmitted(_ cells: ghostty_surface_size_s) -> Bool {
            window != nil && SurfaceSizeGate.admits(
                widthPx: UInt32(view.width), heightPx: UInt32(view.height),
                cellWidthPx: cells.cell_width_px, cellHeightPx: cells.cell_height_px,
                padding: padding
            )
        }
        func heldSize(_ cells: ghostty_surface_size_s) -> (widthPx: UInt32, heightPx: UInt32) {
            SurfaceSizeGate.size(
                holding: .init(
                    columns: UInt32(before.columns), rows: UInt32(before.rows),
                    cellWidthPx: cells.cell_width_px, cellHeightPx: cells.cell_height_px
                ),
                padding: padding
            )
        }
        // The room for a larger padding comes before the padding. The grid is
        // then larger for a moment, but never smaller.
        if !viewIsAdmitted(before) {
            let held = heldSize(before)
            ghostty_surface_set_size(surface, max(held.widthPx, before.width_px), max(held.heightPx, before.height_px))
        }
        return { [self] in
            guard self.surface == surface else { return }
            let after = ghostty_surface_size(surface)
            if viewIsAdmitted(after) {
                // A surface that kept its grid until now takes its view's size.
                applySurfaceSize(view, padding: padding)
                return
            }
            let held = heldSize(after)
            ghostty_surface_set_size(surface, held.widthPx, held.heightPx)
        }
    }

    // MARK: - App shortcut detection

    /// System shortcuts that should always pass through to macOS.
    private static let systemKeys: Set<String> = ["q", "h", "m", ","]

    private func isAppShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Always let system Cmd shortcuts through. Named by `eventToken`, not
        // the typed character: under a Cyrillic layout ⌘Q types `й`, and
        // `performKeyEquivalent` hands libghostty that key's Command-map `q`,
        // so without this ghostty's own `super+q=quit` — an action Macterm
        // leaves unhandled — would swallow Quit.
        if flags == .command, let token = HotkeyRegistry.eventToken(event), Self.systemKeys.contains(token) {
            return true
        }
        // Cmd+1-9 for tab selection. A backstop only: KeyRouter's monitor
        // sees these first and swallows them. Cmd+0 is deliberately absent —
        // it addresses a tab only as the second digit of a multi-digit run
        // (TabIndexChord), which the monitor has already handled; on its own
        // it belongs to ghostty as reset-font-size.
        let key = (event.charactersIgnoringModifiers ?? "").lowercased()
        if flags == .command, let n = Int(key), (1 ... 9).contains(n) { return true }
        // A binding the user flagged for passthrough is NOT an app shortcut
        // while a program owns this pane's keyboard — otherwise the key would
        // die here even though the responder deliberately let it fall through.
        // The two paths must agree; they read the same policy microseconds
        // apart, off the same live tty state.
        if yieldsToProgram?(event) == true { return false }
        // Check all configurable hotkey actions
        if HotkeyAction.allCases.contains(where: { HotkeyRegistry.matches(event, action: $0) }) { return true }
        // And the custom palettes' chords (`PaletteHotkeys`), the same
        // answer `MainAppResponder` gives.
        if PaletteHotkeys.shared.matchingPaletteID(for: event) != nil { return true }
        return false
    }

    func needsConfirmQuit() -> Bool {
        // A pane whose session ended runs nothing: a manual surface has no
        // child for libghostty to see exit.
        guard let surface, !sessionEnded else { return false }
        return ghostty_surface_needs_confirm_quit(surface)
    }

    /// Window focus is separate from app activation: the quick terminal can
    /// receive keys while another app is active.
    private func syncSurfaceFocus(_ focused: Bool) {
        surfaceIsFocused = focused && window?.isKeyWindow == true
    }

    func notifySurfaceFocused() {
        syncSurfaceFocus(true)
    }

    func notifySurfaceUnfocused() {
        syncSurfaceFocus(false)
    }

    // MARK: - First responder

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result {
            if let window { FocusRestoration.terminalTookKeys(in: window) }
            syncSurfaceFocus(true)
            if surface != nil { onFocus?() }
            EditMenuKeys.scheduleSync()
        }
        return result
    }

    override func resignFirstResponder() -> Bool {
        // Before super, while `inputContext` still resolves to ours. Focus
        // moves off a pane constantly (tab switch, split focus, palette), and
        // any of those landing mid-composition would otherwise strand
        // `_markedRange` and kill plain-key input in this pane for good.
        discardMarkedText()
        let result = super.resignFirstResponder()
        if result {
            syncSurfaceFocus(false)
            EditMenuKeys.scheduleSync()
        }
        return result
    }

    /// Secure input for a password prompt applies only while this view is
    /// first responder in the key window (`surfaceIsFocused`): a prompt in a
    /// background pane or window must not shield typing that goes elsewhere.
    private func syncSecureInputFocus() {
        guard secureInputScoped else { return }
        SecureInput.shared.setScoped(ObjectIdentifier(self), focused: surfaceIsFocused)
    }

    // MARK: - Tracking area

    private var currentTrackingArea: NSTrackingArea?

    private func setupTrackingArea() {
        if let existing = currentTrackingArea { removeTrackingArea(existing) }
        // `.activeAlways`, as in Ghostty.app: a program reporting the mouse
        // still hears it move, and links still highlight, in a window that
        // isn't key. What covers the pane is filtered per event instead
        // (`ownsPointer`).
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        currentTrackingArea = area
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        setupTrackingArea()
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        onInteraction?()
        // Text after Command-W is not for the pane that closes.
        if owningPane?.closeWaitsForText == true { return }
        sendToTerminal(event, composes: true)
    }

    /// A key held for this pane while another one has the keys
    /// (`NewPaneKeys`). The user does not touch this pane with it.
    ///
    /// A view without the keys never uses the input method. Its
    /// `interpretKeyEvents` leaves macOS pointed at it, and the next key typed
    /// in the pane that has the keys is then inserted here too.
    func takeHeldKey(_ event: NSEvent) {
        // The first responder of a window that is not key has no keys either.
        sendToTerminal(event, composes: window?.isKeyWindow == true && window?.firstResponder === self)
    }

    private func sendToTerminal(_ event: NSEvent, composes: Bool) {
        guard let surface else { super.keyDown(with: event)
            return
        }
        // Escape closes the Explain popover, which never keeps key.
        if madeExplainPopover?.closesOnEscape(event) == true { return }
        // A Return or Escape the password bubble answers is consumed here and
        // never reaches libghostty. Everything else is reported to the
        // password monitor at the point it is actually sent, below, as the
        // text the tty will receive — not `event.characters`.
        if PasswordPromptMonitor.shared.viewWillSendKey(self, event: event) { return }
        // Copy mode takes every key that is its own. A ⌘ chord is not, so
        // ⌘C still copies and the app's shortcuts still run.
        if copyMode.isActive, copyMode.handle(CopyModeKey(event: event)) { return }
        let action: ghostty_input_action_e = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        if flags.contains(.control), !flags.contains(.command), !flags.contains(.option), !hasMarkedText() {
            if isAppShortcut(event) { return }
            // Swallow *unshifted* Ctrl-\ (the tty VQUIT char, 0x1C → SIGQUIT).
            // It's trivially easy to hit by accident and kills the pane's
            // foreground process with a core dump; forwarding it to ghostty is
            // almost never what the user meant. Match by hardware keyCode (42 =
            // "\") so it's layout-independent. Shift matters: verified that
            // libghostty encodes Ctrl-\ as the quit byte but does NOT for
            // Ctrl-Shift-\, so guarding the shifted chord would eat a harmless
            // keystroke — leave it alone. SIGQUIT stays reachable via `kill
            // -QUIT` for the rare intentional case.
            if event.keyCode == 42, !flags.contains(.shift) { return }
            // Past the swallow and the shortcut check: this chord reaches
            // the tty, so the password capture sees it.
            if let input = PasswordKeyInput.from(event) {
                reportTyped(input, at: .now)
            }
            var ke = buildKeyEvent(from: event, action: action)
            let text = event.charactersIgnoringModifiers ?? event.characters ?? ""
            if text.isEmpty {
                ke.text = nil
                _ = ghostty_surface_key(surface, ke)
            } else {
                text.withCString { ke.text = $0
                    _ = ghostty_surface_key(surface, ke)
                }
            }
            return
        }

        if flags.contains(.command) {
            if isAppShortcut(event) { return }
            var ke = buildKeyEvent(from: event, action: action)
            ke.text = nil
            _ = ghostty_surface_key(surface, ke)
            return
        }

        let hadMarkedText = hasMarkedText()
        currentKeyEvent = event
        keyTextAccumulator = []
        // Ask libghostty which modifier flags to use for *translation* — when
        // macos-option-as-alt is on, it returns flags with Option stripped.
        // We then build a synthetic NSEvent whose `characters` come from
        // `characters(byApplyingModifiers:)` with those flags, so Option+b
        // yields "b" instead of "∫" when routed through interpretKeyEvents.
        let translationEvent = translatedEvent(for: event)
        if composes {
            inputContext?.takeOver()
            interpretKeyEvents([translationEvent])
        } else if let text = translationEvent.characters, !filterSpecial(text).isEmpty {
            // With option-as-alt the key's own characters are not its text.
            keyTextAccumulator = [text]
        }
        currentKeyEvent = nil

        var ke = buildKeyEvent(from: event, action: action)
        // consumed_mods tells libghostty which modifiers were "used up" to
        // produce the translated text. We use the translation event's flags
        // (Alt stripped when option-as-alt is on), minus ctrl/command which
        // never contribute to text translation. This matches Ghostty's own
        // app: with option-as-alt on, Alt is *not* consumed, so libghostty
        // encodes ESC+b for Option+b, letting editors like Helix see it.
        ke.consumed_mods = consumedMods(translationEvent.modifierFlags)
        ke.composing = hasMarkedText() || hadMarkedText

        // Accumulator content is text the IME *committed* via `insertText`
        // during interpretKeyEvents. Send it regardless of `composing` state:
        // committing happens precisely when the IME finishes a syllable, which
        // may overlap with a new composition starting (so `composing == true`
        // here even though this specific text is finalized). Without this,
        // Korean / Japanese / Chinese input drops every committed character.
        // The text itself carries no composing flag since it's already final.
        let sentAt = ContinuousClock.now
        if !keyTextAccumulator.isEmpty {
            var commitKE = ke
            commitKE.composing = false
            for text in keyTextAccumulator {
                text.withCString { commitKE.text = $0
                    _ = ghostty_surface_key(surface, commitKE)
                }
            }
        } else if !hasMarkedText() {
            let text = filterSpecial(event.characters ?? "")
            if !text.isEmpty, !ke.composing {
                text.withCString { ke.text = $0
                    _ = ghostty_surface_key(surface, ke)
                }
            } else {
                ke.consumed_mods = GHOSTTY_MODS_NONE
                ke.text = nil
                _ = ghostty_surface_key(surface, ke)
            }
        }

        // What the password capture sees is what went to the tty: the IME's
        // committed text rather than the keystroke's raw characters, nothing
        // while a composition is open (the romaji never reach the program),
        // and nothing legible for an Option chord libghostty encodes as
        // ESC+key (option-as-alt strips Option from the translation flags).
        if let input = PasswordKeyInput.from(event) {
            let typed: PasswordKeyInput = switch input {
            case .text where hadMarkedText || hasMarkedText():
                .unknown
            case .text where !keyTextAccumulator.isEmpty:
                .text(keyTextAccumulator.joined())
            case .text where flags.contains(.option) && !translationEvent.modifierFlags.contains(.option):
                .unknown
            case .text:
                filterSpecial(event.characters ?? "").isEmpty ? .unknown : .text(filterSpecial(event.characters ?? ""))
            default:
                input
            }
            // A key inside a composition sends nothing.
            reportTyped(typed, at: hasMarkedText() && keyTextAccumulator.isEmpty ? nil : sentAt)
        }
    }

    /// A key of the user goes to the tty. `sentAt` is from before the send, so
    /// that the write of the key is never older (`Pane.write`). nil for a key
    /// that sends nothing.
    private func reportTyped(_ input: PasswordKeyInput, at sentAt: ContinuousClock.Instant?) {
        if let sentAt { owningPane?.typedAt = sentAt }
        PasswordPromptMonitor.shared.viewDidType(self, input: input)
    }

    override func doCommand(by selector: Selector) {}

    override func insertText(_ insertString: Any) {
        insertText(insertString, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    override func keyUp(with event: NSEvent) {
        guard let surface else { return }
        var ke = buildKeyEvent(from: event, action: GHOSTTY_ACTION_RELEASE)
        ke.text = nil
        _ = ghostty_surface_key(surface, ke)
    }

    override func flagsChanged(with event: NSEvent) {
        onModifierKeys?()
        guard let surface else { return }
        var ke = buildKeyEvent(from: event, action: isFlagPress(event) ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE)
        ke.text = nil
        _ = ghostty_surface_key(surface, ke)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isAppShortcut(event) { return false }
        // Confirm this view owns keyboard focus BEFORE firing the interaction
        // side effect: AppKit offers key equivalents to the whole hierarchy, so
        // every visible pane in a split receives this. Running `onInteraction`
        // before the guard cleared "needs attention" on untouched panes and
        // posted a poll event per pane per keypress.
        guard window?.firstResponder === self || window?.firstResponder === inputContext else { return false }
        onInteraction?()
        return performBinding(for: event)
    }

    /// Run ghostty's binding of a chord with ⌘, ⌃ or ⌥. False when ghostty
    /// binds nothing to it. `performKeyEquivalent` asks first; the Edit menu
    /// gives a chord that reaches its Copy or Paste back to it.
    func performBinding(for event: NSEvent) -> Bool {
        isGhosttyBinding(event, performs: true)
    }

    /// Whether ghostty binds the chord, and with `performs` runs its action.
    func isGhosttyBinding(_ event: NSEvent, performs: Bool = false) -> Bool {
        guard event.type == .keyDown, let surface else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) || flags.contains(.control) || flags.contains(.option) else { return false }
        var ke = buildKeyEvent(from: event, action: event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS)
        func performIfBinding(_ ke: ghostty_input_key_s) -> Bool {
            guard ghostty_surface_key_is_binding(surface, ke, nil) else { return false }
            if performs { _ = ghostty_surface_key(surface, ke) }
            return true
        }
        // libghostty resolves a unicode binding (`super+c`) from the key's text
        // before its unshifted codepoint, and under a Cyrillic layout the C
        // key's unshifted codepoint is `с` — so with no text, ⌘C and ⌘V matched
        // nothing. The layout's Command-map letter goes in as the text — the
        // letter Ghostty.app gets by sending `event.characters` — and the check
        // and the dispatch must both carry it. It types nothing: ghostty never
        // encodes text for super on macOS.
        guard let text = HotkeyRegistry.commandKeyCharacter(for: event) else { return performIfBinding(ke) }
        return text.withCString { ptr in
            ke.text = ptr
            return performIfBinding(ke)
        }
    }

    // MARK: - Mouse

    private func mousePoint(from event: NSEvent) -> NSPoint {
        let local = convert(event.locationInWindow, from: nil)
        return NSPoint(x: local.x, y: bounds.height - local.y)
    }

    override func mouseDown(with event: NSEvent) {
        onInteraction?()
        guard let surface else { return }
        window?.makeFirstResponder(self)
        syncSurfaceFocus(true)
        onFocus?()
        let pt = mousePoint(from: event)
        // libghostty looks for a link when the pointer changes its cell or
        // when the pane with the keys gets a modifier key. A pane without the
        // keys learns of Command only here, and the release would open no
        // link. So on each Command-press the pointer leaves and comes back,
        // which makes libghostty look again.
        if event.modifierFlags.contains(.command) { ghostty_surface_mouse_pos(surface, -1, -1, mods(event)) }
        ghostty_surface_mouse_pos(surface, pt.x, pt.y, mods(event))
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, mods(event))
    }

    override func mouseUp(with event: NSEvent) {
        // A force click's stages belong to the press it rode on.
        prevPressureStage = 0
        guard let surface else { return }
        let pt = mousePoint(from: event)
        ghostty_surface_mouse_pos(surface, pt.x, pt.y, mods(event))
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, mods(event))
        ghostty_surface_mouse_pressure(surface, 0, 0)
    }

    /// A drag belongs to the view the press went to wherever the pointer goes
    /// — over the sidebar, out of the window — so it reports unfiltered.
    override func mouseDragged(with event: NSEvent) {
        sendMousePos(event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        sendMousePos(event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        sendMousePos(event)
    }

    override func mouseMoved(with event: NSEvent) {
        guard ownsPointer(event) else { return }
        sendMousePos(event)
        focusFollowingMouse()
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        // Undoes the exit's "outside the viewport" below: mouse reporting and
        // link hover both read the position libghostty last heard.
        guard ownsPointer(event) else { return }
        sendMousePos(event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        // A drag that leaves keeps reporting through `mouseDragged`.
        guard NSEvent.pressedMouseButtons == 0, let surface else { return }
        // Negative coordinates are libghostty's "the pointer left": it drops
        // the hovered link (underline, banner, pointing hand) with them.
        ghostty_surface_mouse_pos(surface, -1, -1, mods(event))
    }

    private func sendMousePos(_ event: NSEvent) {
        guard let surface else { return }
        let pt = mousePoint(from: event)
        ghostty_surface_mouse_pos(surface, pt.x, pt.y, mods(event))
    }

    /// Whether the pointer is over this view rather than over something
    /// covering it. The tracking area fires by geometry alone, and what sits
    /// on a pane — a locked desktop widget's shield, a split's resize band —
    /// owns the pointer where it is; a shielded widget's program must not hear
    /// the pointer move any more than it hears a click.
    private func ownsPointer(_ event: NSEvent) -> Bool {
        ownsPointer(at: event.locationInWindow)
    }

    /// Ghostty's `focus-follows-mouse`: the pointer moving over a pane of the
    /// key window focuses it, as a click would. Only focus held by another
    /// pane moves — the palette, the search bar or a rename field keeps it,
    /// which is Ghostty.app's command-palette exception generalized.
    private func focusFollowingMouse() {
        guard let window, window.isKeyWindow, !hasKeyboardFocus,
              window.firstResponder is GhosttyTerminalNSView,
              GhosttyApp.shared.focusFollowsMouse
        else { return }
        window.makeFirstResponder(self)
    }

    override func rightMouseDown(with event: NSEvent) {
        onInteraction?()
        guard let surface else { return super.rightMouseDown(with: event) }
        let pt = mousePoint(from: event)
        ghostty_surface_mouse_pos(surface, pt.x, pt.y, mods(event))
        if ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, mods(event)) {
            return
        }
        // Not consumed: AppKit's own right-click handling asks `menu(for:)`.
        super.rightMouseDown(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let surface else { return }
        let pt = mousePoint(from: event)
        ghostty_surface_mouse_pos(surface, pt.x, pt.y, mods(event))
        if !ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, mods(event)) {
            super.rightMouseUp(with: event)
        }
    }

    override func otherMouseDown(with event: NSEvent) {
        onInteraction?()
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(
            surface,
            GHOSTTY_MOUSE_PRESS,
            Self.mouseButton(fromNSEventButtonNumber: event.buttonNumber),
            mods(event)
        )
    }

    override func otherMouseUp(with event: NSEvent) {
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(
            surface,
            GHOSTTY_MOUSE_RELEASE,
            Self.mouseButton(fromNSEventButtonNumber: event.buttonNumber),
            mods(event)
        )
    }

    // MARK: - Force click

    /// The force-click stage the current press has reached; reset on release.
    private var prevPressureStage = 0

    override func pressureChange(with event: NSEvent) {
        guard let surface else { return }
        // libghostty first: a deep press under a held left button selects the
        // word there, and Look Up reads the state it sets.
        ghostty_surface_mouse_pressure(surface, UInt32(event.stage), Double(event.pressure))
        // Look Up once per press, on the move into stage 2 (the force click).
        guard prevPressureStage < 2 else { return }
        prevPressureStage = event.stage
        guard event.stage == 2, Self.forceClickLooksUp else { return }
        quickLook(with: event)
    }

    /// System Settings → Trackpad → "Force Click and haptic feedback". There
    /// is no API for it; Ghostty.app reads the same global key.
    private static var forceClickLooksUp: Bool {
        CFPreferencesGetAppBooleanValue("com.apple.trackpad.forceClick" as CFString, kCFPreferencesAnyApplication, nil)
    }

    /// Look Up (force click, ⌃⌘D, a three-finger tap): the dictionary popover
    /// for the word under the pointer, drawn in the terminal's font.
    override func quickLook(with event: NSEvent) {
        guard let target = quickLookTarget() else { return super.quickLook(with: event) }
        showDefinition(for: target.text, at: target.origin)
    }

    /// The word under the pointer in the terminal's font, and the point that
    /// the popover of Look Up points at: the left end of the word's
    /// baseline, in view coordinates. nil when there is no word.
    func quickLookTarget() -> (text: NSAttributedString, origin: NSPoint)? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        guard ghostty_surface_quicklook_word(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard text.text_len > 0 else { return nil }
        var attributes: [NSAttributedString.Key: Any] = [:]
        if let fontRaw = ghostty_surface_quicklook_font(surface) {
            // A +1 copy: the dictionary keeps its own reference.
            let font = Unmanaged<CTFont>.fromOpaque(fontRaw)
            attributes[.font] = font.takeUnretainedValue()
            font.release()
        }
        // libghostty's origin is top-left, AppKit's bottom-left.
        let origin = NSPoint(x: text.tl_px_x, y: bounds.height - text.tl_px_y)
        return (NSAttributedString(string: String(cString: text.text), attributes: attributes), origin)
    }

    /// NSEvent.buttonNumber → libghostty button, mirroring the Ghostty mac
    /// app's mapping: 0=left, 1=right, 2=middle, 3=back (button 8),
    /// 4=forward (button 9), then the remaining extra buttons.
    static func mouseButton(fromNSEventButtonNumber buttonNumber: Int) -> ghostty_input_mouse_button_e {
        switch buttonNumber {
        case 0: GHOSTTY_MOUSE_LEFT
        case 1: GHOSTTY_MOUSE_RIGHT
        case 2: GHOSTTY_MOUSE_MIDDLE
        case 3: GHOSTTY_MOUSE_EIGHT
        case 4: GHOSTTY_MOUSE_NINE
        case 5: GHOSTTY_MOUSE_SIX
        case 6: GHOSTTY_MOUSE_SEVEN
        case 7: GHOSTTY_MOUSE_FOUR
        case 8: GHOSTTY_MOUSE_FIVE
        case 9: GHOSTTY_MOUSE_TEN
        case 10: GHOSTTY_MOUSE_ELEVEN
        default: GHOSTTY_MOUSE_UNKNOWN
        }
    }

    /// A pinch scales the picture of the pane under the pointer
    /// (`PaneZoomController`). It never changes the tile zoom (Zoom Pane):
    /// one gesture has one action. libghostty reads no magnify event. The
    /// pane takes focus at the start of the pinch, so that Reset Zoom acts
    /// on it.
    override func magnify(with event: NSEvent) {
        guard surface != nil else { return super.magnify(with: event) }
        onInteraction?()
        if event.phase.contains(.began) || event.phase.isEmpty { window?.makeFirstResponder(self) }
        let phase: PaneZoomController.PinchPhase = if event.phase.isEmpty {
            .unphased
        } else if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            .ended
        } else {
            .moves
        }
        pictureZoom.pinch(by: event.magnification, at: mousePoint(from: event), phase: phase)
    }

    /// While the picture is zoomed, a two-finger scroll pans it first, and
    /// scrolls the terminal only with what the pan cannot take at its edge.
    /// A wheel that is not precise always scrolls.
    override func scrollWheel(with event: NSEvent) {
        onInteraction?()
        guard pictureZoom.isZoomed, event.hasPreciseScrollingDeltas else { return forwardScrollWheel(event) }
        let leftover = pictureZoom.pan(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
        guard leftover != .zero else { return }
        forwardScrollWheel(event, deltaX: leftover.width, deltaY: leftover.height)
    }

    /// Mirror of the core's scroll accumulator. See `ScrollbarSurface`.
    var scrollAccumulator = ScrollAccumulator()

    /// The scroll mods of libghostty for a wheel event: precision and momentum.
    static func scrollMods(for event: NSEvent) -> ghostty_input_scroll_mods_t {
        var scrollMods: ghostty_input_scroll_mods_t = 0
        if event.hasPreciseScrollingDeltas { scrollMods |= 1 }
        scrollMods |= scrollMomentum(for: event.momentumPhase) << 1
        return scrollMods
    }

    private static func scrollMomentum(for phase: NSEvent.Phase) -> ghostty_input_scroll_mods_t {
        switch phase {
        case .began: 1
        case .stationary: 2
        case .changed: 3
        case .ended: 4
        case .cancelled: 5
        case .mayBegin: 6
        default: 0
        }
    }

    // MARK: - Context menu

    /// AppKit asks for the menu on a right click libghostty didn't consume
    /// (`rightMouseDown` hands those to super) and on a ⌃-click, which it asks
    /// about before any mouse event.
    override func menu(for event: NSEvent) -> NSMenu? {
        switch event.type {
        case .rightMouseDown:
            break
        case .leftMouseDown:
            // Ghostty.app's rule: ⌃-click is a right click, unless a program
            // is capturing the mouse — then it gets the ⌃-click as a click.
            guard event.modifierFlags.contains(.control), let surface,
                  !ghostty_surface_mouse_captured(surface)
            else { return nil }
            // With a menu up the press never reaches `mouseDown`, so send the
            // right press a right click would have: `right-click-action` acts
            // on it (by default, selecting the word for the menu's Copy).
            let pt = mousePoint(from: event)
            ghostty_surface_mouse_pos(surface, pt.x, pt.y, mods(event))
            _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, mods(event))
        default:
            return nil
        }
        contextMenuPoint = convert(event.locationInWindow, from: nil)
        return contextMenu()
    }

    private func contextMenu() -> NSMenu {
        let menu = NSMenu(title: String(localized: "Terminal", comment: "Title of the right-click menu of a pane"))
        // Auto-enabling would override every `isEnabled` below: the items
        // target this view, and its `validateMenuItem` answers only the Edit
        // menu's actions. Off, the explicit states (Paste, Jump to Top/Bottom)
        // hold.
        menu.autoenablesItems = false
        if canCopy {
            let copy = NSMenuItem(title: String(localized: "Copy"), action: #selector(handleCopy), keyEquivalent: "")
            copy.target = self
            GhosttyKeyEquivalent.apply(action: "copy_to_clipboard", in: GhosttyApp.shared.config, to: copy)
            menu.addItem(copy)
        }
        let paste = NSMenuItem(title: String(localized: "Paste"), action: #selector(handlePaste), keyEquivalent: "")
        paste.target = self
        paste.isEnabled = canPaste
        GhosttyKeyEquivalent.apply(action: "paste_from_clipboard", in: GhosttyApp.shared.config, to: paste)
        menu.addItem(paste)
        if OnDeviceModel.availability == .available {
            let hasSelection = surface.map(ghostty_surface_has_selection) ?? false
            let explain = NSMenuItem(
                title: hasSelection ? String(localized: "Explain Selection") : String(localized: "Explain Output"),
                action: #selector(handleExplain),
                keyEquivalent: ""
            )
            explain.target = self
            HotkeyMenuSync.apply(.explainOutput, to: explain)
            menu.addItem(explain)
        }
        menu.addItem(.separator())
        addScrollNavigationItems(menu)
        menu.addItem(.separator())
        addSplitItem(menu, String(localized: "Split Right"), .horizontal, .second, hotkey: .splitRight)
        addSplitItem(menu, String(localized: "Split Left"), .horizontal, .first)
        addSplitItem(menu, String(localized: "Split Down"), .vertical, .second, hotkey: .splitDown)
        addSplitItem(menu, String(localized: "Split Up"), .vertical, .first)
        if onZoomRequest != nil {
            menu.addItem(.separator())
            let zoom = NSMenuItem(
                title: isZoomed ? String(localized: "Restore Pane") : String(localized: "Zoom Pane"),
                action: #selector(handleZoom),
                keyEquivalent: ""
            )
            zoom.target = self
            HotkeyMenuSync.apply(.zoomPane, to: zoom)
            menu.addItem(zoom)
        }
        if pictureZoom.isZoomed {
            if onZoomRequest == nil { menu.addItem(.separator()) }
            let reset = NSMenuItem(title: String(localized: "Reset Zoom"), action: #selector(handleResetZoom), keyEquivalent: "")
            reset.target = self
            HotkeyMenuSync.apply(.resetZoom, to: reset)
            menu.addItem(reset)
        }
        return menu
    }

    @objc
    private func handleResetZoom() {
        pictureZoom.reset()
    }

    @objc
    func handleCopy() {
        sendBindingAction("copy_to_clipboard")
    }

    @objc
    private func handleZoom() {
        onZoomRequest?()
    }

    @objc
    private func handleExplain() {
        explainOutput(at: contextMenuPoint)
    }

    private func addScrollNavigationItems(_ menu: NSMenu) {
        let jumpToTop = NSMenuItem(title: String(localized: "Jump to Top"), action: #selector(handleJumpToTop), keyEquivalent: "")
        jumpToTop.target = self
        jumpToTop.isEnabled = lastScrollbarSnapshot?.canScrollUp ?? false
        GhosttyKeyEquivalent.apply(action: "scroll_to_top", in: GhosttyApp.shared.config, to: jumpToTop)
        menu.addItem(jumpToTop)

        let jumpToBottom = NSMenuItem(title: String(localized: "Jump to Bottom"), action: #selector(handleJumpToBottom), keyEquivalent: "")
        jumpToBottom.target = self
        jumpToBottom.isEnabled = lastScrollbarSnapshot?.canScrollDown ?? false
        GhosttyKeyEquivalent.apply(action: "scroll_to_bottom", in: GhosttyApp.shared.config, to: jumpToBottom)
        menu.addItem(jumpToBottom)
    }

    @objc
    private func handleJumpToTop() {
        sendBindingAction("scroll_to_top")
    }

    @objc
    private func handleJumpToBottom() {
        sendBindingAction("scroll_to_bottom")
    }

    /// Run a ghostty keybind action (`scroll_to_top`, `search:foo`, …) against
    /// this surface. libghostty answers false for an action it can't parse or
    /// perform, which would otherwise be a silent no-op.
    func sendBindingAction(_ action: String) {
        guard let surface else { return }
        if !ghostty_surface_binding_action(surface, action, UInt(action.utf8.count)) {
            logger.warning("binding action failed: \(action, privacy: .public)")
        }
    }

    private func addSplitItem(
        _ menu: NSMenu,
        _ title: String,
        _ dir: SplitDirection,
        _ pos: SplitPosition,
        hotkey: HotkeyAction? = nil
    ) {
        let item = NSMenuItem(title: title, action: #selector(handleSplit(_:)), keyEquivalent: "")
        item.target = self
        if let hotkey { HotkeyMenuSync.apply(hotkey, to: item) }
        item.representedObject = ContextSplit(direction: dir, position: pos)
        menu.addItem(item)
    }

    @objc
    func handlePaste() {
        onInteraction?()
        window?.makeFirstResponder(self)
        // ghostty's own paste, as ⌘V: it brackets the text and obeys
        // `clipboard-paste-protection`.
        sendBindingAction("paste_from_clipboard")
    }

    @objc
    private func handleSplit(_ sender: NSMenuItem) {
        guard let split = sender.representedObject as? ContextSplit else { return }
        onSplitRequest?(split.direction, split.position)
    }

    private final class ContextSplit: NSObject {
        let direction: SplitDirection
        let position: SplitPosition
        init(direction: SplitDirection, position: SplitPosition) {
            self.direction = direction
            self.position = position
        }
    }

    // MARK: - Search

    func sendSearchQuery(_ needle: String) {
        sendBindingAction("search:\(needle)")
    }

    func navigateSearch(direction: SearchDirection) {
        sendBindingAction("navigate_search:\(direction.rawValue)")
    }

    func endSearch() {
        sendBindingAction("end_search")
    }

    func startSearch() {
        sendBindingAction("start_search")
    }

    enum SearchDirection: String { case next, previous }

    // MARK: - Key event helpers

    private func buildKeyEvent(from event: NSEvent, action: ghostty_input_action_e) -> ghostty_input_key_s {
        var ke = ghostty_input_key_s()
        ke.action = action
        ke.keycode = UInt32(event.keyCode)
        ke.mods = mods(event)
        ke.consumed_mods = GHOSTTY_MODS_NONE
        ke.composing = false
        ke.text = nil
        ke.unshifted_codepoint = unshiftedCodepoint(from: event)
        return ke
    }

    private func consumedMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        // ctrl/command never contribute to text translation; assume everything
        // else did. Matches Ghostty's own app behavior.
        var m = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.capsLock) { m |= GHOSTTY_MODS_CAPS.rawValue }
        return ghostty_input_mods_e(rawValue: m)
    }

    private func mods(_ event: NSEvent) -> ghostty_input_mods_e {
        var m = GHOSTTY_MODS_NONE.rawValue
        let f = event.modifierFlags
        if f.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }
        if f.contains(.control) { m |= GHOSTTY_MODS_CTRL.rawValue }
        if f.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }
        if f.contains(.command) { m |= GHOSTTY_MODS_SUPER.rawValue }
        if f.contains(.capsLock) { m |= GHOSTTY_MODS_CAPS.rawValue }
        // Side bits: NSEvent's modifierFlags include device-dependent bits
        // (NX_DEVICE{L,R}*KEYMASK) that tell us which physical modifier key was
        // pressed. libghostty needs the side bit to honor macos-option-as-alt =
        // left/right (and the equivalent shift/ctrl/super distinctions). The
        // SIDE bit is "1 = right" and is only meaningful when the base mod is
        // set, so we mark it whenever the right key is down and the left is
        // not — matching how Ghostty's own macOS app reports sides.
        let raw = f.rawValue
        let leftShift: UInt = 0x02, rightShift: UInt = 0x04
        let leftCtrl: UInt = 0x01, rightCtrl: UInt = 0x2000
        let leftAlt: UInt = 0x20, rightAlt: UInt = 0x40
        let leftCmd: UInt = 0x08, rightCmd: UInt = 0x10
        if raw & rightShift != 0, raw & leftShift == 0 { m |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if raw & rightCtrl != 0, raw & leftCtrl == 0 { m |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if raw & rightAlt != 0, raw & leftAlt == 0 { m |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if raw & rightCmd != 0, raw & leftCmd == 0 { m |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(rawValue: m)
    }

    private func isFlagPress(_ event: NSEvent) -> Bool {
        let f = event.modifierFlags
        switch event.keyCode {
        case 56,
             60: return f.contains(.shift)
        case 58,
             61: return f.contains(.option)
        case 59,
             62: return f.contains(.control)
        case 55,
             54: return f.contains(.command)
        case 57: return f.contains(.capsLock)
        default: return false
        }
    }

    private func filterSpecial(_ text: String) -> String {
        guard let scalar = text.unicodeScalars.first else { return "" }
        let v = scalar.value
        if v < 0x20 || (0xF700 ... 0xF8FF).contains(v) { return "" }
        return text
    }

    /// Builds a synthetic NSEvent whose modifier flags reflect libghostty's
    /// translation policy — with macos-option-as-alt on, Option is stripped so
    /// `characters(byApplyingModifiers:)` returns the unshifted char ("b")
    /// instead of the macOS special char ("∫"). Falls back to the original
    /// event if no rewrite is needed or if NSEvent.keyEvent fails.
    private func translatedEvent(for event: NSEvent) -> NSEvent {
        guard let surface else { return event }
        let originalMods = mods(event)
        let translationModsRaw = ghostty_surface_key_translation_mods(surface, originalMods).rawValue
        var translationFlags = event.modifierFlags
        for (bit, flag) in [
            (GHOSTTY_MODS_SHIFT.rawValue, NSEvent.ModifierFlags.shift),
            (GHOSTTY_MODS_CTRL.rawValue, NSEvent.ModifierFlags.control),
            (GHOSTTY_MODS_ALT.rawValue, NSEvent.ModifierFlags.option),
            (GHOSTTY_MODS_SUPER.rawValue, NSEvent.ModifierFlags.command),
        ] {
            if translationModsRaw & bit != 0 { translationFlags.insert(flag) } else { translationFlags.remove(flag) }
        }
        if translationFlags == event.modifierFlags { return event }
        let translatedChars = event.characters(byApplyingModifiers: translationFlags) ?? ""
        return NSEvent.keyEvent(
            with: event.type,
            location: event.locationInWindow,
            modifierFlags: translationFlags,
            timestamp: event.timestamp,
            windowNumber: event.windowNumber,
            context: nil,
            characters: translatedChars,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat,
            keyCode: event.keyCode
        ) ?? event
    }

    private func unshiftedCodepoint(from event: NSEvent) -> UInt32 {
        guard event.type == .keyDown || event.type == .keyUp,
              let chars = event.characters(byApplyingModifiers: []),
              let scalar = chars.unicodeScalars.first
        else { return 0 }
        return scalar.value
    }

    // MARK: - Drag & drop

    /// Pasteboard types we accept when something is dragged onto the surface.
    private static let dropTypes: Set<NSPasteboard.PasteboardType> = [.string, .fileURL, .URL]

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let types = sender.draggingPasteboard.types, !Set(types).isDisjoint(with: Self.dropTypes) else {
            return []
        }
        // .copy gives the drop the familiar green "+" cursor.
        return .copy
    }

    /// Drops insert the escaped file path(s) / URL at the cursor. File URLs are
    /// shell-escaped individually and space-joined; plain strings are inserted
    /// verbatim (they may be a command the user means to run).
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard

        let content: String? = if let url = pb.string(forType: .URL) {
            GhosttyCallbacks.shellEscape(url)
        } else if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], !urls.isEmpty {
            urls
                .map { GhosttyCallbacks.shellEscape($0.path(percentEncoded: false)) }
                .joined(separator: " ")
        } else if let str = pb.string(forType: .string) {
            str
        } else {
            nil
        }

        guard let content else { return false }
        // Defer the insert (as Ghostty does) so the drag session fully unwinds
        // before we mutate the terminal buffer.
        DispatchQueue.main.async {
            self.insertText(content, replacementRange: NSRange(location: 0, length: 0))
        }
        return true
    }
}

// MARK: - Programmatic text input

extension GhosttyTerminalNSView {
    /// Write text to the terminal as if pasted — the same `ghostty_surface_key`
    /// text path `insertText` takes outside a key event, bypassing keyboard
    /// handling entirely. The control CLI's `pane run` uses this to type a
    /// command (plus newline) into a live shell. Returns false when the
    /// surface doesn't exist yet, so callers can report the miss instead of
    /// silently dropping input.
    @discardableResult
    func sendText(_ text: String) -> Bool {
        guard let surface, !text.isEmpty else { return false }
        // Same liveness signal a keystroke sends (poll resume, seen), so an
        // injected command updates the tab title promptly.
        onInteraction?()
        // Text a program reads at a password prompt is the password, whoever
        // typed it — the e2e suite answers prompts this way (`pane type`).
        PasswordPromptMonitor.shared.viewDidSendText(self, text: text)
        text.withCString { ptr in
            _ = ghostty_surface_key(surface, Self.textOnlyKeyEvent(ptr))
        }
        return true
    }

    /// Type a saved password into the program reading it, then Return. The
    /// password goes through the same text path as `sendText` — not paste, so
    /// no bracketed-paste markers reach the password read. The Return rides
    /// `sendKey`, so it does ping `onInteraction`, exactly as a Return the
    /// user presses.
    /// `submit: false` leaves the Return to the user (an on-demand fill into
    /// a line that echoes).
    @discardableResult
    func sendSecret(_ secret: String, submit: Bool = true) -> Bool {
        guard let surface, !secret.isEmpty else { return false }
        secret.withCString { ptr in
            _ = ghostty_surface_key(surface, Self.textOnlyKeyEvent(ptr))
        }
        return submit ? sendKey(keyCode: 36, mods: []) : true
    }

    /// The cursor cell, in this view's coordinates — where a popover about
    /// the line being typed on points. libghostty reports it for the IME
    /// candidate window (`firstRect(forCharacterRange:)` below), shift from
    /// smooth scrolling included. Nil when there's no surface or the cursor is
    /// outside the visible bounds. libghostty gives the cursor's place on the
    /// screen, also when the user scrolled back.
    func cursorCellRect() -> NSRect? {
        guard let surface else { return nil }
        var x: Double = 0, y: Double = 0, w: Double = 0, h: Double = 0
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)
        guard h > 0 else { return nil }
        return Self.cursorCellRect(imePoint: NSRect(x: x, y: y, width: w, height: h), in: bounds)
    }

    /// The cell in view coordinates, from libghostty's IME point. The point's
    /// y is the bottom edge of the cursor's row, measured from the top of the
    /// view, so the row goes up from it.
    static func cursorCellRect(imePoint point: NSRect, in bounds: NSRect) -> NSRect? {
        let rect = NSRect(x: point.minX, y: bounds.height - point.minY, width: max(point.width, 1), height: point.height)
        return bounds.intersects(rect) ? rect.intersection(bounds) : nil
    }

    /// Send a single key chord through libghostty's key-*encoding* path — the
    /// same `ghostty_surface_key` route a real `keyDown` takes, NOT the text
    /// paste path `sendText` uses. This is what lets the control CLI deliver a
    /// control key (`ctrl+c`, `ctrl+\`), a named key (`escape`, `tab`, `up`), a
    /// printable key (`a`, `space`, `shift+1`), or any modified chord. libghostty
    /// does the mode-dependent encoding (control bytes, application cursor keys,
    /// Kitty protocol) from `keycode` + `mods`, so callers pass primitives, not
    /// bytes — with one exception it cannot derive: **a printable character
    /// comes only from the event's `text`**. A keycode-and-mods-only event for a
    /// bare letter encodes to nothing at all and vanishes silently, which is
    /// exactly what `pane key a` used to do. So printable chords carry the text
    /// their token names, the same way `keyDown` passes `event.characters`.
    ///
    /// A full press→release cycle is issued so encodings that distinguish the
    /// two (e.g. Kitty keyboard) see a complete event. Returns false when the
    /// surface isn't created yet, so the caller can report the miss.
    ///
    /// `keyCode` is a hardware key code (Carbon `kVK_*`), `mods` the modifier
    /// set — exactly what `HotkeyRegistry.parseShortcut` yields, so the CLI can
    /// reuse that grammar (`\` → 42, `c` → 8, `escape` → 53, `up` → 126).
    @discardableResult
    func sendKey(keyCode: UInt16, mods flags: NSEvent.ModifierFlags) -> Bool {
        guard let surface else { return false }
        // The same gate as `keyDown`, so `pane copy-mode key` drives copy
        // mode the way the keyboard does (the e2e suite has no keyboard).
        if copyMode.isActive, copyMode.handle(CopyModeKey(keyCode: keyCode, flags: flags)) { return true }
        onInteraction?()
        PasswordPromptMonitor.shared.viewDidSendKey(self, keyCode: keyCode, mods: flags)
        for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
            Self.withChordEvent(keyCode: keyCode, mods: flags, action: action) { ke in
                _ = ghostty_surface_key(surface, ke)
            }
        }
        return true
    }

    /// Build the libghostty key event for a CLI chord (`sendKey`) and pass it
    /// to `body`. The event's text pointer is valid only inside `body`.
    private static func withChordEvent(
        keyCode: UInt16,
        mods flags: NSEvent.ModifierFlags,
        action: ghostty_input_action_e,
        _ body: (ghostty_input_key_s) -> Void
    ) {
        var m = GHOSTTY_MODS_NONE.rawValue
        if flags.contains(.shift) { m |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { m |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { m |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { m |= GHOSTTY_MODS_SUPER.rawValue }
        let text = chordText(keyCode: keyCode, mods: flags)
        var ke = ghostty_input_key_s()
        ke.action = action
        ke.keycode = UInt32(keyCode)
        ke.mods = ghostty_input_mods_e(rawValue: m)
        // Shift produced the character, so it's consumed — same policy
        // `keyDown` applies to its own translated text.
        ke.consumed_mods = text != nil && flags.contains(.shift)
            ? ghostty_input_mods_e(rawValue: GHOSTTY_MODS_SHIFT.rawValue)
            : GHOSTTY_MODS_NONE
        ke.composing = false
        // The unshifted codepoint lets libghostty compute the control byte for
        // letter chords (`ctrl+c` → keycode 8, unshifted 0x63 → 0x03). Named /
        // non-character keys leave it 0 and are driven by keycode alone.
        ke.unshifted_codepoint = unshiftedCodepoint(forKeyCode: keyCode)
        // Text rides the press only, mirroring `keyUp`, which never carries
        // it — a release that repeated the character would type it twice
        // under any protocol that reports releases.
        if action == GHOSTTY_ACTION_PRESS, let text {
            text.withCString { ptr in
                ke.text = ptr
                body(ke)
            }
        } else {
            ke.text = nil
            body(ke)
        }
    }

    /// The literal text of a CLI chord. Ctrl/Cmd/Option chords stay on the
    /// keycode-only path: ctrl encodes its control byte from
    /// `unshifted_codepoint`, cmd is never forwarded as text, and an Option
    /// chord's text is a layout translation this path has no NSEvent to read.
    /// Everything else — bare and shift-only printables — needs its literal
    /// character or libghostty emits nothing.
    private static func chordText(keyCode: UInt16, mods flags: NSEvent.ModifierFlags) -> String? {
        flags.isDisjoint(with: [.control, .command, .option])
            ? HotkeyRegistry.printableText(forKeyCode: keyCode, shift: flags.contains(.shift))
            : nil
    }

    /// The unshifted Unicode scalar for a hardware key code, for the small set
    /// of keys the control CLI can address. Mirrors what `keyDown` derives from
    /// `NSEvent.characters(byApplyingModifiers: [])`, but from a keycode alone
    /// since a CLI-driven key has no NSEvent. 0 for keys with no single base
    /// character (arrows, tab, escape) — libghostty encodes those from keycode.
    private static func unshiftedCodepoint(forKeyCode keyCode: UInt16) -> UInt32 {
        guard let token = HotkeyRegistry.baseToken(forKeyCode: keyCode),
              token.count == 1, let scalar = token.unicodeScalars.first
        else { return 0 }
        return scalar.value
    }
}

// MARK: - Read-only introspection (control CLI `pane inspect`/`dump`)

extension GhosttyTerminalNSView {
    /// Tells the session that the user saw the pane (`PaneSession.seen`).
    func sendSeen() {
        channelRuntime?.route.input.seen()
    }

    /// The live terminal grid + cell/surface pixel dimensions
    /// (`ghostty_surface_size`), or nil when the surface isn't created yet.
    /// Ask the session to make this surface's client its leader (#345), so
    /// the pty follows THIS surface's size. A `claim` message on the pane's
    /// channel; a claim before the first attach waits for it.
    ///
    /// Refuses before the surface has a real size: a surface that has not
    /// laid out yet (an off-screen tab, the incubator) would resize the shared
    /// pty to a placeholder for every client at once.
    @discardableResult
    func sendLeadershipClaim() -> Bool {
        guard let size = surfaceSize, size.columns > 0, size.rows > 0, let runtime = channelRuntime else { return false }
        runtime.route.input.claim(grid: nil)
        return true
    }

    /// Write raw bytes straight to the pty, with none of the password
    /// capture and submission reports that `sendText` makes.
    ///
    /// Rides the key path with only `.text` set: libghostty writes such an
    /// event's bytes verbatim under both its legacy and kitty encoders (no
    /// keycode, so no CSI-u translation). NOT `ghostty_surface_text`, which
    /// routes through the clipboard-paste path and would wrap this in
    /// bracketed paste and run it past the unsafe-paste check.
    @discardableResult
    private func sendControlSequence(_ sequence: String) -> Bool {
        guard let surface, !sequence.isEmpty else { return false }
        sequence.withCString { ptr in
            _ = ghostty_surface_key(surface, Self.textOnlyKeyEvent(ptr))
        }
        return true
    }

    /// A key event that carries ONLY text — the shape `sendText` rides on.
    ///
    /// The keycode is set to a value no physical key has, not left at zero. A
    /// zero-initialised `ghostty_input_key_s` has `keycode == 0`, and on macOS
    /// virtual keycode 0 is the `A` key (`kVK_ANSI_A`; libghostty's
    /// `keycodes.zig` maps native `0x0000` to `key_a`), so every text-only
    /// event used to reach libghostty as a *physical A press* whose text
    /// happened to be a paste or a control sequence — visible to keybinding
    /// lookup (an unmodified `a` binding would have swallowed a paste) and to
    /// the inspector. `0xFFFF` is the table's own "no native code" marker, so
    /// it resolves to `unidentified`. Encoding is unchanged either way: with no
    /// kitty entry and no unshifted codepoint both encoders write the text
    /// verbatim, which is the behaviour these callers rely on.
    ///
    /// What this does NOT avoid: libghostty treats any non-modifier key that
    /// produced bytes as typing — it clears the selection
    /// (`selection-clear-on-typing`) and scrolls the viewport to the bottom
    /// (`scroll-to-bottom = keystroke`). That is right for `sendText`, which
    /// is typing.
    private static func textOnlyKeyEvent(_ text: UnsafePointer<CChar>) -> ghostty_input_key_s {
        var ke = ghostty_input_key_s()
        ke.action = GHOSTTY_ACTION_PRESS
        ke.keycode = unidentifiedKeycode
        ke.text = text
        return ke
    }

    /// See `textOnlyKeyEvent`.
    private static let unidentifiedKeycode: UInt32 = 0xFFFF

    #if DEBUG
    /// DEBUG-ONLY: drive `ghostty_surface_set_size` once, directly, bypassing
    /// SwiftUI layout — so a resize/reflow transition can be reproduced in
    /// isolation (issue #167) instead of confounded with the reparent + layout
    /// storm the normal path fires. Converts the requested grid to backing
    /// pixels via the live cell dimensions. Returns false if the surface isn't
    /// ready or the cell size is unknown. Never compiled into Release.
    @discardableResult
    func debugResizeSurface(cols: Int, rows: Int) -> Bool {
        guard let surface, cols > 0, rows > 0 else { return false }
        let size = ghostty_surface_size(surface)
        guard size.cell_width_px > 0, size.cell_height_px > 0 else { return false }
        let widthPx = UInt32(cols) * size.cell_width_px
        let heightPx = UInt32(rows) * size.cell_height_px
        ghostty_surface_set_size(surface, widthPx, heightPx)
        return true
    }

    /// DEBUG-ONLY: give this view a manual surface (no pty, no shell, no
    /// session), as the Settings previews have (`PreviewSurfaceView`), so a
    /// unit test reads a live surface. The test feeds the text
    /// (`ghostty_surface_feed`), and the writes of the surface go nowhere.
    /// The userdata is nil, so `GhosttyCallbacks` ignores the surface, unless
    /// the test asks for the callbacks (a click on a link).
    /// `destroySurface` frees it. False with no app, no window or no size.
    func makeManualSurfaceForTesting(callbacks: Bool = false) -> Bool {
        guard surface == nil, let window, let app = GhosttyApp.shared.app else { return false }
        let backing = convertToBacking(bounds).size
        guard backing.width > 0, backing.height > 0 else { return false }
        var config = ghostty_surface_config_new()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(nsview: Unmanaged.passUnretained(self).toOpaque()))
        config.userdata = callbacks ? Unmanaged.passUnretained(self).toOpaque() : nil
        config.scale_factor = Double(window.backingScaleFactor)
        config.context = GHOSTTY_SURFACE_CONTEXT_SPLIT
        config.initial_width_px = UInt32(backing.width)
        config.initial_height_px = UInt32(backing.height)
        PreviewSurfaceView.enableManualIO(&config)
        surface = ghostty_surface_new(app, &config)
        observeFrames()
        updateMetalLayerSize()
        return surface != nil
    }
    #endif
}

// MARK: - NSTextInputClient

extension GhosttyTerminalNSView: @preconcurrency NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        // A commit always ends the composition — including an empty one, which
        // is how some input sources signal "abandon what you were composing".
        // Clearing before the empty-text bail keeps `hasMarkedText` honest.
        _markedRange = NSRange(location: NSNotFound, length: 0)
        if let surface { ghostty_surface_preedit(surface, nil, 0) }
        guard !text.isEmpty else { return }
        if currentKeyEvent != nil {
            keyTextAccumulator.append(text)
        } else if let surface {
            owningPane?.typedAt = .now
            text.withCString { ptr in
                var ke = ghostty_input_key_s()
                ke.action = GHOSTTY_ACTION_PRESS
                ke.text = ptr
                _ = ghostty_surface_key(surface, ke)
            }
        }
    }

    /// `_markedRange` mirrors AppKit's composition state, so it is maintained on
    /// EVERY call the input system makes — never gated on there being a surface.
    /// A `guard let surface` here used to skip the bookkeeping, which desynced
    /// the mirror from AppKit in both directions across a `destroySurface()`:
    /// a composition begun without a surface read as not-composing, and one
    /// ended without a surface stayed marked forever. The latter is the
    /// damaging direction — see `discardMarkedText`.
    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        _markedRange = text.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: text.utf16.count)
        guard let surface else { return }
        text.withCString { ghostty_surface_preedit(surface, $0, UInt(text.utf8.count)) }
    }

    func unmarkText() {
        _markedRange = NSRange(location: NSNotFound, length: 0)
        if let surface { ghostty_surface_preedit(surface, nil, 0) }
    }

    func selectedRange() -> NSRange {
        guard let surface else { return NSRange() }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
    }

    func markedRange() -> NSRange {
        _markedRange
    }

    func hasMarkedText() -> Bool {
        _markedRange.location != NSNotFound
    }

    /// Abandons an in-flight IME composition, clearing both our mirror of it
    /// and the input source's own state.
    ///
    /// AppKit does not promise an `unmarkText` (or a commit) when focus leaves
    /// a view mid-composition, and a stranded `_markedRange` is not a cosmetic
    /// leak: `keyDown`'s composing branch forwards NOTHING for an unmodified
    /// key — not the translated text, not even an encoded keypress — so the
    /// pane's keyboard goes dead for ordinary typing while modifier chords keep
    /// working. Nothing in the view could recover from that state on its own,
    /// because the only two exits (`insertText`/`unmarkText`) are calls the
    /// input system makes and it believes the composition is already over.
    ///
    /// `discardMarkedText()` is what tells the input source to drop its half;
    /// our own state is cleared first so a re-entrant callback can't revive it.
    /// `inputContext` is read before `super.resignFirstResponder()` runs, since
    /// AppKit returns nil for a view that is no longer the first responder.
    func discardMarkedText() {
        guard hasMarkedText() else { return }
        unmarkText()
        inputContext?.discardMarkedText()
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        nil
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        [.underlineStyle, .backgroundColor]
    }

    func characterIndex(for point: NSPoint) -> Int {
        NSNotFound
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else { return .zero }
        var x: Double = 0, y: Double = 0, w: Double = 0, h: Double = 0
        ghostty_surface_ime_point(surface, &x, &y, &w, &h)
        let viewPt = NSPoint(x: x, y: bounds.height - y)
        let screenPt = window?.convertPoint(toScreen: convert(viewPt, to: nil)) ?? viewPt
        return NSRect(x: screenPt.x, y: screenPt.y - h, width: w, height: h)
    }
}
