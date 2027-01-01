import AppKit
import SwiftUI

// MARK: - Motion

/// The palette's one motion: the pills. A frame pushed or popped comes and
/// goes through SwiftUI's `blurReplace`, the system's own blur-and-scale,
/// on a short curve. The panel itself appears and vanishes in one frame — a
/// view inside the window cannot get the window-level fade and backdrop
/// blur a panel like the quick terminal's gets for free, and a transition
/// drawn in its place read as a slower fade, so it has none.
@MainActor
enum PaletteMotion {
    static let duration: TimeInterval = 0.12
    static var animation: Animation { .easeOut(duration: duration) }
    static var transition: BlurReplaceTransition { .blurReplace }
}

// MARK: - Insets

/// The horizontal insets of a result row, and the edge that the text of the
/// list starts at. A section header and a one-line notice start at `text`,
/// so the label lines up with the title of a row with no icon. A row with an
/// icon puts its title after the icon.
enum PaletteRowInsets {
    /// From the list's edge to the selection highlight.
    static let highlight: CGFloat = 6
    /// From the highlight's edge to the row's content.
    static let content: CGFloat = 14
    /// From the list's edge to the row's content.
    static let text: CGFloat = highlight + content
}

// MARK: - Mount

/// Puts the palette over a window while it is visible, in one frame, and
/// takes it away the same way. One place owns this so every window's
/// palette appears the same way.
struct CommandPaletteMount: View {
    let isVisible: Bool

    var body: some View {
        if isVisible {
            CommandPaletteOverlay()
        }
    }
}

// MARK: - Overlay

/// A SwiftUI overlay hosting the command palette. Mounts only when visible,
/// lays a transparent click-to-dismiss scrim over the window, and positions
/// the palette ~15% from the top of the available area.
struct CommandPaletteOverlay: View {
    @Environment(AppState.self)
    private var appState
    /// The palette is a per-window overlay (#345): dismissal closes THIS
    /// window's palette, not whichever window happens to be key.
    @Environment(WindowState.self)
    private var windowState
    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    /// Matches the macOS Tahoe window corner radius so the palette reads as a
    /// native floating surface.
    private static let cornerRadius = GlassPanelMetrics.cornerRadius

    var body: some View {
        GeometryReader { geo in
            // The PANEL sits 15% down, with or without screens open: the
            // breadcrumb row floats in the space above it, outside the glass,
            // so entering a screen never moves the input or the list, and the
            // panel's own surface never grows. The row is ALWAYS laid out,
            // empty on the root: inserted with the first frame, its own
            // geometry animated in from nothing and the first pill rode that
            // slide, while later pills — inserted into a row already there —
            // only blurred in. Now every pill is a row insertion.
            let breadcrumb = PaletteBreadcrumb.height + PaletteBreadcrumb.gap
            ZStack(alignment: .top) {
                // Click-outside scrim. Transparent but hit-testable.
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        windowState.isCommandPaletteVisible = false
                    }

                VStack(alignment: .leading, spacing: PaletteBreadcrumb.gap) {
                    PaletteBreadcrumb(frames: windowState.paletteStack) { index in
                        // Back to that screen with its search empty, as
                        // Escape and Backspace leave one: text typed for one
                        // listing means nothing to another. An input screen
                        // gets its value back (`initialQuery`).
                        windowState.popPaletteFrames(above: index)
                        windowState.paletteQuery = windowState.paletteStack.last?.scope.initialQuery ?? ""
                    }
                    CommandPalettePanel()
                        .glassPanel(cornerRadius: Self.cornerRadius)
                }
                .frame(width: 500)
                .background(PaletteScreenshotAnchor(windowState: windowState))
                .padding(.top, max(0, geo.size.height * 0.15 - breadcrumb))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Keyed on the frames, not their count: a screen's chord pressed
            // over another screen swaps one frame for another, and that pill
            // must blur in too.
            .animation(reduceMotion ? nil : PaletteMotion.animation, value: windowState.paletteStack)
        }
    }
}

// MARK: - View

struct CommandPalettePanel: View {
    @Environment(AppState.self)
    private var appState
    @Environment(WindowState.self)
    private var windowState
    @Environment(ProjectStore.self)
    private var projectStore

    @State
    private var selectedIndex = 0
    /// The row that the last close left selected (`WindowState.paletteSelection`),
    /// until a refresh lists it or the screen's listing ends without it.
    /// A kept screen lists again when it opens, so the row can come late.
    @State
    private var keptSelection: String?
    /// True when `refresh` put the selection on an input screen's resting
    /// row: that is not navigation, so the list does not scroll to it (a
    /// Cancel row under many completions stays out of view).
    @State
    private var selectionIsResting = false
    @State
    private var sections: [PaletteSection] = []
    /// The text that `sections` are for (`catchUp`).
    @State
    private var listedQuery = ""
    /// The top screen's listing in flight, read off its scope on every
    /// refresh (`PaletteScope.loading`).
    @State
    private var loading: PaletteLoading?
    /// The top screen's failed listing, likewise (`PaletteScope.failure`).
    @State
    private var failure: PaletteFailure?
    /// Knows which `selectedIndex` changes came from mouse hover, so the
    /// auto-scroll-to-center (keyboard nav) can skip them.
    @State
    private var hoverTracker = HoverSelectionTracker()
    /// This open's palette-level `when:` verdicts, for the root list.
    @State
    private var availability = CustomPaletteAvailability()
    /// Each row's vertical extent in the `rowSpace` coordinate space (relative
    /// to the scroll viewport), keyed by flat index. Drives hover-to-select and
    /// edge-only keyboard scrolling.
    @State
    private var rowFrames: [Int: ClosedRange<CGFloat>] = [:]
    /// Height of the results scroll viewport, for deciding when a row is
    /// off-screen and needs scrolling into view.
    @State
    private var viewportHeight: CGFloat = 0
    @FocusState
    private var isFieldFocused: Bool
    /// Whether Option is down, for the rows' alt-action display only: what
    /// runs is decided from the Return or click event itself, so a missed
    /// key-up can never run the wrong action.
    @State
    private var optionHeld = false
    /// Modifier changes and Backspace, watched at the event level while the
    /// palette is up (`PaletteEventMonitor`).
    @State
    private var eventMonitor: PaletteEventMonitor?

