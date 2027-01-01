import AppKit
import os
import SwiftUI
import UniformTypeIdentifiers

private let logger = Logger(subsystem: appBundleID, category: "SidebarOutline")

/// The sidebar's rows in our own `NSOutlineView` (design 016). It took the
/// place of SwiftUI's `List` in step 5.
///
/// We own the data source, so no row changes unless this view tells the
/// outline view. A change of the model goes to the outline view as a diff
/// (`SidebarOutlineDiff`): inserts, removes and moves. When the diff is not
/// safe, the outline view reloads. Each row is a SwiftUI view in an
/// `NSHostingView` cell (`SidebarHostingCell`). The column, the toolbar, the
/// pin strip and the footer stay SwiftUI's, so the window chrome and the
/// glass do not change.
struct SidebarOutline: NSViewRepresentable {
    let roots: [SidebarOutlineNode]
    let selection: Set<SidebarItem>
    /// The open projects of this window (`WindowState.expandedRows`).
    let expanded: Set<UUID>
    /// The space at the top and the bottom that the toolbar, the pin strip
    /// and the footer take. The rows scroll under them.
    let insets: EdgeInsets
    /// The content of one row.
    let row: (SidebarItem) -> AnyView
    /// True when a press at `point` (in the cell's bounds `rect`) goes to
    /// the row's SwiftUI content and not to the outline view.
    let passesMouse: (SidebarItem, NSPoint, NSRect) -> Bool
    let onSelect: (Set<SidebarItem>) -> Void
    let onExpand: (UUID, Bool) -> Void
    /// The words of a row, for type-select and for VoiceOver.
    let title: (SidebarItem) -> String
    /// The items of the context menu for the rows that it acts on
    /// (`SidebarOutlineMenu.targets`). No rows: the menu of the empty space.
    let menu: (Set<SidebarItem>) -> [NSMenuItem]
    /// A double-click on a row: its rename.
    let onRename: (SidebarItem) -> Void
    /// The row that a rename waits for. The outline view scrolls to it: a
    /// row out of view has no cell, so it cannot open its field.
    var renameRequest: SidebarRenameTarget?
    /// The row whose rename field is open.
    var renameTarget: SidebarRenameTarget?
    /// The row at the top of the visible rows (`presentation.scrollPosition`).
    /// The outline view writes it when the user scrolls, and scrolls to it
    /// when it changes from another place.
    let scrollPosition: SidebarItem?
    let onScroll: (SidebarItem) -> Void
    /// The drags of the rows and the drops on them (design 016, step 3).
    /// Nil: the rows do not drag and take no drop.
    var drag: SidebarOutlineDrag?

