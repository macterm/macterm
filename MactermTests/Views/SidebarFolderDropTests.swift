import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// Folders dragged onto the sidebar open as projects (`SidebarFolderDropTarget`).
@MainActor
struct SidebarFolderDropTests {
    @Test
    func a_drag_names_its_folders_and_ignores_its_files() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-folder-drop-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("notes.md")
        try Data("x".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: root) }

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([file as NSURL, folder as NSURL])

        #expect(SidebarFolderDropTarget.DropView.directories(on: pasteboard) == [
            ProjectPath.canonicalLocal(folder.path(percentEncoded: false)),
        ])
    }

    /// A folder drag over the real sidebar: the folder target is over the
    /// outline view and takes the drag (AppKit gives a drag to the topmost
    /// view that registers its type). The outline view and its scroll view
    /// do not take file URLs, and the drop adds the folder as a project.
    @Test
    func a_folder_drag_over_the_sidebar_goes_to_the_folder_target() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macterm-tests-folder-drop-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let state = TestModel.appState()
        let store = TestModel.projectStore(state)
        let windowState = WindowState()
        state.registerWindow(windowState)
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 240, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(
            rootView: SidebarContent(presentation: windowState.sidebar, isInteractive: true)
                .environment(state)
                .environment(windowState)
                .environment(store)
        )
        window.layoutIfNeeded()

        func all(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(all)
        }
        var views: [NSView] = []
        for _ in 0 ..< 100 {
            views = try all(#require(window.contentView))
            if views.contains(where: { $0 is NSOutlineView }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let outline = try #require(views.compactMap { $0 as? NSOutlineView }.first)
        let scroll = try #require(outline.enclosingScrollView)
        #expect(!outline.registeredDraggedTypes.contains(.fileURL))
        #expect(!scroll.registeredDraggedTypes.contains(.fileURL))
        let target = try #require(views.compactMap { $0 as? SidebarFolderDropTarget.DropView }.first)
        #expect(target.registeredDraggedTypes.contains(.fileURL))

        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.writeObjects([folder as NSURL])
        let drag = FolderDrag(pasteboard: pasteboard, window: window)
        #expect(target.draggingEntered(drag) == .copy)
        #expect(target.performDragOperation(drag))
        let path = ProjectPath.canonicalLocal(folder.path(percentEncoded: false))
        for _ in 0 ..< 100 where !store.projects.contains(where: { $0.path == path }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(store.projects.contains { $0.path == path })
    }

    @Test
    func a_drag_of_files_alone_names_nothing() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("macterm-tests-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("/Users/me/proj", forType: .string)

        #expect(SidebarFolderDropTarget.DropView.directories(on: pasteboard).isEmpty)
    }

    @Test
    func a_drop_on_a_background_window_selects_the_project_there_and_leaves_the_key_window_alone() {
        let state = TestModel.appState()
        let store = TestModel.projectStore(state)
        let key = WindowState()
        state.restoreWindows(adopting: key)
        state.noteKeyWindow(key)
        let other = WindowState()
        state.registerWindow(other)
        let before = state.activeProjectID

        let project = state.openProjects(atPaths: ["/Users/me/a", "/Users/me/b"], store: store, in: other)

        #expect(store.projects.map(\.path) == ["/Users/me/a", "/Users/me/b"])
        #expect(project?.id == store.projects.last?.id)
        #expect(other.activeProjectID == project?.id)
        #expect(state.activeProjectID == before)
    }
}

/// A drag of files that the test drives by hand.
private final class FolderDrag: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    weak var window: NSWindow?

    init(pasteboard: NSPasteboard, window: NSWindow) {
        self.pasteboard = pasteboard
        self.window = window
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .generic] }
    var draggingLocation: NSPoint { NSPoint(x: 100, y: 100) }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { nil }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }

    func slideDraggedImage(to _: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options _: NSDraggingItemEnumerationOptions = [],
        for _: NSView?,
        classes _: [AnyClass],
        searchOptions _: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}