    /// Coordinate space the results scroll view and row frames share.
    private let rowSpace = "paletteRows"

    /// The text of this window's palette, kept across a close
    /// (`WindowState.paletteQuery`). The panel binds to it directly.
    private var query: String {
        get { windowState.paletteQuery }
        nonmutating set { windowState.paletteQuery = newValue }
    }

    /// Sources are stateless structs, so rebuilding the engine per render is fine.
    private var engine: PaletteEngine {
        let context = PaletteContext(appState: appState, projectStore: projectStore)
        return PaletteEngine(
            sources: [ProjectSource(), TabSource(), CommandSource(unavailablePalettes: availability.unavailable)],
            context: context,
            pathSource: DirectorySource()
        )
    }

    /// The palette screen showing, nil for the root (`PaletteScope`). The
    /// instance is the top frame's, kept for as long as the frame is up.
    private var scope: (any PaletteScope)? { windowState.paletteStack.last?.scope }

    /// The screen showing when it asks for a value: its first row may be
    /// the action row, and its other rows complete the field
    /// (`InputPaletteScope`).
    private var inputScope: InputPaletteScope? { scope as? InputPaletteScope }

    /// Where the selection rests on a new list: the top row, or no row on
    /// an input screen until `refresh` finds its action row.
    private var restingIndex: Int { inputScope == nil ? 0 : -1 }

    private var flatItems: [PaletteItem] { sections.flatMap(\.items) }

    private var placeholderText: String {
        if let scope { return scope.placeholder }
        // Path mode's own test, so a remote spec (`devbox:~/api`) reads as
        // the directory it opens too.
        if PaletteQuery(raw: query).looksLikePath { return String(localized: "Open folder as new project...") }
        return String(localized: "Search projects or commands...")
    }