    /// The identifier of the outline view's scroll view, so that the
    /// footer's accessory finds it (`SidebarFooterAccessory`).
    static let scrollViewID = NSUserInterfaceItemIdentifier("SidebarOutline.scroll")

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.makeScrollView()
    }

    func updateNSView(_: NSScrollView, context: Context) {
        context.coordinator.update(self)
    }

    /// The rows scroll, so they take the size that SwiftUI gives them. With
    /// no size from here, SwiftUI takes it from the constraints of the scroll
    /// view. In a window that is too low for the rows, that size changed in
    /// each layout pass, and AppKit stopped the app (issue 1558).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView _: NSScrollView, context _: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    /// The outline view's item for one row. `NSOutlineView` keeps items by
    /// identity, so each row keeps one object while it is in the tree.
    final class Entry: NSObject {
        let item: SidebarItem

        init(_ item: SidebarItem) {
            self.item = item
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        let outline = SidebarOutlineView()
        private let scroll = SidebarOutlineScrollView()
        private var config: SidebarOutline?
        private var roots: [SidebarOutlineNode] = []
        private var children: [SidebarItem: [SidebarItem]] = [:]
        private var entries: [SidebarItem: Entry] = [:]
        /// How far above the first row the scroller starts. The `List`'s
        /// scroller starts 4.5 pt above its first row (measured, ui-review
        /// 0793); a scroller at the content inset started that much lower.
        private static let scrollerRaise: CGFloat = 4.5

        /// True while this view changes the outline view's rows, selection
        /// or expansion. The outline view's callbacks then do not write the
        /// model back: no feedback loop.
        private var isSyncing = false
        /// True from the start of a close of a project to the next turn of
        /// the run loop. AppKit then takes the selection off the rows that
        /// the project hides, in the close or just after it.
        private var isCollapsing = false
        /// The top row that this view last reported or scrolled to. A
        /// `scrollPosition` that differs from it came from another place.
        private var shownTop: SidebarItem?
        /// True when a restore waits for the scroll view to have a height.
        private var restorePending = false
        /// True from the start of a drag of a row to its end, and while a
        /// drag from another place is over the rows. The rows of the model
        /// then wait (`update`, design 016 §1). When the user holds a drag on
        /// a closed project, AppKit opens it (spring loading).
        private(set) var dragActive = false
        private var dropActive = false
        /// The drop that the outline view shows: the gap, or the drop on a
        /// row. Nil when no drag is over the rows or the drag has no drop.
        private(set) var shownDrop: SidebarDrop?
        /// The project whose row shows the drop pill.
        var pillProject: UUID? {
            shownDrop?.pill
        }

        /// True after an accepted drop, until the next change of the rows.
        /// The rows of the drop can come before or after the end of the
        /// drag. A drop that the rule accepts always changes the rows.
        private var dropLands = false

        /// The conversion that the dragged tab's image shows
        /// (`showConversionImage`). Nil: the row's own image.
        private var shownConversion: SidebarDragConversion?

        func makeScrollView() -> NSScrollView {
            let column = NSTableColumn(identifier: .init("row"))
            // The outline view sizes the column at each width
            // (`SidebarOutlineView.setFrameSize`). The mask lets it.
            column.resizingMask = .autoresizingMask
            outline.addTableColumn(column)
            outline.outlineTableColumn = column
            outline.headerView = nil
            outline.style = .sourceList
            // The pitch of the `List`'s rows (design 016 §3).
            outline.rowSizeStyle = .medium
            outline.rowHeight = 32
            outline.intercellSpacing = NSSize(width: 0, height: 0)
            // The `List` steps 12 pt for each level; the outline view's own
            // step was 13 pt (measured, ui-review 0799).
            outline.indentationPerLevel = 12
            outline.columnAutoresizingStyle = .noColumnAutoresizing
            outline.allowsMultipleSelection = true
            outline.allowsEmptySelection = true
            // Text is for a terminal (`SidebarTyping`).
            outline.allowsTypeSelect = false
            outline.floatsGroupRows = false
            outline.autosaveExpandedItems = false
            outline.backgroundColor = .clear
            outline.dataSource = self
            outline.delegate = self
            outline.target = self
            outline.doubleAction = #selector(doubleClicked(_:))
            // One menu, filled for each click from `clickedRow`
            // (`menuNeedsUpdate`). AppKit draws the ring of the clicked row.
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.delegate = self
            outline.menu = menu
            // The drags of the rows. The rows slide apart at the drop place
            // (AppKit's gap). The rows must not change while the gap is open
            // (design 016 §1). So a change of the model waits under every
            // drag. A drag that leaves the app carries nothing.
            outline.draggingDestinationFeedbackStyle = .gap
            // The scroll view is the one destination: the drag over the rows
            // and over the strip above them is one drag
            // (`SidebarOutlineScrollView`).
            scroll.registerForDraggedTypes([.mactermTabRow, .mactermProjectRow, .mactermPaneID])
            outline.setDraggingSourceOperationMask(.move, forLocal: true)
            outline.setDraggingSourceOperationMask([], forLocal: false)
            outline.onDropOver = { [weak self] over, exit in self?.dropOver(over, exit: exit) }
            scroll.documentView = outline
            scroll.hasVerticalScroller = true
            // The scroller shows only when the rows do not fit, as the
            // `List`'s does. Its style follows the system setting.
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            scroll.automaticallyAdjustsContentInsets = false
            scroll.identifier = SidebarOutline.scrollViewID
            scroll.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(clipBoundsChanged(_:)),
                name: NSView.boundsDidChangeNotification,
                object: scroll.contentView
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(clipFrameChanged(_:)),
                name: NSView.frameDidChangeNotification,
                object: scroll.contentView
            )
            return scroll
        }

        func update(_ config: SidebarOutline) {
            self.config = config
            // A change of the insets moves the clip. That is not a scroll of
            // the user, so the flag is on before it.
            isSyncing = true
            defer { isSyncing = false }
            let insets = NSEdgeInsets(top: config.insets.top, left: 0, bottom: config.insets.bottom, right: 0)
            let insetsChanged = scroll.contentInsets.top != insets.top || scroll.contentInsets.bottom != insets.bottom
            // Where the rows are under the top inset, before the clip moves.
            let offset = scroll.contentView.bounds.minY + scroll.contentInsets.top
            if insetsChanged {
                scroll.contentInsets = insets
                scroll.scrollerInsets = NSEdgeInsets(top: -Self.scrollerRaise, left: 0, bottom: 0, right: 0)
            }
            // Under a drag the rows wait. The end of the drag applies them.
            let rowsChanged = config.roots != roots && !isDragging
            if rowsChanged { apply(config.roots) }
            refreshVisibleCells()
            // The expansion waits too: it adds and removes rows. AppKit's
            // own opening of a project under a held drag is not a change of
            // the model.
            if !isDragging { syncExpansion(config.roots, expanded: config.expanded) }
            syncSelection(config.selection)
            // A diff or a reload moves the rows: the row that was at the top
            // comes back, also in a window that is not on screen.
            let restoresTop = rowsChanged || insetsChanged || restorePending || config.scrollPosition != shownTop
            if insetsChanged, !rowsChanged, !restorePending, config.scrollPosition == shownTop,
               scroll.contentView.bounds.height > 0
            {
                // Only the insets changed: the rows keep their place under
                // the top inset to the point, also a row that is part of the
                // way under it. The title bar of a full screen changes the
                // inset at each show of the menu bar (issue 1498).
                scrollRows(to: offset)
            } else if restoresTop {
                scrollToTop(config.scrollPosition)
            }
            // The row of an open field stays in view when the rows or the
            // insets change (the footer of a sidebar that opened).
            if config.renameRequest != nil || (restoresTop && config.renameTarget != nil) {
                // After this update: the scroll is then a scroll of the
                // user, and the model gets the new top row.
                DispatchQueue.main.async { [weak self] in self?.revealRenameRow() }
            }
        }

        // MARK: Scroll position

        /// Scrolls to the row of a rename, as little as it takes.
        /// The insets cover the edges of the clip, so the row stays clear of
        /// them. The row of its project shows too when both fit (UI review
        /// 1489).
        private func revealRenameRow() {
            guard let request = config?.renameRequest ?? config?.renameTarget,
                  let entry = entries.first(where: { request.isRow($0.key) })?.value
            else { return }
            let row = outline.row(forItem: entry)
            guard row >= 0 else { return }
            outline.layoutSubtreeIfNeeded()
            let clip = scroll.contentView
            let insets = scroll.contentInsets
            let height = clip.bounds.height - insets.top - insets.bottom
            var target = outline.rect(ofRow: row)
            let parent = outline.row(forItem: outline.parent(forItem: entry))
            if parent >= 0 {
                let both = target.union(outline.rect(ofRow: parent))
                if both.height <= height { target = both }
            }
            // The first row shows with the space above it, as at the start.
            if target.minY <= outline.rect(ofRow: 0).minY { target = target.union(NSRect(origin: .zero, size: target.size)) }
            let top = clip.bounds.minY + insets.top
            let y = min(max(top, target.maxY - height), target.minY)
            guard y != top else { return }
            let origin = NSPoint(x: 0, y: y - insets.top)
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: origin, size: clip.bounds.size)).origin)
            scroll.reflectScrolledClipView(clip)
        }

        /// Puts `item`'s row at the top of the visible rows, as far as the
        /// rows go.
        private func scrollToTop(_ item: SidebarItem?) {
            let clip = scroll.contentView
            // Before the scroll view has a size, a later update tries again.
            restorePending = clip.bounds.height <= 0
            guard !restorePending else { return }
            shownTop = item
            guard let item, let entry = entries[item] else { return }
            let row = outline.row(forItem: entry)
            guard row >= 0 else { return }
            outline.layoutSubtreeIfNeeded()
            // The first row goes to the top of the rows, with the outline
            // view's space above it, as at the start (ui-review 0869).
            scrollRows(to: row == 0 ? 0 : outline.rect(ofRow: row).minY)
        }

        /// Puts the point `y` of the rows at the end of the top inset, as far
        /// as the rows go.
        private func scrollRows(to y: CGFloat) {
            let clip = scroll.contentView
            let target = NSPoint(x: 0, y: y - scroll.contentInsets.top)
            clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: target, size: clip.bounds.size)).origin)
            scroll.reflectScrolledClipView(clip)
        }

        /// The row at the top of the visible rows, under the top inset.
        /// Above the first row (the outline view's space at the start), it
        /// is the first row, so a scroll back to the start reports it.
        private var topItem: SidebarItem? {
            let y = scroll.contentView.bounds.minY + scroll.contentInsets.top + 1
            guard outline.numberOfRows > 0 else { return nil }
            let row = y < outline.rect(ofRow: 0).minY ? 0 : outline.row(at: NSPoint(x: 0, y: y))
            return row >= 0 ? (outline.item(atRow: row) as? Entry)?.item : nil
        }

        /// A window that was hidden gets its height: the restore that waits
        /// runs now, with no update of SwiftUI.
        @objc
        private func clipFrameChanged(_: Notification) {
            guard restorePending, !isSyncing, let config else { return }
            isSyncing = true
            defer { isSyncing = false }
            scrollToTop(config.scrollPosition)
            // A rename opened the hidden sidebar: its row wins.
            DispatchQueue.main.async { [weak self] in self?.revealRenameRow() }
        }

        @objc
        private func clipBoundsChanged(_: Notification) {
            guard !isSyncing, let config, let top = topItem, top != shownTop else { return }
            shownTop = top
            config.onScroll(top)
        }

        // MARK: Menu, rename, type-select

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let config else { return }
            let row = outline.clickedRow
            let clicked = row >= 0 ? (outline.item(atRow: row) as? Entry)?.item : nil
            // A menu that opens with no click (VoiceOver's Show Menu) acts
            // on the selection.
            let isClick = NSApp.currentEvent.map { [.rightMouseDown, .leftMouseDown].contains($0.type) } ?? false
            let targets = isClick || clicked != nil
                ? SidebarOutlineMenu.targets(clicked: clicked, selection: config.selection)
                : config.selection
            for item in config.menu(targets) {
                menu.addItem(item)
            }
        }

        @objc
        func doubleClicked(_: Any?) {
            rename(row: outline.clickedRow)
        }

        /// Starts the rename of the row at `row`, in the row's own field.
        func rename(row: Int) {
            guard row >= 0, let config, let entry = outline.item(atRow: row) as? Entry else { return }
            config.onRename(entry.item)
        }

        // MARK: Drag and drop

        private var isDragging: Bool {
            dragActive || dropActive
        }

        func outlineView(_: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
            guard config?.drag != nil, let entry = item as? Entry else { return nil }
            // One row drags: the row that the press was on.
            let row = outline.row(forItem: entry)
            guard outline.pressedRow < 0 || outline.pressedRow == row else { return nil }
            return SidebarOutlineDrag.writer(for: entry.item)
        }

        func outlineView(_: NSOutlineView, draggingSession session: NSDraggingSession, willBeginAt _: NSPoint, forItems items: [Any]) {
            dragBegan()
            setDragImage(session, items: items)
        }

        /// The drag image is the row's label (`SidebarHostingCell.dragImage`),
        /// not AppKit's snapshot of the hosted cell.
        private func setDragImage(_ session: NSDraggingSession, items: [Any]) {
            guard let entry = items.first as? Entry else { return }
            let row = outline.row(forItem: entry)
            guard row >= 0,
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarHostingCell,
                  let drag = cell.dragImage()
            else { return }
            let frame = outline.convert(drag.frame, from: cell)
            session
                .enumerateDraggingItems(options: [], for: outline, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, stop in
                    item.setDraggingFrame(frame, contents: drag.image)
                    stop.pointee = true
                }
        }

        func outlineView(_: NSOutlineView, draggingSession _: NSDraggingSession, endedAt _: NSPoint, operation _: NSDragOperation) {
            dragEnded()
        }

        /// A drag of a row begins: the rows of the model wait.
        func dragBegan() {
            dragActive = true
        }

        /// The drag of a row ends (a drop, Escape, a release outside).
        func dragEnded() {
            dragActive = false
            shownConversion = nil
            // There is one drag at a time: when the drag of a row ends, no
            // drag is over the rows either.
            dropActive = false
            show(nil)
            endDrag()
        }

        /// A drag from any place comes over the rows or leaves them. `exit`
        /// is the drag that left the sidebar; nil at the end of a drag.
        private func dropOver(_ over: Bool, exit: (any NSDraggingInfo)?) {
            dropActive = over
            if !over {
                // AppKit keeps our image when the drag leaves the sidebar
                // (ui-review 0858). Out of it, no drop converts the tab, so
                // its own image comes back. A drop keeps its image.
                if let exit {
                    showConversionImage(nil, exit)
                }
                shownConversion = nil
                show(nil)
                endDrag()
            }
        }

        /// The rows and the expansion that waited for the drag come in.
        private func endDrag() {
            guard !isDragging, let config else { return }
            update(config)
        }

        func outlineView(
            _: NSOutlineView,
            validateDrop info: any NSDraggingInfo,
            proposedItem item: Any?,
            proposedChildIndex index: Int
        ) -> NSDragOperation {
            let drop = resolve(info, item: item, index: index)
            show(drop)
            showConversionImage(drop?.conversion, info)
            guard let drop else { return [] }
            outline.setDropItem(drop.parent.map(entry), dropChildIndex: drop.index)
            return .move
        }

        func outlineView(_: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
            show(nil)
            dropLands = false
            guard let drag = config?.drag,
                  let dropped = SidebarOutlineDrag.item(on: info.draggingPasteboard),
                  let drop = resolve(info, item: item, index: index)
            else { return false }
            // False when the model refused the move (the project or the row
            // went away in the hold): AppKit then slides the image back.
            dropLands = drag.perform(dropped, drop.landing)
            return dropLands
        }

        /// The drop for a proposal of AppKit (`SidebarDropRule`), from the
        /// rows that the outline view shows.
        private func resolve(_ info: any NSDraggingInfo, item: Any?, index: Int) -> SidebarDrop? {
            guard let drag = config?.drag,
                  let dropped = SidebarOutlineDrag.item(on: info.draggingPasteboard)
            else { return nil }
            let parent = (item as? Entry)?.item
            let point = outline.convert(info.draggingLocation, from: nil)
            var upperHalf = false
            if let parent, let entry = entries[parent] {
                let row = outline.row(forItem: entry)
                // The outline view is flipped: the upper half has the smaller y.
                upperHalf = row >= 0 && point.y < outline.rect(ofRow: row).midY
            }
            return SidebarDropRule.drop(
                drag.payload(dropped),
                SidebarDropRule.Proposal(
                    parent: parent,
                    index: index,
                    upperHalf: upperHalf,
                    belowProjects: SidebarScratchZone.depth(
                        y: point.y,
                        below: projectRowsBottom(pinnedProject: drag.pinnedProject),
                        rowHeight: outline.rowHeight + outline.intercellSpacing.height
                    ),
                    pinZone: SidebarPinZone.place(
                        y: point.y,
                        firstRowTop: outline.numberOfRows > 0 ? outline.rect(ofRow: 0).minY : 0,
                        pinnedRowsBottom: pinnedRowsBottom(pinnedProject: drag.pinnedProject)
                    ),
                    belowRows: outline.numberOfRows > 0 && point.y >= outline.rect(ofRow: outline.numberOfRows - 1).maxY
                ),
                in: SidebarDropRule.Tree(roots: roots, expanded: config?.expanded ?? [], pinnedProject: drag.pinnedProject)
            )
        }

        /// The bottom of the pinned rows, in the outline view's coordinates:
        /// the top of the first row after them, or the bottom of the last row.
        private func pinnedRowsBottom(pinnedProject: UUID?) -> CGFloat {
            let firstOther = roots.lazy.map(\.item).first { item in
                if case let .tab(project, _) = item { project != pinnedProject } else { true }
            }
            if let firstOther, let entry = entries[firstOther] {
                let row = outline.row(forItem: entry)
                if row >= 0 { return outline.rect(ofRow: row).minY }
            }
            let last = outline.numberOfRows - 1
            return last >= 0 ? outline.rect(ofRow: last).maxY : 0
        }

        /// The bottom of the rows above the scratch rows, in the outline
        /// view's coordinates: the bottom of the row above the first scratch
        /// row, or the bottom of the last row. Not the top of the first
        /// scratch row. AppKit's gap opens above that row and moves it down.
        /// The zone then moved with the gap, and the drop went back and forth
        /// as the pointer went down (issue 0859). The gap can also move the
        /// row above, but only while the pointer is over it, above the zone
        /// (`the_scratch_zone_is_steady_under_the_gap`).
        private func projectRowsBottom(pinnedProject: UUID?) -> CGFloat {
            let firstScratch = roots.lazy.map(\.item).first { item in
                if case let .tab(project, _) = item { project != pinnedProject } else { false }
            }
            if let firstScratch, let entry = entries[firstScratch] {
                let row = outline.row(forItem: entry)
                if row > 0 { return outline.rect(ofRow: row - 1).maxY }
                if row == 0 { return outline.rect(ofRow: 0).minY }
            }
            let last = outline.numberOfRows - 1
            return last >= 0 ? outline.rect(ofRow: last).maxY : 0
        }

        /// While a drop makes the dragged tab a pinned tab, a scratch tab or
        /// a tab of a project, the drag shows it: the tab's row with the icon
        /// of that place, and the words under it (`SidebarRowDragImage`).
        /// Where the drop makes nothing new, the row's own image comes back.
        /// A destination can change the dragged image in a validation
        /// (`NSDraggingInfo.enumerateDraggingItems`). AppKit keeps the
        /// change when the drag leaves the view, so the exit sets the row's
        /// own image again (`dropOver`). Both images are drawn here, so that
        /// the change back does not need an image from AppKit. A pane keeps
        /// its image: it has no row to draw.
        private func showConversionImage(_ conversion: SidebarDragConversion?, _ info: any NSDraggingInfo) {
            guard conversion != shownConversion,
                  let config,
                  case let .tab(tab)? = SidebarOutlineDrag.item(on: info.draggingPasteboard)
            else { return }
            let item = SidebarItem.tab(projectID: tab.sourceProjectID, tabID: tab.tabID)
            guard let image = SidebarRowDragImage.image(
                row: config.row(item),
                width: (outline.tableColumns.first?.width ?? outline.bounds.width) - SidebarHostingCell.leadingInset,
                isSelected: config.selection.contains(item),
                conversion: conversion,
                in: outline
            )
            else { return }
            shownConversion = conversion
            info.enumerateDraggingItems(options: [], for: outline, classes: [NSPasteboardItem.self], searchOptions: [:]) { item, _, stop in
                // The outline view is flipped: the origin is the top left
                // corner, so the row stays where it was and the words go
                // under it.
                item.setDraggingFrame(NSRect(origin: item.draggingFrame.origin, size: image.size), contents: image)
                stop.pointee = true
            }
        }

        /// Shows `drop`: the drop pill goes on the row of its project, and
        /// off the other rows.
        private func show(_ drop: SidebarDrop?) {
            let old = pillProject
            shownDrop = drop
            guard pillProject != old else { return }
            outline.enumerateAvailableRowViews { rowView, row in
                (rowView as? SidebarOutlineRowView)?.isDropPill = isPillRow(row)
            }
        }

        private func isPillRow(_ row: Int) -> Bool {
            guard let pillProject, case let .project(id)? = (outline.item(atRow: row) as? Entry)?.item else { return false }
            return id == pillProject
        }

        func outlineView(_: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
            (rowView as? SidebarOutlineRowView)?.isDropPill = isPillRow(row)
        }

        // MARK: Rows

        /// Gives the outline view the new rows.
        private func apply(_ new: [SidebarOutlineNode]) {
            let landsAtOnce = dropLands
            dropLands = false
            let changes = SidebarOutlineDiff.changes(from: roots, to: new)
            setRows(new)
            guard let changes else {
                logger.debug("rows changed in a way that the diff does not take: reload")
                outline.reloadData()
                return
            }
            if landsAtOnce {
                // AppKit slides the image into the gap, so the rows of a drop
                // land with no animation (issue 0934).
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0
                    applyChanges(changes)
                }
            } else {
                applyChanges(changes)
            }
        }

        private func applyChanges(_ changes: [SidebarOutlineChange]) {
            outline.beginUpdates()
            for change in changes {
                switch change {
                case let .remove(parent, index):
                    outline.removeItems(at: [index], inParent: parent.map(entry), withAnimation: [])
                case let .insert(parent, index):
                    outline.insertItems(at: [index], inParent: parent.map(entry), withAnimation: [])
                case let .move(fromParent, fromIndex, toParent, toIndex):
                    outline.moveItem(
                        at: fromIndex,
                        inParent: fromParent.map(entry),
                        to: toIndex,
                        inParent: toParent.map(entry)
                    )
                }
            }
            outline.endUpdates()
        }

        private func setRows(_ new: [SidebarOutlineNode]) {
            roots = new
            children = [:]
            var kept: [SidebarItem: Entry] = [:]
            func add(_ nodes: [SidebarOutlineNode]) {
                for node in nodes {
                    kept[node.item] = entries[node.item] ?? Entry(node.item)
                    if !node.children.isEmpty { children[node.item] = node.children.map(\.item) }
                    add(node.children)
                }
            }
            add(new)
            entries = kept
        }

        private func entry(_ item: SidebarItem) -> Entry {
            if let entry = entries[item] { return entry }
            let entry = Entry(item)
            entries[item] = entry
            return entry
        }

        /// A hosted row reads the model by itself, but the values that the
        /// sidebar passes in (a tab's index, the window's interactivity) are
        /// fixed in its root view. Each update gives the visible rows a new
        /// root view.
        private func refreshVisibleCells() {
            guard let config else { return }
            outline.enumerateAvailableRowViews { rowView, _ in
                guard let cell = rowView.view(atColumn: 0) as? SidebarHostingCell, let item = cell.item else { return }
                cell.configure(item: item, content: config.row(item), passesMouse: config.passesMouse)
                cell.setAccessibilityLabel(config.title(item))
            }
        }

        // MARK: Expansion and selection

        /// Opens and closes the visible project rows from the top down, as
        /// the model says. A row under a closed project waits until the
        /// project opens.
        private func syncExpansion(_ nodes: [SidebarOutlineNode], expanded: Set<UUID>) {
            for node in nodes {
                guard case let .project(id) = node.item, let entry = entries[node.item] else { continue }
                let open = expanded.contains(id)
                if open != outline.isItemExpanded(entry) {
                    if open { outline.expandItem(entry) } else { outline.collapseItem(entry) }
                }
                if open { syncExpansion(node.children, expanded: expanded) }
            }
        }

        private func syncSelection(_ selection: Set<SidebarItem>) {
            let rows = IndexSet(selection.compactMap { item in
                entries[item].map { outline.row(forItem: $0) }
            }.filter { $0 >= 0 })
            if rows != outline.selectedRowIndexes {
                outline.selectRowIndexes(rows, byExtendingSelection: false)
            }
        }

        // MARK: Data source

        func outlineView(_: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let entry = item as? Entry else { return roots.count }
            return children[entry.item]?.count ?? 0
        }

        func outlineView(_: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let entry = item as? Entry else { return self.entry(roots[index].item) }
            return self.entry(children[entry.item]?[index] ?? entry.item)
        }

        func outlineView(_: NSOutlineView, isItemExpandable item: Any) -> Bool {
            guard let entry = item as? Entry, case .project = entry.item else { return false }
            return true
        }

        // MARK: Delegate

        func outlineView(_ outlineView: NSOutlineView, rowViewForItem _: Any) -> NSTableRowView? {
            if let reused = outlineView.makeView(withIdentifier: SidebarOutlineRowView.identifier, owner: nil) as? SidebarOutlineRowView {
                return reused
            }
            let row = SidebarOutlineRowView()
            row.identifier = SidebarOutlineRowView.identifier
            return row
        }

        func outlineView(_ outlineView: NSOutlineView, viewFor _: NSTableColumn?, item: Any) -> NSView? {
            guard let entry = item as? Entry, let config else { return nil }
            let cell = outlineView.makeView(withIdentifier: SidebarHostingCell.identifier, owner: nil) as? SidebarHostingCell
                ?? SidebarHostingCell()
            cell.configure(item: entry.item, content: config.row(entry.item), passesMouse: config.passesMouse)
            // VoiceOver reads the row by its words. The outline view gives
            // the role, the level and the expanded state.
            cell.setAccessibilityLabel(config.title(entry.item))
            return cell
        }

        func outlineViewSelectionDidChange(_: Notification) {
            guard !isSyncing, let config else { return }
            let picked = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Entry)?.item }
            // A selected row under a project that the user closes stays
            // selected. A click replaces the whole selection.
            let hidden = isCollapsing
                ? config.selection.filter { item in entries[item].map { outline.row(forItem: $0) < 0 } ?? false }
                : []
            config.onSelect(Set(picked).union(hidden))
            // A selection of the user gives the sidebar the keys of its
            // window, so that the arrows, Return and Cmd-Delete go on to act
            // on the rows (`SidebarKeyResponder`). AppKit does not always
            // give the keys to an outline view for a click on its row.
            SidebarKeyFocus.giveKeys(to: outline)
        }

        func outlineViewItemWillCollapse(_: Notification) {
            isCollapsing = true
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.isCollapsing = false }
            }
        }

        func outlineViewItemDidExpand(_ notification: Notification) {
            report(notification, expanded: true)
        }

        func outlineViewItemDidCollapse(_ notification: Notification) {
            report(notification, expanded: false)
        }

        private func report(_ notification: Notification, expanded: Bool) {
            guard !isSyncing, let config,
                  let entry = notification.userInfo?["NSObject"] as? Entry,
                  case let .project(id) = entry.item
            else { return }
            config.onExpand(id, expanded)
        }
    }
}

