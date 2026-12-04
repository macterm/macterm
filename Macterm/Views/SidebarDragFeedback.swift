import AppKit
import ObjectiveC
import os
import SwiftUI

private let logger = Logger(subsystem: appBundleID, category: "SidebarDragFeedback")

/// Puts `OutlineDropGuard` on the sidebar's outline view. The outline view
/// keeps AppKit's insertion line (`.sourceList`, the default of a `.sidebar`
/// List). The line starts at the indent of the children of the project that
/// takes the drop. Where two levels meet, AppKit picks the level by the
/// pointer's x: farther left is an outer level.
///
/// SwiftUI gives no access to the outline view of a List. This view is a
/// `.background` of the List, so it has the frame of the List. It finds the
/// outline view whose scroll view is at that frame. It matches by frame and
/// does not take the nearest outline view, because the overlay sidebar and
/// the collapsed native sidebar are in one window. Each of them has its own
/// outline view.
///
/// `isGuarded` is true while the guard is in place. The List adds the drop
/// slots of projects only then: the guard moves a project proposal to a slot
/// that a project `ForEach` owns, so the line shows where the project lands.
struct SidebarDragFeedback: NSViewRepresentable {
    /// The drags that only the rows of projects take, and where those rows
    /// are at the top level.
    var branches = OutlineDropGuard.Branches()
    @Binding var isGuarded: Bool
    /// Gets each drag on the rows (`OutlineDropGuard.observeRowDrag`).
    var onRowDrag: (OutlineDropGuard.RowDrag) -> Void = { _ in }

    func makeNSView(context _: Context) -> ProbeView {
        ProbeView()
    }

    func updateNSView(_ view: ProbeView, context _: Context) {
        view.branches = branches
        view.onRowDrag = onRowDrag
        let report: (Bool) -> Void = { guarded in
            if isGuarded != guarded { isGuarded = guarded }
        }
        view.onGuardChange = report
        // A new binding (a new sidebar state) gets the state of the probe.
        // Not during this update: SwiftUI does not allow a state change here.
        if view.isGuarded != isGuarded {
            let guarded = view.isGuarded
            DispatchQueue.main.async { report(guarded) }
        }
        view.scheduleApply()
    }

    final class ProbeView: NSView {
        /// The outline view that has the guard. When SwiftUI replaces it,
        /// the next pass finds the new one.
        private weak var outline: NSOutlineView?
        /// False when the guard cannot go on the outline view's data source.
        /// Then the List has no project slots.
        private var guardIsOn = false
        private var isScheduled = false
        /// Passes left before the probe stops a search that finds nothing.
        private var triesLeft = 0
        private static let maxTries = 20
        var branches = OutlineDropGuard.Branches()
        var onGuardChange: (Bool) -> Void = { _ in }
        var onRowDrag: (OutlineDropGuard.RowDrag) -> Void = { _ in }
        /// True while the guard is on the outline view of this probe.
        var isGuarded: Bool {
            guardIsOn && outline?.window != nil
        }

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleApply()
        }

        override func layout() {
            super.layout()
            scheduleApply()
        }

        /// Schedules one pass on the next turn of the run loop, after SwiftUI
        /// puts the outline view in the window. More calls before the pass
        /// do not add passes. A probe with no size (the collapsed sidebar)
        /// does no search.
        func scheduleApply() {
            if let outline, outline.window != nil, outline.window == window {
                // Cheap, and the number of projects changes.
                if guardIsOn { OutlineDropGuard.configure(outline, branches: branches) }
                return
            }
            guard bounds.width > 0, bounds.height > 0 else { return }
            triesLeft = Self.maxTries
            guard !isScheduled else { return }
            isScheduled = true
            DispatchQueue.main.async { [weak self] in self?.apply() }
        }