    var body: some View {
        // Bind the search field to the @Observable AppState via @Bindable
        // rather than a hand-rolled Binding(get:set:).
        @Bindable var appState = appState
        return VStack(spacing: 0) {
            // Search field
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                TextField(placeholderText, text: Bindable(windowState).paletteQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(.primary)
                    .focused($isFieldFocused)
                // A screen refreshing rows it already shows spins here; one
                // with no rows yet spins in the list instead (one spinner).
                if loading != nil, !sections.isEmpty {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(height: PaletteScopePill.height)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            // Results
            ScrollViewReader { proxy in
                let entries = PaletteListEntry.entries(of: sections)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        // The point that each new list scrolls to (see below).
                        Color.clear.frame(height: 0).id(Self.listTop)
                        // Lazy: only the rows in view are built. The empty
                        // query lists every command, and an eager stack built
                        // all of them on each open and on the first keystroke.
                        LazyVStack(alignment: .leading, spacing: 0) {
                            // The one notice. It is centered. It fills the
                            // results when there are no rows, and else it is
                            // above the rows.
                            if let notice {
                                PaletteNoticeView(notice: notice) { scope?.retry() }
                                    .frame(maxWidth: .infinity, minHeight: sections.isEmpty ? viewportHeight : 0)
                            }
                            ForEach(entries) { entry in
                                switch entry {
                                case let .header(section, title):
                                    Text(title)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, PaletteRowInsets.text)
                                        .padding(.top, section == 0 ? 8 : 12)
                                        .padding(.bottom, 4)
                                case let .item(item, idx):
                                    Button {
                                        selectedIndex = idx
                                        if let inputScope {
                                            runInputRow(inputScope)
                                        } else {
                                            execute(alt: NSEvent.modifierFlags.contains(.option))
                                        }
                                    } label: {
                                        CommandPaletteRow(item: item, isSelected: idx == selectedIndex, optionHeld: optionHeld)
                                    }
                                    .buttonStyle(.plain)
                                    // Publish each row's Y-extent so a single hover
                                    // region on the ScrollView can map the pointer to
                                    // a row. Per-row tracking areas (`.onHover` /
                                    // `.onContinuousHover`) lag on fast pointer motion;
                                    // one region with geometry mapping does not.
                                    .background(
                                        GeometryReader { geo in
                                            let frame = geo.frame(in: .named(rowSpace))
                                            Color.clear.preference(
                                                key: RowFramesKey.self,
                                                value: [idx: frame.minY ... frame.maxY]
                                            )
                                        }
                                    )
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: Self.listHeight - 2 * Self.listPadding)
                .coordinateSpace(name: rowSpace)
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear { viewportHeight = geo.size.height }
                            .onChange(of: geo.size.height) { _, h in viewportHeight = h }
                    }
                )
                .onPreferenceChange(RowFramesKey.self) { rowFrames = $0 }
                .onContinuousHover(coordinateSpace: .named(rowSpace)) { phase in
                    guard case let .active(point) = phase,
                          let idx = rowFrames.first(where: { $0.value.contains(point.y) })?.key,
                          // Mouse drives selection; the tracker lets the
                          // keyboard-nav auto-scroll below skip this change so
                          // the list doesn't move under the cursor.
                          hoverTracker.noteHover(over: idx, current: selectedIndex)
                    else { return }
                    selectedIndex = idx
                }
                .onChange(of: selectedIndex) { old, idx in
                    // Only follow keyboard navigation; hovering shouldn't scroll.
                    guard !hoverTracker.isHoverSelection(idx), !selectionIsResting else { return }
                    scrollSelectionIntoView(idx, from: old, proxy: proxy)
                }
                // A new screen or a new query is a new list, and it starts at
                // its top. The scroll view keeps its offset when its content
                // is replaced, so a screen entered from a scrolled root list
                // opened partway down, its first rows hidden under the input.
                .onChange(of: windowState.paletteStack) {
                    proxy.scrollTo(Self.listTop, anchor: .top)
                }
                .onChange(of: query) {
                    proxy.scrollTo(Self.listTop, anchor: .top)
                }
            }
            // The padding is outside the scroll view, so the scroll view
            // clips the rows 6 pt inside the panel. Padding inside the
            // content shows only at the end of the list.
            .padding(.vertical, Self.listPadding)
        }
        .onAppear {
            // The text, the screens and the row are what the last close
            // left (`WindowState.keepPaletteForNextOpen`).
            selectedIndex = restingIndex
            keptSelection = windowState.paletteSelection
            if let nsWindow = appState.nsWindow(for: windowState) {
                FocusRestoration.keepKeysForPalette(of: windowState, in: nsWindow)
            }
            optionHeld = NSEvent.modifierFlags.contains(.option)
            eventMonitor = PaletteEventMonitor(
                onFlags: { optionHeld = $0.contains(.option) },
                onBackspace: { event in
                    // Backspace with nothing left to delete steps out of a
                    // screen — on a fresh press only: a Backspace held down
                    // to clear the input stops at the empty field instead of
                    // running on out of the screen. Only for this palette's
                    // own window: the monitor sees every key in the app, and
                    // a Delete typed into the quick terminal or another
                    // window's palette is theirs.
                    guard event.window === appState.nsWindow(for: windowState),
                          windowState.paletteScope != nil, query.isEmpty, !event.isARepeat
                    else { return false }
                    leaveScope()
                    return true
                }
            )
            appState.customPalettes.reloadIfChanged()
            activateScope()
            checkPaletteAvailability()
            refresh()
            // Defer focus to the next runloop so the TextField has been created.
            DispatchQueue.main.async {
                isFieldFocused = true
                // Select the preserved text so a fresh keystroke replaces it
                // while arrows/edits still work — Spotlight/Raycast behavior.
                selectFieldText(once: query)
            }
        }
        // The row that a close keeps (`WindowState.paletteSelection`).
        .onChange(of: selectedIndex) { keepSelection() }
        .onChange(of: query) { listQuery() }
        .onChange(of: windowState.paletteStack) {
            keptSelection = nil
            selectedIndex = restingIndex
            activateScope()
            checkPaletteAvailability()
            refresh()
            // An input screen starts on its value, selected, so that a
            // keystroke replaces it — the first time only: text the user
            // typed, back after a pop, is never selected for a keystroke to
            // wipe.
            if let inputScope, inputScope.isFirstShow {
                inputScope.isFirstShow = false
                selectFieldText(once: query)
            }
        }
        .onChange(of: availability.unavailable) {
            refresh()
        }
        .onKeyPress(keys: [.upArrow], phases: [.down, .repeat]) { _ in
            moveSelection(-1)
            return .handled
        }
        .onKeyPress(keys: [.downArrow], phases: [.down, .repeat]) { _ in
            moveSelection(1)
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "p"), phases: [.down, .repeat]) { press in
            guard press.chordModifiers == .control else { return .ignored }
            moveSelection(-1)
            return .handled
        }
        .onKeyPress(characters: .init(charactersIn: "n"), phases: [.down, .repeat]) { press in
            guard press.chordModifiers == .control else { return .ignored }
            moveSelection(1)
            return .handled
        }
        .onDisappear {
            eventMonitor = nil
            optionHeld = false
            availability.reset()
        }
        // Return runs the selected row — with ⌥, its alt action. Read off
        // the press rather than `optionHeld`, which is display state. On an
        // input screen it runs the action row or takes a completion, and
        // with no row selected it does nothing.
        .onKeyPress(keys: [.return]) { press in
            catchUp()
            if let inputScope {
                runInputRow(inputScope)
            } else {
                execute(alt: press.modifiers.contains(.option))
            }
            return .handled
        }
        .onKeyPress(.tab) {
            catchUp()
            return completeQuery()
        }
        // ⌘R runs a screen's listing again. It is also Rename Tab's
        // default chord: `PaletteResponder` lets it through to here only
        // while the screen shows Retry, or when no binding uses ⌘R. On the
        // root it stays ignored.
        .onKeyPress(characters: .init(charactersIn: "r")) { press in
            guard press.chordModifiers == .command, let scope else { return .ignored }
            scope.retry()
            return .handled
        }
        .onKeyPress(.escape) {
            if windowState.paletteScope != nil {
                leaveScope()
            } else {
                windowState.isCommandPaletteVisible = false
            }
            return .handled
        }
    }

    /// The custom palettes' own `when:` checks, once the root list shows —
    /// on open, or on stepping back to it from a screen a chord opened.
    private func checkPaletteAvailability() {
        guard scope == nil else { return }
        let store = appState.customPalettes
        let shown = store.entries.compactMap(\.palette)
        availability.check(shown, context: PaletteContext(appState: appState, projectStore: projectStore))
    }

    /// Tell the top screen it is showing (`PaletteScope.activate`); its
    /// redraws come back through `refresh`. Idempotent on the scope's side,
    /// so a frame that returns to the top after a pop is simply told again.
    private func activateScope() {
        guard windowState.isCommandPaletteVisible, let scope else { return }
        let context = PaletteContext(appState: appState, projectStore: projectStore)
        scope.activate(context: context) { refresh() }
    }

    /// List the rows of a new query, from its resting row.
    private func listQuery() {
        keptSelection = nil
        selectedIndex = restingIndex
        refresh()
    }