/// The row view of the sidebar's outline view. AppKit draws the selection
/// pill. The row tells its cell when it is selected, so the cell's title is
/// bold on a selected row (`SidebarHostingCell`).
final class SidebarOutlineRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarOutlineRowView")

    /// True on the row of the project that takes a drop between rows
    /// (`SidebarDrop.pill`). The row then draws AppKit's own drop pill, the
    /// same as for a drop on the row.
    var isDropPill = false {
        didSet {
            guard isDropPill != oldValue else { return }
            super.isTargetForDropOperation = isAppKitTarget || isDropPill
        }
    }

    /// The value that AppKit set: true on its own drop target (a drop on
    /// the row).
    private var isAppKitTarget = false

    /// One state, one look (ui-review 0824): the pill between rows is
    /// AppKit's own drop target state, the same as a drop on the row.
    /// AppKit draws it from the stored value and does not read an override
    /// of the getter, and a call to `drawDraggingDestinationFeedback` draws
    /// a flat, square bar.
    override var isTargetForDropOperation: Bool {
        get { super.isTargetForDropOperation }
        set {
            isAppKitTarget = newValue
            super.isTargetForDropOperation = newValue || isDropPill
        }
    }

    /// A reused row view starts with no drop state: AppKit does not clear it.
    override func prepareForReuse() {
        super.prepareForReuse()
        isDropPill = false
        isTargetForDropOperation = false
    }

    override var isSelected: Bool {
        didSet { updateCells() }
    }

    override var isEmphasized: Bool {
        didSet { updateCells() }
    }

    /// Whether the pointer is on the row, also on its chevron, which AppKit
    /// draws outside the cell (issue 1377). A project row shows its new-tab
    /// action while it is true (`SidebarProjectHeader`).
    private(set) var isHovered = false

    /// The hover of the whole row. It takes no click (`RowHoverTracker`).
    let hoverTracker = RowHoverTracker.TrackerView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hoverTracker.frame = bounds
        hoverTracker.autoresizingMask = [.width, .height]
        hoverTracker.onHoverChanged = { [weak self] inside in self?.hoverChanged(inside) }
        addSubview(hoverTracker)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private func hoverChanged(_ inside: Bool) {
        guard inside != isHovered else { return }
        isHovered = inside
        updateCells()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        updateCells()
    }

    private func updateCells() {
        for case let cell as SidebarHostingCell in subviews {
            cell.setRowState(isSelected: isSelected, isEmphasized: isEmphasized, isHovered: isHovered)
        }
    }
}