        private func apply() {
            isScheduled = false
            guard let window, let root = window.contentView else { return }
            let frame = convert(bounds, to: nil)
            if let found = Self.outline(at: frame, in: root) {
                switch OutlineDropGuard.install(on: found, branches: branches) {
                case .installed:
                    outline = found
                    OutlineDropGuard.observeRowDrag(on: found) { [weak self] event in self?.onRowDrag(event) }
                    guardIsOn = true
                    onGuardChange(true)
                    return
                case .unsupported:
                    // Fail closed: no project slots, and no later pass tries
                    // again.
                    outline = found
                    guardIsOn = false
                    onGuardChange(false)
                    logger.error("no project drop slots: the outline view lacks a method that the guard replaces")
                    return
                case .noDataSource:
                    break
                }
            }
            // SwiftUI has not made the outline view or its data source yet.
            // Try again a little later, a limited number of times.
            triesLeft -= 1
            guard triesLeft > 0 else { return }
            isScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.apply() }
        }

        /// The outline view whose scroll view covers most of `frame` (window
        /// coordinates), when the two overlap by more than half. The insets
        /// of the List (the pin drop zone, the footer) can make the two
        /// frames differ a little. A collapsed sidebar has no overlap.
        static func outline(at frame: NSRect, in root: NSView) -> NSOutlineView? {
            guard frame.width > 0, frame.height > 0 else { return nil }
            var best: (outline: NSOutlineView, overlap: CGFloat)?
            visit(root) { view in
                guard let candidate = view as? NSOutlineView,
                      let scroll = candidate.enclosingScrollView
                else { return }
                let shared = scroll.convert(scroll.bounds, to: nil).intersection(frame)
                guard !shared.isNull else { return }
                let overlap = (shared.width * shared.height) / (frame.width * frame.height)
                if overlap > 0.5, overlap > best?.overlap ?? 0 {
                    best = (candidate, overlap)
                }
            }
            return best?.outline
        }

        private static func visit(_ view: NSView, _ body: (NSView) -> Void) {
            body(view)
            for subview in view.subviews {
                visit(subview, body)
            }
        }
    }
}

/// Gives SwiftUI only the drop proposals that it can take, on the outline
/// view of the sidebar, and tells an observer about each drag on its rows.
///
/// It replaces methods of the data source class and of the outline view
/// class, which other Lists share. Each replacement first checks that the
/// guard is on the outline view (`install`). For another outline view, it
/// calls the original with no change. On a guarded outline view:
///
/// 1. **A branch drag** (a pasteboard type of `branches(of:).types`: a
///    project). Only the `ForEach`s of expandable rows take it. AppKit
///    proposes the slots between the leaf rows (the tabs), and SwiftUI
///    refuses them. The guard moves each proposal to the nearest slot among
///    expandable rows (`branchSlot`) and gives that slot to AppKit. The line
///    and the drop are then at the same slot. The guard never proposes a slot
///    in an item with no children or in a closed item, because SwiftUI
///    crashes on those.
/// 2. **The child index -2.** AppKit can validate it when a drag leaves the
///    outline view. SwiftUI reads its rows at that index and crashes ("index
///    -2 out of bounds"). The guard answers "no drop" and does not call
///    SwiftUI.
/// 3. **The observer** (`observeRowDrag`) gets each validation, the exit and
///    the end of the drop, on a later turn of the run loop. A change of
///    SwiftUI state inside a validation lost a tab drop between rows. Each
///    validation, also a refused one, tells the project of the slot that
///    AppKit keeps (`highlightPath`): the last slot that `setDropItem` got
///    in the validation, from the guard or from the data source.
///
/// The guard does not use the gap style (`.gap`). In that style, AppKit
/// moves the gap inside a row update and raises "Setting the gap row while
/// updating". SwiftUI updates the rows from a run loop observer inside the
/// drag's event loop, with no `beginUpdates`, so no guard can close the gap
/// first (issue 0728). The insertion line has no gap row.
///
/// `SidebarDragFeedbackTests` drives a fake drag on a hosted List. Without
/// the guard, a project drag drops at the wrong slots.
@MainActor
enum OutlineDropGuard {
    private typealias Validate = @convention(c) (
        AnyObject, Selector, NSOutlineView, NSDraggingInfo, AnyObject?, Int
    ) -> NSDragOperation
    private typealias DragStep = @convention(c) (NSOutlineView, Selector, NSDraggingInfo?) -> Void
    private typealias DropStep = @convention(c) (NSOutlineView, Selector, NSDraggingInfo) -> Bool
    private typealias SetDropItem = @convention(c) (NSOutlineView, Selector, AnyObject?, Int) -> Void