    /// A key can come before the redraw for the key before it: keys that
    /// were held after a split are sent back to back (`NewPaneKeys`). Return
    /// and Tab take the rows of the field's text, never older ones.
    private func catchUp() {
        if query != listedQuery { listQuery() }
    }

    private func refresh() {
        listedQuery = query
        // An input action ran after its check (a host said yes): close.
        if inputScope?.takeCloseRequest() == true {
            windowState.endPaletteTask()
            windowState.isCommandPaletteVisible = false
            return
        }
        let selectedID = flatItems.indices.contains(selectedIndex) ? flatItems[selectedIndex].id : nil
        if let scope {
            let context = PaletteContext(appState: appState, projectStore: projectStore)
            sections = scope.sections(for: PaletteQuery(raw: query), context: context)
            loading = scope.loading
            failure = scope.failure
        } else {
            sections = engine.search(query)
            loading = nil
            failure = nil
        }
        // Never rest the selection on a muted row (e.g. when it's the top
        // match after a query change), nor past the end of a list that just
        // got shorter (a screen's redraw, a hover resolved against the old
        // rows) — Return would have nothing to run. An input screen's
        // selection stays on the row it was on, by its id, so a redraw never
        // moves it to another row that Return would then take. Else it
        // rests on the action row, the first row, or on no row when the
        // text has none.
        if let inputScope {
            if let selectedID, let index = flatItems.firstIndex(where: { $0.id == selectedID }) {
                selectedIndex = index
            } else {
                selectionIsResting = true
                selectedIndex = inputScope.restingItemID.flatMap { id in flatItems.firstIndex { $0.id == id } } ?? -1
            }
        } else if let kept = keptSelection, let index = flatItems.firstIndex(where: { $0.id == kept && $0.isEnabled }) {
            keptSelection = nil
            selectedIndex = index
            return
        } else if !flatItems.indices.contains(selectedIndex) || !flatItems[selectedIndex].isEnabled,
                  let firstEnabled = flatItems.indices.first(where: { flatItems[$0].isEnabled })
        {
            selectedIndex = firstEnabled
        }
        // A kept row that the finished listing does not have is gone.
        if keptSelection != nil, loading == nil { keptSelection = nil }
        keepSelection()
    }

    /// Record the selected row for the next open
    /// (`WindowState.paletteSelection`). The rows change with each
    /// refresh, so a refresh records it again too. Not while a kept row
    /// waits for its listing, and not after the palette closed: a run
    /// cleared the record (`WindowState.endPaletteTask`).
    private func keepSelection() {
        guard windowState.isCommandPaletteVisible, keptSelection == nil else { return }
        windowState.paletteSelection = flatItems.indices.contains(selectedIndex) ? flatItems[selectedIndex].id : nil
    }

    /// Step the keyboard selection by `delta`, skipping disabled rows so
    /// Enter can never land on one. When only disabled rows remain in that
    /// direction, the selection stays put.
    private func moveSelection(_ delta: Int) {
        selectionIsResting = false
        keptSelection = nil
        var idx = min(selectedIndex, flatItems.count) + delta
        while idx >= 0, idx < flatItems.count, !flatItems[idx].isEnabled {
            idx += delta
        }
        if idx >= 0, idx < flatItems.count {
            selectedIndex = idx
        }
    }