/// The state of a cell's row that its SwiftUI content draws from.
@MainActor @Observable
final class SidebarCellState {
    var isSelected = false
    var isEmphasized = false
    /// The pointer is on the row (`SidebarOutlineRowView.isHovered`).
    var isHovered = false
}

/// The root view of a hosted row: the row's content, with the title bold on
/// a selected row (Ethan, issue 0776: the one style that the outline view
/// keeps from the `List`), and `.increased` prominence on a selected row of
/// a focused outline view, as the `List` gives it (`remoteMark` reads it).
///
/// A row of an inactive window draws its content one level dimmer, as the
/// `List`'s rows do (ui-review 0786). The level comes from the window's own
/// state (`controlActiveState`), which the hosting view reads from its window.
struct SidebarCellRoot: View {
    let content: AnyView
    let state: SidebarCellState
    @Environment(\.controlActiveState)
    private var activeState

    var body: some View {
        content
            .foregroundStyle(activeState == .inactive ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            .fontWeight(state.isSelected ? .semibold : nil)
            .environment(\.backgroundProminence, state.isSelected && state.isEmphasized ? .increased : .standard)
            .environment(\.isSidebarOutlineRow, true)
            .environment(\.isSidebarRowHovered, state.isHovered)
    }
}

/// The icon of a tab row in a drag image (`SidebarRowDragImage`).
enum SidebarDragIcon: Equatable {
    /// The pin or the scratch icon.
    case symbol(String)
    /// The user's tab icon, the icon of a tab of a project.
    case tabIcon
}

extension EnvironmentValues {
    /// True in a row of the sidebar's outline view (`SidebarCellRoot`). A
    /// row there draws the styles that the `List` gives a sidebar row by
    /// itself (`SidebarProjectRow`).
    @Entry var isSidebarOutlineRow = false
    /// True while the pointer is on the row of the outline view, its
    /// chevron included (`SidebarOutlineRowView.isHovered`).
    @Entry var isSidebarRowHovered = false
    /// True in the drag image of a sidebar row (`SidebarHostingCell.dragImage`).
    @Entry var isSidebarDragImage = false
    /// The icon that a tab row draws in a drag image in place of its own
    /// (`SidebarRowDragImage`). Nil: the row's own icon.
    @Entry var sidebarDragIcon: SidebarDragIcon?
}

/// The drag image of a tab row while it is over the outline view: the
/// row's label at its own height, with no background. As a pinned tab
/// (Ethan, issue 0732), the row has the pin icon, and "Pin Tab" is under
/// it. As a scratch tab (issue 0731), the row has the scratch icon, and
/// "Convert to a scratch tab" is under it. A pinned tab or a scratch tab
/// that goes into a project (issue 0933) has the user's tab icon, and
/// "Unpin Tab" or "Move Tab to Project" under it. A drag has no tooltip,
/// so the words are in the image.
@MainActor
enum SidebarRowDragImage {
    static func image(
        row: AnyView,
        width: CGFloat,
        isSelected: Bool,
        conversion: SidebarDragConversion?,
        in view: NSView
    ) -> NSImage? {
        guard width > 0 else { return nil }
        let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let state = SidebarCellState()
        state.isSelected = isSelected
        let shape = RoundedRectangle(cornerRadius: 4)
        let renderer = ImageRenderer(
            content: VStack(alignment: .leading, spacing: 2) {
                SidebarCellRoot(content: row, state: state)
                    .environment(\.sidebarDragIcon, conversion.map(icon))
                    .frame(width: width, alignment: .leading)
                if let conversion {
                    words(conversion)
                        .font(.callout)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.background, in: shape)
                        .overlay(shape.strokeBorder(Color(nsColor: .separatorColor)))
                }
            }
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.isSidebarDragImage, true)
        )
        renderer.scale = view.window?.backingScaleFactor ?? 2
        guard let image = renderer.nsImage, image.size.width > 0, image.size.height > 0 else { return nil }
        return image
    }

    private static func icon(_ conversion: SidebarDragConversion) -> SidebarDragIcon {
        switch conversion {
        case .pinned: .symbol(PinnedTabs.iconSymbol)
        case .scratch: .symbol(ScratchTabs.iconSymbol)
        case .projectTab: .tabIcon
        }
    }

    /// The words of the command that does the same move, where there is
    /// one: Pin Tab, Unpin Tab, Move Tab to Project.
    private static func words(_ conversion: SidebarDragConversion) -> Text {
        switch conversion {
        case .pinned: Text("Pin Tab")
        case .scratch: Text("Convert to a scratch tab", comment: "Sidebar: words under a dragged tab while a drop makes it a scratch tab")
        case .projectTab(fromPinned: true): Text("Unpin Tab")
        case .projectTab(fromPinned: false): Text("Move Tab to Project")
        }
    }
}

