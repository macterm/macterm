import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The dim of an unfocused split. The tests draw the real `SplitTreeView` in
/// a window that they do not show, because which layers cover a pane is a fact
/// of the drawn view.
@MainActor
struct SplitTreeViewTests {
    /// The color in the middle of a terminal pane. The renderer draws in its
    /// own layer, which a bitmap of the view does not have, so the color is
    /// that of the fill with the dim over it.
    private func color(focused: Bool, isSplit: Bool = true, fill: NSColor, program: NSColor) throws -> NSColor {
        let state = TestModel.appState()
        let project = TestModel.project(state, name: "p", path: "/tmp")
        let pane = try #require(state.model.tabs(of: project.id).first?.splitRoot.allPanes().first)
        let host = SurfaceHost.window(UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: host)
        surface.adaptiveBackgroundColor = fill.cgColor
        let window = NSWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 400, height: 300),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        let root = SplitTreeView(
            node: .pane(pane),
            focusedPaneID: focused ? pane.id : nil,
            isActiveProject: true,
            projectID: project.id,
            isSplit: isSplit,
            onFocusPane: { _ in },
            onSplit: { _, _, _ in },
            onClosePane: { _ in },
            onAdaptiveBackgroundChange: { _, _ in }
        ).environment(state).environment(\.paneHost, host)
        defer {
            window.contentView = nil
            window.close()
            SurfaceRegistry.shared.destroySurfaces(of: pane)
        }
        // The first draw connects the terminal view to the surface. The view
        // then gives the color of the program, as the chrome tells it to.
        window.contentView = NSHostingView(rootView: root)
        window.contentView?.layoutSubtreeIfNeeded()
        try #require(surface.terminal?.nsView).presentProgramBackground(program)
        #expect(surface.programBackgroundColor == program.cgColor)
        let view = NSHostingView(rootView: root)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // `colorAt` gives the numbers of the bitmap, which is in sRGB, with the
        // name of another color space.
        try #require(bitmap.colorSpace == .sRGB)
        let pixel = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        return NSColor(srgbRed: pixel.redComponent, green: pixel.greenComponent, blue: pixel.blueComponent, alpha: 1)
    }

    /// A pane whose program has its own background dims as each other pane
    /// does: only as an unfocused split. The fill differs here from the
    /// color of the program, so that the dim shows in the color.
    @Test
    func an_unfocused_split_with_a_program_background_dims_toward_that_color() throws {
        let fill = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let program = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        let dim = GhosttyApp.shared.unfocusedSplitDimOpacity
        try #require(dim > 0.1)
        let expected = NSColor(srgbRed: dim, green: 0, blue: 1 - dim, alpha: 1)

        let unfocused = try color(focused: false, fill: fill, program: program)
        #expect(unfocused.isVisuallyEqual(to: expected))
        #expect(try color(focused: true, fill: fill, program: program).isVisuallyEqual(to: fill))
        #expect(try color(focused: false, isSplit: false, fill: fill, program: program).isVisuallyEqual(to: fill))
    }

    /// The dim changes the text of the program, not its background.
    @Test
    func the_dim_keeps_the_color_of_the_program_background() throws {
        let green = NSColor(srgbRed: 0.125, green: 0.375, blue: 0.25, alpha: 1)
        #expect(try color(focused: false, fill: green, program: green).isVisuallyEqual(to: green))
    }

    /// A program that paints at the window opacity gives its pane no fill.
    /// The dim still gets its color, with no transparency.
    @Test(arguments: [1, 0.8])
    func the_dim_gets_the_program_color_at_each_opacity(alpha: CGFloat) {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "dim-test")
        var fills: [NSColor?] = []
        var programs: [NSColor?] = []
        view.onAdaptiveBackgroundChange = { fills.append($0) }
        view.onProgramBackgroundChange = { programs.append($0) }
        let green = NSColor(srgbRed: 0.125, green: 0.375, blue: 0.25, alpha: 1)

        view.presentProgramBackground(green.withAlphaComponent(alpha))
        view.presentProgramBackground(nil)

        #expect(fills == [alpha == 1 ? green : nil, nil])
        #expect(programs == [green, nil])
    }
}
