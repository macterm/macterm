import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// A window with a given number of pixels for each point. A CI runner has a
/// 1x screen.
private final class ScaledWindow: NSWindow {
    var scale: CGFloat = 1
    override var backingScaleFactor: CGFloat { scale }
}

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
        try #require(surface.terminal?.nsView).presentProgramBackground(program, fill: fill)
        #expect(surface.programBackgroundColor == program.unclippedCGColor)
        let view = NSHostingView(rootView: root)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // `colorAt` gives the numbers of the bitmap, which is in sRGB, with the
        // name of another color space.
        try #require(bitmap.colorSpace == .sRGB)
        let pixel = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        return NSColor(srgbRed: pixel.redComponent, green: pixel.greenComponent, blue: pixel.blueComponent, alpha: pixel.alphaComponent)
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

    /// Below full opacity, the pane shows the color of the program with the
    /// focus and without it. The dim makes the pane a little less transparent,
    /// as it does for each other pane, and does not change the hue.
    @Test
    func a_translucent_fill_keeps_its_hue_with_and_without_the_focus() throws {
        let green = NSColor(srgbRed: 0.125, green: 0.375, blue: 0.25, alpha: 1)
        let fill = green.withAlphaComponent(0.8)
        let dim = GhosttyApp.shared.unfocusedSplitDimOpacity
        let focused = try color(focused: true, fill: fill, program: green)
        let unfocused = try color(focused: false, fill: fill, program: green)
        #expect(focused.isVisuallyEqual(to: green))
        #expect(unfocused.isVisuallyEqual(to: green))
        #expect(abs(focused.alphaComponent - 0.8) < 0.01)
        #expect(abs(unfocused.alphaComponent - (1 - 0.2 * (1 - dim))) < 0.01)
    }

    /// The dim gets the color of the program with no transparency. The fill
    /// goes to the pane as it is.
    @Test(arguments: [1, 0.8])
    func the_dim_gets_the_program_color_at_each_opacity(alpha: CGFloat) {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "dim-test")
        var fills: [NSColor?] = []
        var programs: [NSColor?] = []
        view.onAdaptiveBackgroundChange = { fills.append($0) }
        view.onProgramBackgroundChange = { programs.append($0) }
        let green = NSColor(srgbRed: 0.125, green: 0.375, blue: 0.25, alpha: 1)

        view.presentProgramBackground(green.withAlphaComponent(alpha), fill: green.withAlphaComponent(alpha))
        view.presentProgramBackground(nil, fill: nil)

        #expect(fills == [green.withAlphaComponent(alpha), nil])
        #expect(programs == [green, nil])
    }

    /// A closing pane is a picture with no fill. It keeps the translucent
    /// fill of a reported color, and an opaque pane is as before.
    @Test(arguments: [0.8, 1])
    func a_closing_pane_keeps_its_translucent_fill(alpha: CGFloat) {
        let animates = Preferences.shared.animatedSplits
        Preferences.shared.animatedSplits = true
        defer { Preferences.shared.animatedSplits = animates }
        let pane = Pane(projectPath: "/tmp", projectID: UUID())
        let surface = SurfaceRegistry.shared.surface(for: pane, in: .incubator)
        defer { SurfaceRegistry.shared.destroySurfaces(of: pane) }
        _ = surface.terminal?.ensureNSView()
        let fill = CGColor(srgbRed: 0.125, green: 0.375, blue: 0.25, alpha: alpha)
        surface.adaptiveBackgroundColor = fill
        surface.captureClosingSnapshot()
        #expect(surface.closingFill == (alpha < 1 ? fill : nil))
    }

    /// The tree of a tab, which the swap test changes.
    @Observable
    final class Tree {
        var node: SplitNode
        init(_ node: SplitNode) {
            self.node = node
        }
    }

    struct TreeView: View {
        let tree: Tree

        var body: some View {
            AnimatedSplitView(
                root: tree.node,
                focusedPaneID: nil,
                zoomedPaneID: nil,
                resizeGeneration: 0,
                isActiveProject: true,
                nonLeaderPaneIDs: [],
                onFocusPane: { _ in },
                onSplit: { _, _, _ in },
                onClosePane: { _ in },
                onAdaptiveBackgroundChange: { _, _ in },
                onToggleZoom: { _ in },
                paneDrop: nil
            )
        }
    }

    /// A swap of two panes of the same size resizes no view and keeps each
    /// view in its window. The hole in the window tint goes with its pane in
    /// each step, with no new sample.
    @Test(arguments: [SplitDirection.horizontal, .vertical], [CGFloat(1), 2])
    func the_hole_of_a_pane_moves_with_it_in_a_swap(direction: SplitDirection, scale: CGFloat) async throws {
        let state = TestModel.appState()
        let project = TestModel.project(state, name: "p", path: "/tmp")
        let tab = try #require(state.model.tabs(of: project.id).first)
        let green = try #require(tab.splitRoot.allPanes().first)
        let plain = Pane(projectPath: "/tmp", projectID: project.id)
        _ = state.writer.paneSplit(tab: tab.id, target: green.id, new: plain, direction: direction)
        let tree = Tree(tab.splitRoot)
        let host = SurfaceHost.window(UUID())
        // Less the divider of one point, each pane has whole points. Half a point
        // is no pixel at 1x, and the two panes then get different sizes.
        let window = ScaledWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 401, height: 301),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.scale = scale
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        defer {
            window.contentView = nil
            window.close()
            SurfaceRegistry.shared.destroySurfaces(of: green)
            SurfaceRegistry.shared.destroySurfaces(of: plain)
        }
        let content = NSHostingView(
            rootView: TreeView(tree: tree).environment(state).environment(\.paneHost, host)
        )
        window.contentView = content
        let backdrop = MactermTintBackdropView(topOffset: 0)
        let frameView = try #require(content.superview)
        frameView.addSubview(backdrop, positioned: .below, relativeTo: content)
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: frameView.topAnchor),
            backdrop.leadingAnchor.constraint(equalTo: frameView.leadingAnchor),
            backdrop.bottomAnchor.constraint(equalTo: frameView.bottomAnchor),
            backdrop.trailingAnchor.constraint(equalTo: frameView.trailingAnchor),
        ])
        window.orderFrontRegardless()
        window.layoutIfNeeded()

        let views = try [green, plain].map { try #require(SurfaceRegistry.shared.surface(for: $0, in: host).terminal?.nsView) }
        func paneFrame() -> CGRect {
            views[0].convert(views[0].bounds, to: nil)
        }
        func hole() -> [CGRect] {
            backdrop.cutout.regions.map(\.frame)
        }
        let color = NSColor(srgbRed: 0.125, green: 0.375, blue: 0.25, alpha: 0.8)
        // Another test can turn adaptive background off during a sleep, which
        // clears the color of every pane. Then the swap runs again.
        for _ in 0 ..< 5 {
            views[0].sampledDominantBackgroundColor = color
            AdaptiveTerminalChrome.shared.refreshPresentation(for: views)
            let start = paneFrame()
            let target = views[1].convert(views[1].bounds, to: nil)
            try #require(start != target && start.size == target.size)
            #expect(hole() == [start])

            _ = state.writer.paneSwap(green.id, with: plain.id)
            tree.node = tab.splitRoot
            var steps: [(pane: CGRect, hole: [CGRect])] = []
            for _ in 0 ..< 200 where paneFrame() != target {
                try await Task.sleep(for: .milliseconds(10))
                window.layoutIfNeeded()
                steps.append((paneFrame(), hole()))
            }
            #expect(paneFrame() == target)
            guard views[0].sampledDominantBackgroundColor != nil else { continue }
            for step in steps {
                #expect(step.hole == [step.pane])
            }
            return
        }
        Issue.record("adaptive background went off in each swap")
    }
}