    /// Select `text` in the palette field, so that a keystroke replaces it.
    /// The palette uses it for a kept query when it opens, and for the value
    /// of an input screen when the screen opens.
    ///
    /// The select uses the first responder of the palette's window. SwiftUI's
    /// `TextField` has a field editor of its own. The window's shared field
    /// editor (`fieldEditor(_:for:)`) is not that editor, so a select there
    /// does nothing (measured in `CommandPaletteTests`). A field that takes
    /// focus selects its text itself. A screen that opens from a palette row
    /// changes the text of a field that already has focus, so that field
    /// needs this select.
    ///
    /// The field holds the new text 10 ms later in the tests. The select
    /// tries again every 10 ms, 5 times at most. It does nothing when the
    /// user changed the query.
    private func selectFieldText(once text: String, attempts: Int = 5) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(10)) {
            guard !text.isEmpty, query == text else { return }
            let editor = appState.nsWindow(for: windowState)?.firstResponder as? NSTextView
            if let editor, editor.isFieldEditor, editor.string == text {
                editor.selectAll(nil)
            } else if attempts > 1 {
                selectFieldText(once: text, attempts: attempts - 1)
            }
        }
    }

    /// Tab autocompletes the input with the top result. Commands and projects
    /// complete to their title. In path mode, Tab completes to the first
    /// directory row that changes the input (`DirectorySource.tabCompletion`),
    /// so a second Tab descends into the directory. Does nothing when the
    /// query is empty or the completion wouldn't change the input — letting
    /// the keypress fall through (`.ignored`) to default focus traversal in
    /// that case.
    private func completeQuery() -> KeyPress.Result {
        // An input screen's completion and choice rows
        // (`InputPaletteScope.tabText`).
        if let inputScope {
            let selected = flatItems.indices.contains(selectedIndex) ? flatItems[selectedIndex] : nil
            // With no new value, Tab still stays in the field: it has
            // nowhere to go, and the focus must not leave the field.
            guard let completion = inputScope.tabText(selected: selected, rows: flatItems) else { return .handled }
            query = completion
            return .handled
        }
        // Any other scope's rows aren't completions of what is typed (its
        // add rows quote the query back), so Tab keeps its focus meaning
        // there.
        guard scope == nil, !flatItems.isEmpty else { return .ignored }
        let top = flatItems[0]
        let completion: String? = if DirectorySource.path(of: top) != nil {
            DirectorySource.tabCompletion(query: query, items: flatItems)
        } else {
            top.title
        }
        guard let completion, completion != query else { return .ignored }
        query = completion
        return .handled
    }

    /// The most height of the results under the field, with `listPadding`
    /// above and below the scroll view. The scroll view takes all the height
    /// that it gets, so the list has this height on every screen and in every
    /// state. The panel therefore does not grow or shrink while the user
    /// types. Do not size the list to its rows: an input screen with one row
    /// has the height of the root palette. Only a window that is too short
    /// makes the list shorter.
    static let listHeight: CGFloat = 340

    /// The id of the zero-height view at the top of the results.
    private static let listTop = "list-top"
    /// The gap above and below the scroll view. It is the rows' side inset.
    /// The scroll view clips the rows at this gap at each scroll position.
    private static let listPadding = PaletteRowInsets.highlight

    private var notice: PaletteNotice? {
        PaletteNotice.resolve(
            failure: failure,
            loading: loading,
            hasRows: !sections.isEmpty,
            isInput: inputScope != nil,
            queryIsEmpty: PaletteQuery(raw: query).isEmpty
        )
    }

    /// Leading/trailing breathing room kept between the selected row and the
    /// viewport edge when keyboard navigation scrolls it into view.
    private static let scrollPadding: CGFloat = 8

    /// Scroll just enough to reveal `idx` when it sits within `scrollPadding` of
    /// an edge, anchoring it that far in from whichever edge it ran toward. A
    /// row already comfortably inside the viewport is left untouched, so keyboard
    /// navigation nudges the list instead of re-centering on every move. A row
    /// with no measured frame yet (the lazy stack has not built it) is off
    /// screen, on the side the selection moved toward from `old`.
    private func scrollSelectionIntoView(_ idx: Int, from old: Int, proxy: ScrollViewProxy) {
        guard flatItems.indices.contains(idx) else { return }
        guard viewportHeight > 0 else {
            proxy.scrollTo(PaletteListEntry.ID.item(flatItems[idx].id))
            return
        }
        let pad = Self.scrollPadding
        let towardTop: Bool
        if let range = rowFrames[idx] {
            if range.lowerBound < pad {
                towardTop = true
            } else if range.upperBound > viewportHeight - pad {
                towardTop = false
            } else {
                // Already comfortably visible — leave it alone.
                return
            }
        } else {
            towardTop = idx < old
        }
        // `scrollTo` aligns the row's anchor fraction to the same fraction of the
        // viewport, so anchoring `pad` in from an edge leaves that gap.
        let anchor = UnitPoint(x: 0, y: towardTop ? pad / viewportHeight : 1 - pad / viewportHeight)
        proxy.scrollTo(PaletteListEntry.ID.item(flatItems[idx].id), anchor: anchor)
    }

    /// Return or a click on an input screen: the action row and a choice
    /// run their action, a completion row goes into the field, and no row
    /// does nothing. The palette closes when the action ran, and stays with the
    /// reason when it refused.
    private func runInputRow(_ inputScope: InputPaletteScope) {
        let item = flatItems.indices.contains(selectedIndex) ? flatItems[selectedIndex] : nil
        switch inputScope.press(item) {
        case .nothing:
            break
        case let .fill(text):
            query = text
        case .refused,
             .checking:
            refresh()
        case .cancelled:
            leaveScope()
        case let .opens(next):
            enterScope(next)
        case .closed:
            windowState.endPaletteTask()
            windowState.isCommandPaletteVisible = false
        }
    }

    /// Run the selected row: its alt action when `alt` and it has one, else
    /// its primary action — or enter the screen it opens.
    private func execute(alt: Bool = false) {
        guard selectedIndex >= 0, selectedIndex < flatItems.count else { return }
        let item = flatItems[selectedIndex]
        // A muted row explains why it can't run; Enter on it is a no-op that
        // keeps the palette open (selection normally can't land here — this
        // guards the mouse-hover path).
        guard item.isEnabled else { return }
        if let altAction = item.alt, alt {
            windowState.endPaletteTask()
            windowState.isCommandPaletteVisible = false
            altAction.action()
            return
        }
        if let next = item.opensScope {
            enterScope(next)
            return
        }
        // A run finishes the task, so the next open starts on the root,
        // empty. Only a close with no run keeps the screen and its text.
        windowState.endPaletteTask()
        windowState.isCommandPaletteVisible = false
        item.action()
    }
}

/// Local monitors for what SwiftUI's `onKeyPress` cannot see while the
/// palette is up: a bare modifier press (for the ⌥ display), and Backspace
/// with its repeat flag — the field editor takes Backspace before the key
/// press reaches the hierarchy, and `onKeyPress`'s `phases:` filter does
/// not see it at all. Removed when the palette goes.
private final class PaletteEventMonitor {
    /// Installed and removed on the main thread; `deinit` is nonisolated
    /// under Swift 6, hence the unchecked storage.
    nonisolated(unsafe) private var tokens: [Any] = []

    /// `onBackspace` is handed the press and returns whether it consumed
    /// the key.
    @MainActor
    init(onFlags: @escaping @MainActor (NSEvent.ModifierFlags) -> Void, onBackspace: @escaping @MainActor (NSEvent) -> Bool) {
        if let flags = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { event in
            MainActor.assumeIsolated { onFlags(event.modifierFlags.intersection(.deviceIndependentFlagsMask)) }
            return event
        }) {
            tokens.append(flags)
        }
        if let keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { event in
            guard event.keyCode == 51, event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return event }
            return MainActor.assumeIsolated { onBackspace(event) } ? nil : event
        }) {
            tokens.append(keys)
        }
    }

    deinit {
        for token in tokens {
            NSEvent.removeMonitor(token)
        }
    }
}

private extension CommandPalettePanel {
    /// Show `next` over the screen showing, starting from an empty query.
    /// The text isn't kept: it was the search that found the way in.
    /// An input screen starts from its value instead (`initialQuery`).
    func enterScope(_ next: PaletteScopeID) {
        let frame = PaletteFrame(next)
        query = frame.scope.initialQuery
        windowState.pushPaletteFrame(frame)
    }

