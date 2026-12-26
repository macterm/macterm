import Foundation
@testable import Macterm
import Testing

@MainActor
struct SurfaceRegistryTests {
    private let registry = SurfaceRegistry.shared

    private func makePane() -> Pane {
        Pane(projectPath: "/tmp", projectID: UUID())
    }

    @Test
    func a_pane_has_one_incubator_surface_until_a_host_draws_it() {
        let pane = makePane()
        let surfaces = registry.surfaces(of: pane)
        #expect(surfaces.count == 1)
        #expect(surfaces[0].host == .incubator)
        #expect(registry.surface(for: pane, in: .incubator) === surfaces[0])
    }

    @Test
    func a_surface_owns_the_content_of_its_pane() {
        let terminal = makePane()
        let document = Pane(projectPath: "/tmp", projectID: UUID(), markdown: "/tmp/README.md")
        defer {
            registry.destroySurfaces(of: terminal)
            registry.destroySurfaces(of: document)
        }
        let terminalSurface = registry.surface(for: terminal, in: .incubator)
        let documentSurface = registry.surface(for: document, in: .incubator)
        #expect(terminalSurface.terminal != nil)
        #expect(terminalSurface.document == nil)
        #expect(terminalSurface.content === terminalSurface.terminal)
        #expect(documentSurface.document != nil)
        #expect(documentSurface.terminal == nil)
        #expect(documentSurface.content === documentSurface.document)
        // No view before the first ask.
        #expect(terminalSurface.contentView == nil)
        #expect(documentSurface.contentView == nil)
    }

    /// A preview goes through the content: with no view, each kind gives a
    /// picture with no image on the surface's background.
    @Test
    func a_preview_with_no_view_has_the_background_and_no_image() {
        let terminal = makePane()
        let document = Pane(projectPath: "/tmp", projectID: UUID(), markdown: "/tmp/README.md")
        defer {
            registry.destroySurfaces(of: terminal)
            registry.destroySurfaces(of: document)
        }
        for pane in [terminal, document] {
            let surface = registry.surface(for: pane, in: .incubator)
            let preview = PanePreviewCapture.capture(surface)
            #expect(preview.image == nil)
            #expect(preview.background == PanePreviewCapture.background(of: surface))
        }
    }

    @Test
    func a_destroyed_surface_makes_no_view() {
        let document = Pane(projectPath: "/tmp", projectID: UUID(), markdown: "/tmp/README.md")
        let surface = registry.surface(for: document, in: .incubator)
        registry.destroySurfaces(of: document)
        #expect(surface.content.ensureView() == nil)
        #expect(surface.contentView == nil)
    }

    @Test
    func the_first_host_takes_the_incubator_surface() {
        let pane = makePane()
        let warm = registry.surface(for: pane, in: .incubator)
        let quick = registry.surface(for: pane, in: .quickTerminal)
        #expect(quick === warm)
        #expect(quick.host == .quickTerminal)
        #expect(registry.surfaces(of: pane).count == 1)
    }

    /// Only the surface that runs a plain ssh shell has its screen and its
    /// keys: the CLI and the previews take it, whichever window is key.
    @Test
    func the_surface_that_runs_a_plain_shell_is_the_preferred_one() {
        let pane = makePane()
        let first = registry.surface(for: pane, in: .window(UUID()))
        let second = registry.surface(for: pane, in: .window(UUID()))
        #expect(registry.preferredSurface(of: pane) === first)
        pane.plainShellSurfaceID = second.id
        #expect(registry.preferredSurface(of: pane) === second)
        pane.plainShellSurfaceID = nil
        #expect(registry.preferredSurface(of: pane) === first)
    }

    @Test
    func each_window_gets_its_own_surface() {
        let pane = makePane()
        let a = UUID(), b = UUID()
        let forA = registry.surface(for: pane, in: .window(a))
        let forB = registry.surface(for: pane, in: .window(b))
        #expect(forA !== forB)
        #expect(registry.surface(for: pane, in: .window(a)) === forA)
        #expect(registry.surface(for: pane, in: .incubator) === forA, "the incubator gets the first surface")
    }

    @Test
    func existingSurface_makes_nothing() {
        let pane = makePane()
        #expect(registry.existingSurface(for: pane, in: .window(UUID())) == nil)
        #expect(registry.existingSurface(for: pane, in: .incubator) == nil)
        _ = registry.surfaces(of: pane)
        #expect(registry.existingSurface(for: pane, in: .widget(UUID())) == nil)
        #expect(registry.surfaces(of: pane).count == 1)
    }

    @Test
    func a_released_window_gives_the_last_surface_back_to_the_incubator() {
        let pane = makePane()
        let a = UUID()
        let surface = registry.surface(for: pane, in: .window(a))
        registry.releaseSurfaces(ofWindow: a)
        #expect(registry.surfaces(of: pane).count == 1)
        #expect(surface.host == .incubator)
    }

    @Test
    func a_retired_surface_leaves_the_next_one() {
        let pane = makePane()
        let forA = registry.surface(for: pane, in: .window(UUID()))
        let forB = registry.surface(for: pane, in: .window(UUID()))
        registry.retire(forA)
        #expect(registry.surfaces(of: pane).count == 1)
        #expect(registry.surfaces(of: pane).first === forB)
        registry.retire(forB)
        #expect(registry.surfaces(of: pane).count == 1, "a pane keeps its last surface")
    }

    @Test
    func the_surfaces_of_a_released_pane_go() {
        weak var released: PaneSurface?
        do {
            let pane = makePane()
            released = registry.surface(for: pane, in: .window(UUID()))
            #expect(released != nil)
        }
        // A teardown of another pane drops the entries of panes that are gone.
        registry.destroySurfaces(of: makePane())
        #expect(released == nil)
    }

    @Test
    func a_view_types_the_command_only_on_its_first_build() {
        let pane = Pane(projectPath: "/tmp", projectID: UUID(), start: .typed("echo hi"))
        let first = registry.makeView(for: pane)
        let second = registry.makeView(for: pane)
        #expect(first.start == .typed("echo hi"))
        #expect(second.start == nil)
    }
}