/// Content that the drag image of a sidebar row leaves out. `ImageRenderer`
/// draws a native view (an `NSViewRepresentable`, a `ProgressView`) as a
/// yellow placeholder (review of ui-review 0824).
struct HiddenInSidebarDragImage<Content: View>: View {
    @ViewBuilder let content: Content
    @Environment(\.isSidebarDragImage)
    private var isDragImage

    var body: some View {
        if !isDragImage { content }
    }
}

/// One cell of the sidebar's outline view: a SwiftUI row in an
/// `NSHostingView`.
///
/// `NSHostingView` takes every press over it, so the cell passes a press to
/// the outline view (selection, and later the drag) unless the row says
/// that its SwiftUI content takes it: the new-tab action of a project row,
/// and the field of a rename (`SidebarOutline.passesMouse`).
final class SidebarHostingCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("SidebarHostingCell")

    /// The space between the cell's leading edge and the row's content. Ethan
    /// asked for the gap between a project's chevron and its folder icon to
    /// be the `List`'s (ui-review 0793). Without it the folder was 4 pt
    /// nearer to the chevron (measured in the VM, light and dark). One inset
    /// for every row, so the rows keep one leading edge; it is not a copy of
    /// the `List`'s icon column.
    static let leadingInset: CGFloat = 4

    private(set) var item: SidebarItem?
    private var content: AnyView?
    let state = SidebarCellState()
    private let host: NSHostingView<SidebarCellRoot>
    private var passesMouse: ((SidebarItem, NSPoint, NSRect) -> Bool)?

    init() {
        host = NSHostingView(rootView: SidebarCellRoot(content: AnyView(EmptyView()), state: state))
        super.init(frame: .zero)
        identifier = Self.identifier
        // The row has the outline view's height; the content does not size it.
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.leadingInset),
            host.trailingAnchor.constraint(equalTo: trailingAnchor),
            host.topAnchor.constraint(equalTo: topAnchor),
            host.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(item: SidebarItem, content: AnyView, passesMouse: @escaping (SidebarItem, NSPoint, NSRect) -> Bool) {
        self.item = item
        self.passesMouse = passesMouse
        self.content = content
        host.rootView = SidebarCellRoot(content: content, state: state)
    }

    /// The drag image of the row: its label as SwiftUI draws it, at the
    /// label's own size, with no background, in the cell's coordinates. A
    /// snapshot of the hosting view drew a large dark box over the rows
    /// (ui-review 0824). The `List`'s drag image is the row's label too.
    func dragImage() -> (image: NSImage, frame: NSRect)? {
        guard let content else { return nil }
        let frame = host.frame
        guard frame.width > 0, frame.height > 0 else { return nil }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // The row's weight, with no selection fill: the image has no background.
        let imageState = SidebarCellState()
        imageState.isSelected = state.isSelected
        let renderer = ImageRenderer(
            content: SidebarCellRoot(content: content, state: imageState)
                .environment(\.colorScheme, isDark ? .dark : .light)
                .environment(\.isSidebarDragImage, true)
        )
        // The row's width: a long title truncates as in the row, and the
        // image is never scaled.
        renderer.proposedSize = ProposedViewSize(width: frame.width, height: frame.height)
        renderer.scale = window?.backingScaleFactor ?? 2
        guard let image = renderer.nsImage, image.size.width > 0, image.size.height > 0,
              image.size.width <= frame.width + 0.5, image.size.height <= frame.height + 0.5
        else { return nil }
        let size = image.size
        return (image, NSRect(x: frame.minX, y: frame.midY - size.height / 2, width: size.width, height: size.height))
    }

    func setRowState(isSelected: Bool, isEmphasized: Bool, isHovered: Bool) {
        if state.isSelected != isSelected { state.isSelected = isSelected }
        if state.isEmphasized != isEmphasized { state.isEmphasized = isEmphasized }
        if state.isHovered != isHovered { state.isHovered = isHovered }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point), let item, let passesMouse else { return nil }
        let local = convert(point, from: superview)
        return passesMouse(item, local, bounds) ? hit : nil
    }
}