    /// Back one screen, starting its search empty — or, on an input
    /// screen, from the text its field had.
    func leaveScope() {
        windowState.popPaletteFrame()
        query = scope?.initialQuery ?? ""
    }
}

// MARK: - Breadcrumb

/// The screens open, as a row of pills floating above the panel, root
/// first: Finder's path bar in miniature, outside the glass rather than in
/// it — a nested palette needs several pills, the input's width is the
/// search's, and the panel's surface stays the panel's. The row is always
/// laid out, empty on the root, so each pill — the first included — is an
/// insertion into a row that is already there and blurs in where it lands.
/// The current screen's pill is drawn in full. Its ancestors are muted, and
/// a click on one pops the stack back to it. When the whole row does not fit
/// the panel, each ancestor with an icon shows its icon alone, in a circle
/// (Ethan, 0931).
/// The current pill then takes the width first, and a title that is still
/// too long truncates in the middle. An ancestor with no icon has nothing to
/// collapse to, so it shrinks into the width that is left. The row never
/// outgrows the panel (`PaletteBreadcrumbLayout`).
struct PaletteBreadcrumb: View {
    /// The row's height — what the overlay lifts the panel's anchor by,
    /// with `gap`, so it must be exact.
    static let height: CGFloat = PaletteScopePill.height
    /// Between the pills and the panel's top edge.
    static let gap: CGFloat = 8

    let frames: [PaletteFrame]
    let popTo: (Int) -> Void

    var body: some View {
        pills
            .frame(height: Self.height, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var pills: some View {
        if #available(macOS 26.0, *), WindowAppearance.glassSupported {
            GlassEffectContainer { row }
        } else {
            row
        }
    }

    private var row: some View {
        PaletteBreadcrumbLayout(spacing: 6) {
            ForEach(Array(frames.enumerated()), id: \.element.id) { index, frame in
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .shadow(color: .black.opacity(0.5), radius: 2)
                        .layoutValue(key: PaletteBreadcrumbLayout.Role.self, value: .fixed)
                        .transition(PaletteMotion.transition)
                }
                let isCurrent = index == frames.count - 1
                Button {
                    popTo(index)
                } label: {
                    PaletteScopePill(pill: frame.pill, isCurrent: isCurrent)
                }
                .buttonStyle(.plain)
                .disabled(isCurrent)
                .layoutValue(
                    key: PaletteBreadcrumbLayout.Role.self,
                    value: isCurrent ? .current : frame.pill.icon == nil ? .shrinking : .collapsing
                )
                // A frame pushed or popped comes and goes as the panel does.
                .transition(PaletteMotion.transition)
            }
        }
    }
}

/// The breadcrumb's row, left to right. When every view fits at its ideal
/// width, each gets that width. When not, an ancestor with an icon gets the
/// width of its smallest form, which is its icon alone in a circle
/// (`PaletteScopePill`).
/// The current pill gets its ideal width, or what is left. The ancestors
/// with no icon then get what is left, from the left. A pill reads the
/// width that it is offered, so the row needs no state.
struct PaletteBreadcrumbLayout: Layout {
    /// What a view of the row does when the row does not fit.
    enum Role: LayoutValueKey {
        static let defaultValue = Role.fixed
        /// Keeps its ideal width: a chevron.
        case fixed
        /// Takes its smallest form: an ancestor with an icon.
        case collapsing
        /// Gets what is left after the current pill, truncated in the
        /// middle: an ancestor with no icon.
        case shrinking
        /// Takes the width first, down to its smallest form.
        case current
    }

    /// One view's widths: at its ideal size and at its smallest form.
    struct Item: Equatable {
        let role: Role
        let ideal: CGFloat
        let smallest: CGFloat
    }

    let spacing: CGFloat

    /// What `placeSubviews` adds to each width that it offers.
    static let slack: CGFloat = 0.5

    /// The width of each item in a row of `width`.
    static func widths(of items: [Item], in width: CGFloat, spacing: CGFloat) -> [CGFloat] {
        let gaps = spacing * CGFloat(max(items.count - 1, 0))
        let ideal = items.reduce(0) { $0 + $1.ideal } + gaps
        guard ideal > width else { return items.map(\.ideal) }
        var widths = items.map { item -> CGFloat in
            switch item.role {
            case .fixed: item.ideal
            case .collapsing,
                 .shrinking,
                 .current: item.smallest
            }
        }
        // The current pill first, then the shrinking ancestors from the left.
        // Each takes what it needs from what is left, so a second pass with
        // the width that the first gave gives the same widths.
        var left = width - gaps - widths.reduce(0, +)
        let order = items.indices.filter { items[$0].role == .current }
            + items.indices.filter { items[$0].role == .shrinking }
        for index in order where left > 0 {
            let more = min(items[index].ideal - widths[index], left)
            widths[index] += more
            left -= more
        }
        return widths
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let widths = widths(subviews: subviews, width: proposal.width)
        let height = subviews.indices
            .map { subviews[$0].sizeThatFits(ProposedViewSize(width: widths[$0], height: proposal.height)).height }
            .max() ?? 0
        let gaps = spacing * CGFloat(max(subviews.count - 1, 0))
        return CGSize(width: widths.reduce(0, +) + gaps, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let widths = widths(subviews: subviews, width: bounds.width)
        var x = bounds.minX
        for index in subviews.indices {
            subviews[index].place(
                at: CGPoint(x: x, y: bounds.midY),
                anchor: .leading,
                // A little more than the width, so that a rounding error
                // never makes a pill at its ideal width take its icon alone.
                proposal: ProposedViewSize(width: widths[index] + Self.slack, height: bounds.height)
            )
            x += widths[index] + spacing
        }
    }

    private func widths(subviews: Subviews, width: CGFloat?) -> [CGFloat] {
        let items = subviews.map { subview in
            Item(
                role: subview[Role.self],
                ideal: subview.sizeThatFits(.unspecified).width,
                smallest: subview.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width
            )
        }
        return Self.widths(of: items, in: width ?? .infinity, spacing: spacing)
    }
}

/// One frame's pill: liquid glass on macOS 26 where the window draws glass,
/// the panel's material otherwise — it floats over the terminal, so the
/// theme's translucent surface alone would vanish into it — with the
/// panel's hairline and a shadow of its own.
private struct PaletteScopePill: View {
    /// The pill's height, and the palette input row's.
    static let height: CGFloat = 22
    /// The side of the icon.
    static let iconSide: CGFloat = 14
    /// The padding at each end of a pill that shows its title.
    static let titleInset: CGFloat = 9