    enum Result {
        case installed
        /// The data source or the outline view lacks a method that the guard
        /// replaces.
        case unsupported
        /// The outline view has no data source yet.
        case noDataSource
    }

    /// A drop slot: the child `index` of `item` (nil: the top level).
    struct Slot {
        let item: AnyObject?
        let index: Int
    }

    /// The classes that have the guard.
    private static var guardedClasses: Set<ObjectIdentifier> = []
    /// The outline view in a validation of the guard, and the last slot that
    /// a call of `setDropItem` gave it in that validation.
    private static var validating: ObjectIdentifier?
    private static var keptSlot: Slot?

    /// The drags that only the `ForEach`s of expandable rows take, and the
    /// top-level rows that take them.
    struct Branches {
        /// The pasteboard types of a branch drag.
        var types: Set<NSPasteboard.PasteboardType> = []
        /// The number of top-level rows that take a branch drag (the
        /// projects).
        var topLevelCount = 0
        /// The number of top-level rows after them (the scratch rows).
        var trailingCount = 0
    }

    /// `Branches` as an object, because an associated object must be one.
    private final class BranchesBox {
        let value: Branches
        init(_ value: Branches) {
            self.value = value
        }
    }

    /// The key of the branches of one outline view. An outline view has
    /// branches only while the guard is on it.
    private static var branchesKey: UInt8 = 0

    /// True when the guard is on `outline` (`install`).
    static func isGuarded(_ outline: NSOutlineView) -> Bool {
        objc_getAssociatedObject(outline, &branchesKey) != nil
    }

    /// What the observer of an outline view learns about a drag on its rows.
    enum RowDrag {
        /// A validation: the drag is on the rows. The rows can take it or not.
        /// `into` is the path of the project that a drop at the slot goes
        /// into (`projectPath`), or nil: the slot is in no project, or the
        /// rows refuse the drop. `line` is true when AppKit draws its
        /// insertion line for the slot (`hasLine`).
        case over(NSPasteboard, into: [Int]?, line: Bool)
        /// The drag left the rows.
        case exited
        /// The drag dropped on the rows, or the rows refused the drop.
        case ended
    }

    /// Sends `event` to the observer of `outline` on a later turn of the run
    /// loop, after the AppKit call that made it (point 3).
    private static func notify(_ event: RowDrag, on outline: NSOutlineView) {
        DispatchQueue.main.async { [weak outline] in
            MainActor.assumeIsolated {
                guard let outline else { return }
                observer(of: outline)?(event)
            }
        }
    }

    /// The key of the observer of one outline view.
    private static var observerKey: UInt8 = 0

    /// An observer as an object, because an associated object must be one.
    private final class ObserverBox {
        let body: (RowDrag) -> Void
        init(_ body: @escaping (RowDrag) -> Void) {
            self.body = body
        }
    }

    private static func observer(of outline: NSOutlineView) -> ((RowDrag) -> Void)? {
        (objc_getAssociatedObject(outline, &observerKey) as? ObserverBox)?.body
    }