/// The sidebar's outline view. It keeps the row of the last press, so that a
/// drag takes that row only, and it tells the coordinator when a drag comes
/// over the rows and leaves them. It is not a registered destination: its
/// scroll view gets each drag and gives it to it (`SidebarOutlineScrollView`).
final class SidebarOutlineView: NSOutlineView {
    /// The row of the last press, or -1.
    private(set) var pressedRow = -1
    /// The selection at the last text that went nowhere (`SidebarTyping`).
    /// Return and Cmd-Delete belong to that text, not to the rows, until the
    /// user clicks a row, presses an arrow or changes the selection.
    var typedNowhereOn: Set<SidebarItem>?
    /// A drag comes over the rows (true) or leaves them (false). The drag
    /// info comes with an exit, not with the end of a drag.
    var onDropOver: ((Bool, (any NSDraggingInfo)?) -> Void)?

    /// Refuses the keys in a window that the user does not see: one that is
    /// not on the screen, or that the launch holds with no alpha
    /// (`WindowAppearance.holdUntilRestored`). No user chose the sidebar
    /// there. At each order front, right before the
    /// window shows, AppKit gives the keys of a window with no key view to
    /// its first key view: these rows, or their scroll view or clip view,
    /// which pass the keys on to the rows. Text that the user typed at a
    /// launch then went to type-select, which opened the project screen of
    /// another project (issue 1536).
    override func becomeFirstResponder() -> Bool {
        guard let window, window.isVisible, window.alphaValue > 0 else { return false }
        typedNowhereOn = nil
        return super.becomeFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        typedNowhereOn = nil
        pressedRow = row(at: convert(event.locationInWindow, from: nil))
        super.mouseDown(with: event)
    }