    let pill: PalettePill
    let isCurrent: Bool

    var body: some View {
        Group {
            if let icon = pill.icon {
                // The width that the row offers picks the form: the icon
                // and the title, else, for an ancestor, the icon alone
                // (`PaletteBreadcrumbLayout`). The current pill has one form,
                // which truncates. The icon alone is a circle, as a pane pill
                // at rest is (Ethan, 0931), and it keeps the title as its
                // accessibility label.
                ViewThatFits(in: .horizontal) {
                    label(icon: icon)
                        .padding(.horizontal, Self.titleInset)
                    if !isCurrent {
                        label(icon: icon)
                            .labelStyle(.iconOnly)
                            .frame(width: Self.height)
                    }
                }
            } else {
                Text(pill.title)
                    .padding(.horizontal, Self.titleInset)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(isCurrent ? .primary : .secondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(height: Self.height)
        .modifier(PillBackground())
        .appKitHelp(verbatim: isCurrent ? "" : pill.title)
    }

    private func label(icon: PaletteIcon) -> some View {
        Label {
            Text(pill.title)
        } icon: {
            PaletteIconImage(icon: icon, side: Self.iconSide)
        }
    }

    private struct PillBackground: ViewModifier {
        func body(content: Content) -> some View {
            if #available(macOS 26.0, *), WindowAppearance.glassSupported {
                content
                    .glassEffect(.regular, in: .capsule)
                    .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 3)
            } else {
                content
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 8, x: 0, y: 3)
            }
        }
    }
}

// MARK: - Notice

/// The one message of the results, never a row: it is never selected and
/// Enter never lands on it.
enum PaletteNotice: Equatable {
    /// A first listing in flight: a spinner and what it waits on.
    case loading(PaletteLoading)
    /// A search with no match.
    case noMatches
    /// A listing that failed (with Retry), or a value that an input screen
    /// refused (Retry only when the refusal can change, as no connection;
    /// else the user changes the text).
    case failure(PaletteFailure)

    /// The notice of the results, nil for none. A failure wins. Then a
    /// first listing in flight (with rows up, the field's spinner shows
    /// it). Then a search with no match. An input screen's field is a
    /// value, not a search, so no completion is not "no matches".
    static func resolve(
        failure: PaletteFailure?,
        loading: PaletteLoading?,
        hasRows: Bool,
        isInput: Bool,
        queryIsEmpty: Bool
    ) -> PaletteNotice? {
        if let failure { return .failure(failure) }
        if !hasRows, let loading { return .loading(loading) }
        if !hasRows, !isInput, !queryIsEmpty { return .noMatches }
        return nil
    }
}

/// Every notice of the palette draws here, centered, in one style: a
/// failure has the failure color's warning glyph over what failed, then
/// why, then Retry when the listing can run again.
struct PaletteNoticeView: View {
    let notice: PaletteNotice
    let retry: () -> Void

    var body: some View {
        content
            .multilineTextAlignment(.center)
            .padding(.horizontal, 40)
            .padding(.vertical, 20)
    }

    /// The text of a loading notice. The Files screen's message names its
    /// project with a dim separator between the names (`ProjectPathText`).
    private func loadingText(_ loading: PaletteLoading) -> Text {
        guard let names = loading.indexedProject else { return Text(loading.message) }
        return Text("Indexing \(ProjectPathText.text(names))…")
    }

    @ViewBuilder
    private var content: some View {
        switch notice {
        case let .loading(loading):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                loadingText(loading)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        case .noMatches:
            Text("No matches.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        case let .failure(failure):
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 22))
                    .foregroundStyle(.red)
                Text(failure.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                if let detail = failure.detail {
                    Text(detail)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
                if failure.retryable {
                    Button("Retry", action: retry)
                        .controlSize(.small)
                        .padding(.top, 4)
                }
            }
        }
    }
}

// MARK: - List

/// One view of the results: the header of a section, or a row with its index
/// among all the rows. The list is one flat `ForEach` over these. Never nest a
/// `ForEach` for each section, and never add an `.id` to a row: a search moves
/// an item to another section, and `LazyVStack` then showed the row of the old
/// section, which gets no updates. That row had no highlight, no matched
/// letters and an old index (`CommandPaletteTests`).
enum PaletteListEntry: Identifiable {
    case header(section: Int, title: String)
    case item(PaletteItem, index: Int)

    /// Also the id that `scrollTo` finds a row by. A row's id is its item's
    /// id, never its index.
    enum ID: Hashable {
        case header(Int)
        case item(String)
    }

    var id: ID {
        switch self {
        case let .header(section, _): .header(section)
        case let .item(item, _): .item(item.id)
        }
    }