    /// Tells `body` about each drag on the rows of `outline`: each
    /// validation, the exit and the end of the drop. The sidebar uses it to
    /// open its pin band.
    static func observeRowDrag(on outline: NSOutlineView, _ body: @escaping (RowDrag) -> Void) {
        objc_setAssociatedObject(outline, &observerKey, ObserverBox(body), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// The branches of `outline`. Each outline view has its own: the guard
    /// is on a class, which other Lists share.
    static func branches(of outline: NSOutlineView) -> Branches {
        (objc_getAssociatedObject(outline, &branchesKey) as? BranchesBox)?.value ?? Branches()
    }

    /// Sets the branches of `outline`. The sidebar sets them again at each
    /// update, because the number of projects changes.
    static func configure(_ outline: NSOutlineView, branches: Branches) {
        objc_setAssociatedObject(outline, &branchesKey, BranchesBox(branches), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Installs the guard on the classes of the outline view and of its data
    /// source, one time for each class, and puts it on `outline` with its
    /// branches.
    static func install(
        on outline: NSOutlineView,
        branches: Branches = Branches()
    ) -> Result {
        guard let source = outline.dataSource else { return .noDataSource }
        guard let dataSourceClass = declaredClass(of: source),
              let outlineClass = declaredClass(of: outline),
              installValidate(on: dataSourceClass),
              installDragSteps(on: outlineClass)
        else { return .unsupported }
        configure(outline, branches: branches)
        return .installed
    }

    /// Replaces `validateDrop` of the data source class. False when the
    /// class has no such method.
    private static func installValidate(on dataSourceClass: AnyClass) -> Bool {
        let key = ObjectIdentifier(dataSourceClass)
        if guardedClasses.contains(key) { return true }
        let selector = #selector(NSOutlineViewDataSource.outlineView(_:validateDrop:proposedItem:proposedChildIndex:))
        guard let method = class_getInstanceMethod(dataSourceClass, selector) else { return false }
        let original = unsafeBitCast(method_getImplementation(method), to: Validate.self)
        let replacement: @convention(block) (AnyObject, NSOutlineView, NSDraggingInfo, AnyObject?, Int)
            -> NSDragOperation = { source, view, info, item, index in
                MainActor.assumeIsolated {
                    guard isGuarded(view) else {
                        return original(source, selector, view, info, item, index)
                    }
                    let branches = OutlineDropGuard.branches(of: view)
                    let location = view.convert(info.draggingLocation, from: nil)
                    // Every slot that the guard or the data source gives AppKit
                    // in this validation (`setDropItem`): the last one is the
                    // slot that AppKit keeps, draws and drops at.
                    validating = ObjectIdentifier(view)
                    keptSlot = nil
                    defer { validating = nil }
                    // The slot that the guard gives AppKit in place of its
                    // proposal, if any.
                    var moved: Slot?
                    var refused = index < NSOutlineViewDropOnItemIndex
                    if refused {
                        // The index -2: no drop.
                    } else if !branches.types.isEmpty,
                              info.draggingPasteboard.availableType(from: Array(branches.types)) != nil
                    {
                        moved = topLevelSlots(of: view, branches: branches).flatMap {
                            branchSlot(in: view, item: item, index: index, location: location, topLevel: $0)
                        }
                        refused = moved == nil
                    }
                    let operation: NSDragOperation
                    if refused {
                        operation = []
                    } else if let moved {
                        view.setDropItem(moved.item, dropChildIndex: moved.index)
                        operation = original(source, selector, view, info, moved.item, moved.index)
                    } else {
                        operation = original(source, selector, view, info, item, index)
                    }
                    let kept = keptSlot ?? Slot(item: item, index: index)
                    let into = highlightPath(of: kept, operation: operation, in: view, branches: branches)
                    notify(.over(info.draggingPasteboard, into: into, line: hasLine(kept, operation: operation)), on: view)
                    return operation
                }
            }
        replace(method, of: dataSourceClass, with: replacement)
        guardedClasses.insert(key)
        return true
    }

    /// Replaces `draggingExited`, `prepareForDragOperation` and
    /// `performDragOperation` of the outline view class, to tell the
    /// observer of the exit and of the end of the drop, also of a refused
    /// drop. False when the class lacks one of the methods.
    private static func installDragSteps(on outlineClass: AnyClass) -> Bool {
        let key = ObjectIdentifier(outlineClass)
        if guardedClasses.contains(key) { return true }
        let exited = #selector(NSOutlineView.draggingExited(_:))
        let prepare = #selector(NSOutlineView.prepareForDragOperation(_:))
        let perform = #selector(NSOutlineView.performDragOperation(_:))
        let setDrop = #selector(NSOutlineView.setDropItem(_:dropChildIndex:))
        guard let exitedMethod = class_getInstanceMethod(outlineClass, exited),
              let prepareMethod = class_getInstanceMethod(outlineClass, prepare),
              let performMethod = class_getInstanceMethod(outlineClass, perform),
              let setDropMethod = class_getInstanceMethod(outlineClass, setDrop)
        else { return false }

        let setDropOriginal = unsafeBitCast(method_getImplementation(setDropMethod), to: SetDropItem.self)
        let setDropReplacement: @convention(block) (NSOutlineView, AnyObject?, Int) -> Void = { view, item, index in
            setDropOriginal(view, setDrop, item, index)
            MainActor.assumeIsolated {
                if validating == ObjectIdentifier(view) { keptSlot = Slot(item: item, index: index) }
            }
        }

        let exitedOriginal = unsafeBitCast(method_getImplementation(exitedMethod), to: DragStep.self)
        let exitedReplacement: @convention(block) (NSOutlineView, NSDraggingInfo?) -> Void = { view, info in
            exitedOriginal(view, exited, info)
            MainActor.assumeIsolated {
                if isGuarded(view) { notify(.exited, on: view) }
            }
        }
        // AppKit does not call the perform after a refused prepare.
        let prepareOriginal = unsafeBitCast(method_getImplementation(prepareMethod), to: DropStep.self)
        let prepareReplacement: @convention(block) (NSOutlineView, NSDraggingInfo) -> Bool = { view, info in
            let accepted = prepareOriginal(view, prepare, info)
            MainActor.assumeIsolated {
                if !accepted, isGuarded(view) { notify(.ended, on: view) }
            }
            return accepted
        }
        let performOriginal = unsafeBitCast(method_getImplementation(performMethod), to: DropStep.self)
        let performReplacement: @convention(block) (NSOutlineView, NSDraggingInfo) -> Bool = { view, info in
            let accepted = performOriginal(view, perform, info)
            MainActor.assumeIsolated {
                if isGuarded(view) { notify(.ended, on: view) }
            }
            return accepted
        }
        replace(setDropMethod, of: outlineClass, with: setDropReplacement)
        replace(exitedMethod, of: outlineClass, with: exitedReplacement)
        replace(prepareMethod, of: outlineClass, with: prepareReplacement)
        replace(performMethod, of: outlineClass, with: performReplacement)
        guardedClasses.insert(key)
        return true
    }

    /// The view that takes a drag at `point` (window coordinates): the
    /// deepest view in `outline` (with `outline` itself) that takes drags. A
    /// project header's drop view takes the drag from the outline view where
    /// it covers the row.
    static func dropView(at point: NSPoint, in outline: NSOutlineView) -> NSView? {
        deepestDropView(in: outline) { $0.convert($0.bounds, to: nil).contains(point) }
    }

    /// The deepest visible view in `view` (with `view` itself) that takes
    /// drags, among the views for which `includes` is true.
    private static func deepestDropView(in view: NSView, where includes: (NSView) -> Bool) -> NSView? {
        guard !view.isHidden, includes(view) else { return nil }
        for subview in view.subviews.reversed() {
            if let found = deepestDropView(in: subview, where: includes) { return found }
        }
        return view.registeredDraggedTypes.isEmpty ? nil : view
    }

    /// Puts `block` in place of `method` on `cls`. A method that the class
    /// only inherits gets its own copy, so that the superclass keeps its
    /// own method.
    private static func replace(_ method: Method, of cls: AnyClass, with block: Any) {
        let implementation = imp_implementationWithBlock(block)
        if !class_addMethod(cls, method_getName(method), implementation, method_getTypeEncoding(method)) {
            method_setImplementation(method, implementation)
        }
    }

    /// The top-level slots that a branch drag can take: from the slot
    /// before the first project to the slot after the last one. Nil (no
    /// drop) when the counts of `branches` do not fit the rows of the
    /// outline view, for example for a moment after a change of the rows.
    static func topLevelSlots(of outline: NSOutlineView, branches: Branches) -> ClosedRange<Int>? {
        let count = branches.topLevelCount
        let first = outline.numberOfChildren(ofItem: nil) - branches.trailingCount - count
        return first >= 0 && count > 0 ? first ... first + count : nil
    }

    /// The slot among expandable rows that is nearest to the pointer, for
    /// AppKit's proposal of the child `index` of `item`. `location` is in the
    /// outline view's coordinates. `topLevel` is the range of `topLevelSlots`.
    /// Nil means no drop.
    ///
    /// - Below the last row of the list: the end of the top level. When the
    ///   last row is a tab row of the last project, also on its lower half.
    ///   A drop into the last project, at its end, stays on its header.
    /// - In a top-level row outside `topLevel` (a pinned row): no drop.
    /// - On the upper half of the row of `item`: before `item`.
    /// - Among the expandable children of an open `item`: the proposal.
    /// - Else (on the leaf rows of `item`, or below an `item` with no
    ///   expandable children): the nearer of two slots. One is before `item`.
    ///   The other is before its first expandable child, or else after
    ///   `item` and its rows. In the band one header height below the drop
    ///   view of the row of `item` (on its first tab row), the guard always
    ///   uses the other slot, so the slot does not change between two rows
    ///   under the pointer. Only the height counts: the drop view of a header
    ///   has the full width of the row.
    /// - At the top level: the proposal, limited to `topLevel`.
    /// - A drop on an item (the index -1): no drop. A header takes that drag
    ///   with its own drop view.
    static func branchSlot(
        in outline: NSOutlineView,
        item: AnyObject?,
        index: Int,
        location: NSPoint,
        topLevel: ClosedRange<Int>
    ) -> Slot? {
        if let bottom = bottomEdge(of: outline, topLevel: topLevel), location.y >= bottom {
            return Slot(item: nil, index: topLevel.upperBound)
        }
        guard index >= 0 else { return nil }
        guard let item else {
            guard index >= topLevel.lowerBound else { return nil }
            // The slot before the first project, only from its row or below:
            // never from the rows above it (the pinned rows).
            if index == topLevel.lowerBound {
                let firstRow = outline.row(forItem: outline.child(index, ofItem: nil))
                guard firstRow >= 0, location.y >= outline.rect(ofRow: firstRow).minY else { return nil }
            }
            return Slot(item: nil, index: min(index, topLevel.upperBound))
        }
        var top: AnyObject = item
        while let parent = outline.parent(forItem: top) as AnyObject? {
            top = parent
        }
        guard (topLevel.lowerBound ..< topLevel.upperBound).contains(outline.childIndex(forItem: top)) else {
            return nil
        }
        let row = outline.row(forItem: item)
        let position = outline.childIndex(forItem: item)
        guard row >= 0, position >= 0 else { return nil }
        let parent = outline.parent(forItem: item) as AnyObject?
        let header = outline.rect(ofRow: row)
        let before = Slot(item: parent, index: position)
        if location.y < header.midY { return before }
        let count = outline.isItemExpanded(item) ? outline.numberOfChildren(ofItem: item) : 0
        let firstBranch = (0 ..< count).first { outline.isExpandable(outline.child($0, ofItem: item)) }
        let next: Slot
        let nextTop: CGFloat
        if let firstBranch {
            if index >= firstBranch { return Slot(item: item, index: min(index, count)) }
            next = Slot(item: item, index: firstBranch)
            nextTop = outline.rect(ofRow: outline.row(forItem: outline.child(firstBranch, ofItem: item))).minY
        } else {
            next = Slot(item: parent, index: position + 1)
            nextTop = outline.rect(ofRow: lastRow(under: row, in: outline)).maxY
        }
        guard location.y - header.minY < nextTop - location.y else { return next }
        if let band = dropBand(ofRow: row, in: outline) {
            let shifted = band.offsetBy(dx: 0, dy: header.height)
            if location.y >= shifted.minY, location.y < shifted.maxY { return next }
        }
        return before
    }

    /// The project path that the drop highlight shows for the slot that
    /// AppKit keeps after a validation (`kept`) and the operation that the
    /// validation returned (`projectPath`). It is the one source of the
    /// highlight on the rows. Nil when the validation refuses the drop, and
    /// for a drop on an item (index -1) or the index -2: AppKit draws no line
    /// for those, so a highlight would show a target that the user cannot
    /// read.
    static func highlightPath(of kept: Slot, operation: NSDragOperation, in outline: NSOutlineView, branches: Branches) -> [Int]? {
        guard hasLine(kept, operation: operation), let topLevel = topLevelSlots(of: outline, branches: branches) else {
            return nil
        }
        return projectPath(of: kept.item, in: outline, topLevel: topLevel)
    }

    /// True when AppKit draws its insertion line for the slot that it keeps:
    /// the validation took the drop, at a child index (not on an item).
    static func hasLine(_ kept: Slot, operation: NSDragOperation) -> Bool {
        !operation.isEmpty && kept.index >= 0
    }

    /// The path of `item`, the item of a drop slot, as the sidebar's tree
    /// reads it (`SidebarTree.project(atPath:in:tabCount:)`): first the index
    /// of its top-level row among the projects (`topLevel`), then the child
    /// index of each item below it in its parent, down to `item`. Nil for the
    /// top level (no item), and for a top-level row outside `topLevel` (a
    /// pinned or a scratch row).
    static func projectPath(of item: AnyObject?, in outline: NSOutlineView, topLevel: ClosedRange<Int>) -> [Int]? {
        guard var current = item else { return nil }
        var path: [Int] = []
        while let parent = outline.parent(forItem: current) as AnyObject? {
            let index = outline.childIndex(forItem: current)
            guard index >= 0 else { return nil }
            path.insert(index, at: 0)
            current = parent
        }
        let index = outline.childIndex(forItem: current)
        guard (topLevel.lowerBound ..< topLevel.upperBound).contains(index) else { return nil }
        path.insert(index - topLevel.lowerBound, at: 0)
        return path
    }

    /// The y below which a project drag goes to the end of the top level.
    /// It is the middle of the last row when that row is a tab row of the
    /// last project. Else it is the bottom of the last row: a header, or a
    /// row after the projects. Nil when the list has no rows.
    private static func bottomEdge(of outline: NSOutlineView, topLevel: ClosedRange<Int>) -> CGFloat? {
        let last = outline.numberOfRows - 1
        guard last >= 0 else { return nil }
        let rect = outline.rect(ofRow: last)
        let isLastProjectTab = topLevel.upperBound == outline.numberOfChildren(ofItem: nil)
            && !outline.isExpandable(outline.item(atRow: last))
        return isLastProjectTab ? rect.midY : rect.maxY
    }

    /// The vertical band of the row `row` that a drop view of the row (a
    /// header with its own drop destination) covers, at the place of the
    /// row. Nil when the row has no drop view, or has no row
    /// view: the row is then off screen, and the pointer is not near it.
    private static func dropBand(ofRow row: Int, in outline: NSOutlineView) -> NSRect? {
        guard let rowView = outline.rowView(atRow: row, makeIfNecessary: false),
              let dropView = deepestDropView(in: rowView, where: { _ in true })
        else { return nil }
        let frame = dropView.convert(dropView.bounds, to: outline)
        let offset = outline.rect(ofRow: row).minY - rowView.frame.minY
        return frame.offsetBy(dx: 0, dy: offset)
    }

    /// The last row of the item at `row` and of the rows under it.
    private static func lastRow(under row: Int, in outline: NSOutlineView) -> Int {
        let level = outline.level(forRow: row)
        var last = row
        while last + 1 < outline.numberOfRows, outline.level(forRow: last + 1) > level {
            last += 1
        }
        return last
    }

    /// The class of `object`. When KVO observes the object, the runtime
    /// class is a KVO subclass, and the guard goes on its superclass.
    private static func declaredClass(of object: AnyObject) -> AnyClass? {
        guard let runtimeClass = object_getClass(object) else { return nil }
        if NSStringFromClass(runtimeClass).hasPrefix("NSKVONotifying_") {
            return class_getSuperclass(runtimeClass)
        }
        return runtimeClass
    }
}