    private var isSizingColumn = false

    /// The column fills the rows at each width, as the `List`'s did. This
    /// is the one writer of the column's width. AppKit's autoresizing adds
    /// only the change of the width. With a legacy scroller it lost the
    /// scroller's width, and the titles ended early (ui-review 0869).
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard !isSizingColumn else { return }
        isSizingColumn = true
        defer { isSizingColumn = false }
        sizeLastColumnToFit()
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        onDropOver?(true, nil)
        return super.draggingEntered(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        onDropOver?(false, sender)
    }

    /// The end of a drag that was over the rows, also one that did not
    /// drop. Never call `super`: NSOutlineView does not have this method
    /// (checked on macOS 27), and AppKit sends it only because this class
    /// has it. The call raised: on Escape the app quit, and on a drop the
    /// exception broke AppKit's end of the drag, so the rows stayed stale
    /// (ui-review 0821).
    override func draggingEnded(_: any NSDraggingInfo) {
        onDropOver?(false, nil)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        super.concludeDragOperation(sender)
        onDropOver?(false, nil)
    }
}

/// The scroll view of the sidebar's outline view, and the one destination of
/// a drag on it. The rows scroll under the strip at the top of the sidebar,
/// so the strip is the scroll view's top inset, where the outline view has
/// no frame. The scroll view gives each drag to the outline view, on the
/// rows and on the strip. So the strip is in the pin zone (Ethan, issue
/// 0732), and a drag from the strip to the rows is one drag: the rows keep
/// their hold, and AppKit's drop state stays in one view.
final class SidebarOutlineScrollView: NSScrollView {
    private var outline: NSOutlineView? {
        documentView as? NSOutlineView
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        outline?.draggingEntered(sender) ?? []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        outline?.draggingUpdated(sender) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        outline?.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        outline?.prepareForDragOperation(sender) ?? false
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        outline?.performDragOperation(sender) ?? false
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        outline?.concludeDragOperation(sender)
    }