    static func entries(of sections: [PaletteSection]) -> [PaletteListEntry] {
        var entries: [PaletteListEntry] = []
        var index = 0
        for (section, content) in sections.enumerated() {
            if let title = content.header { entries.append(.header(section: section, title: title)) }
            for item in content.items {
                entries.append(.item(item, index: index))
                index += 1
            }
        }
        return entries
    }
}

// MARK: - Hover geometry

/// Collects each result row's vertical extent (keyed by flat index) so a single
/// hover region can map the pointer to a row, avoiding per-row tracking areas
/// that lag on fast pointer motion.
private struct RowFramesKey: PreferenceKey {
    static let defaultValue: [Int: ClosedRange<CGFloat>] = [:]
    static func reduce(value: inout [Int: ClosedRange<CGFloat>], nextValue: () -> [Int: ClosedRange<CGFloat>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

// MARK: - Row

struct CommandPaletteRow: View {
    let item: PaletteItem
    let isSelected: Bool
    /// Option is down: a row with an alt action shows that action's title
    /// in place of its subtitle and drops its keybind caps — the chord is
    /// implied by the key being held.
    let optionHeld: Bool

    private var showsAlt: Bool { optionHeld && item.alt != nil }

    var body: some View {
        HStack(spacing: 8) {
            if let icon = item.icon {
                PaletteIconImage(icon: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(item.isEnabled ? .secondary : .tertiary)
                    .frame(width: 18)
            }
            VStack(alignment: .leading, spacing: 2) {
                titleText
                    .font(.system(size: 13))
                    .foregroundStyle(item.isEnabled ? .primary : .tertiary)
                if let subtitle = subtitleText {
                    subtitle
                        .font(.system(size: 11))
                        .foregroundStyle(item.isEnabled ? .secondary : .tertiary)
                        .lineLimit(1)
                        .truncationMode(item.subtitleIsPath && !showsAlt ? .middle : .tail)
                }
            }
            // At least a key-cap tall, so a row with a keybind and one
            // without measure the same (the caps outgrow a single title line).
            .frame(minHeight: KeyCap.height)
            .layoutPriority(1)
            Spacer()
            if let detail = item.detail {
                // Laid out before the title, so a long title wraps or is
                // cut and the detail keeps its width (ui-review 0862).
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(item.isEnabled ? .secondary : .tertiary)
                    .lineLimit(1)
                    .layoutPriority(2)
            }
            if let state = item.state {
                PaletteRowStateDot(state: state)
                    .opacity(item.isEnabled ? 1 : 0.4)
            }
            if !showsAlt {
                keybindView
            }
            if let warning = item.warning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.red)
                    .appKitHelp(verbatim: warning)
            }
            // A way into a screen, not a thing to do.
            if item.opensScope != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, PaletteRowInsets.content)
        .padding(.vertical, 8)
        .background(isSelected ? Color.primary.opacity(0.12) : .clear)
        // Radius is concentric with the palette container (16) minus the 6pt
        // inset below, so the highlight's curve aligns with the palette's edge.
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .padding(.horizontal, PaletteRowInsets.highlight)
    }

    /// The title with the characters the query matched in semibold — what
    /// `Search` lined up, so the user sees why a row ranked where it did. A
    /// project path has a dim separator between its names (`ProjectPathText`).
    private var titleText: Text {
        let matched = Set(item.highlights)
        let font = Font.system(size: 13, weight: .semibold)
        if let names = item.titlePath {
            return ProjectPathText.text(names, matched: matched, matchedFont: font)
        }
        return Text(ProjectPathText.highlighted(item.title, matched: matched, font: font))
    }

    /// The subtitle, or the ⌥ action's title while Option is down. A
    /// project path has a dim separator between its names.
    private var subtitleText: Text? {
        if showsAlt, let title = item.alt?.title { return Text(title) }
        if let names = item.subtitlePath { return ProjectPathText.text(names) }
        return item.subtitle.map { Text($0) }
    }

    @ViewBuilder
    private var keybindView: some View {
        if let symbols = item.keybindSymbols {
            HStack(spacing: 4) {
                ForEach(Array(symbols.enumerated()), id: \.offset) { _, sym in
                    KeyCap(symbol: sym)
                }
            }
        } else if let keybind = item.keybind {
            // Defensive fallback: an item with a joined keybind but no split
            // symbols (command items always supply symbols).
            Text(keybind)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.tertiary)
        }
    }
}

/// The dot of a row's state (`PaletteRowState`), in the system's green,
/// yellow and red. It is app chrome, so it never takes the colors of the
/// terminal theme (Ethan, ui-review 0862). A widget row draws the same view.
struct PaletteRowStateDot: View {
    let state: PaletteRowState

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 7, height: 7)
            .accessibilityLabel(label)
    }

    private var color: Color {
        switch state {
        case .ok: Color(nsColor: .systemGreen)
        case .warning: Color(nsColor: .systemYellow)
        case .error: Color(nsColor: .systemRed)
        }
    }

    private var label: String {
        switch state {
        case .ok: String(
                localized: "palette.rowState.ok",
                defaultValue: "OK",
                comment: "VoiceOver: the green dot of an extension row whose state is ok"
            )
        case .warning: String(localized: "Warning", comment: "VoiceOver: the yellow dot of an extension row whose state is warning")
        case .error: String(localized: "Error", comment: "VoiceOver: the red dot of an extension row whose state is error")
        }
    }
}

/// A single rounded key-cap, e.g. `⌘` or `Tab`, rendered Raycast-style.
private struct KeyCap: View {
    /// Every cap's height, and the floor of every row's text column.
    static let height: CGFloat = 18

    let symbol: String

    var body: some View {
        Text(symbol)
            .font(.system(size: 11, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .frame(minWidth: 16)
            .frame(height: Self.height)
            .padding(.horizontal, 4)
            .background(.quaternary, in: .rect(cornerRadius: 5))
    }
}

private extension KeyPress {
    /// The modifiers that make a chord: Caps Lock and the numeric-pad flag
    /// ride along on a key press without being part of one, so comparing
    /// the raw set with `==` fails while Caps Lock is on.
    var chordModifiers: EventModifiers {
        modifiers.subtracting([.capsLock, .numericPad])
    }
}