    /// Never call `super` (`SidebarOutlineView.draggingEnded`).
    override func draggingEnded(_ sender: any NSDraggingInfo) {
        outline?.draggingEnded(sender)
    }
}

extension NSPasteboard.PasteboardType {
    /// The drag data of a tab row and a project row (`MovableTab`,
    /// `MovableProject`, as JSON).
    static let mactermTabRow = NSPasteboard.PasteboardType(UTType.mactermTab.identifier)
    static let mactermProjectRow = NSPasteboard.PasteboardType(UTType.mactermProject.identifier)
}

/// What the sidebar gives its outline view for drags: the drop of each
/// payload on the model.
struct SidebarOutlineDrag {
    /// The project of the pinned rows (`SidebarDropRule.Tree`).
    let pinnedProject: UUID?
    /// False for the only pane of its tab.
    let canSeparate: (UUID) -> Bool
    /// Moves the dragged row to the landing. False when the model has no
    /// such row or place any more.
    let perform: (SidebarDropItem, SidebarDropLanding) -> Bool

    func payload(_ item: SidebarDropItem) -> SidebarDragPayload {
        switch item {
        case let .tab(tab): .tab(tab.tabID)
        case let .project(project): .project(project.projectID)
        case let .pane(pane): .pane(pane.paneID, canSeparate: canSeparate(pane.paneID))
        }
    }

    /// The drag data of a row. It is on the pasteboard from the start of the
    /// drag, so a drop in another window reads it at once.
    static func writer(for item: SidebarItem) -> NSPasteboardItem? {
        let pasteboardItem = NSPasteboardItem()
        switch item {
        case let .tab(projectID, tabID):
            guard let data = try? JSONEncoder().encode(MovableTab(tabID: tabID, sourceProjectID: projectID)) else { return nil }
            pasteboardItem.setData(data, forType: .mactermTabRow)
        case let .project(id):
            guard let data = try? JSONEncoder().encode(MovableProject(projectID: id)) else { return nil }
            pasteboardItem.setData(data, forType: .mactermProjectRow)
        }
        return pasteboardItem
    }

    /// The offset of a landing's place in `ids`, the rows of its list in the
    /// model now: the index of the row after it, or the end. The model's
    /// moves take this offset before the dragged row leaves
    /// (`AppState.resolvedMoveIndex`, `ProjectStore.move(_:into:at:)`).
    static func offset(before: UUID?, in ids: [UUID]) -> Int {
        before.flatMap { ids.firstIndex(of: $0) } ?? ids.count
    }

    /// The dragged row or pane on a drag pasteboard: the first item only.
    static func item(on pasteboard: NSPasteboard) -> SidebarDropItem? {
        guard let first = pasteboard.pasteboardItems?.first else { return nil }
        if let data = first.data(forType: .mactermTabRow), let tab = try? JSONDecoder().decode(MovableTab.self, from: data) {
            return .tab(tab)
        }
        if let data = first.data(forType: .mactermProjectRow),
           let project = try? JSONDecoder().decode(MovableProject.self, from: data)
        {
            return .project(project)
        }
        if let data = first.data(forType: .mactermPaneID), let pane = MovablePane(payload: data) {
            return .pane(pane)
        }
        return nil
    }
}
