import AppKit
@testable import Macterm
import Testing

/// The pure rules of `AdaptiveTerminalChrome`; the sampling loop itself needs
/// live surfaces and is exercised in the app.
@MainActor
struct AdaptiveTerminalChromeTests {
    private let paint = CGRect(x: 4, y: 6, width: 300, height: 200)
    /// A TUI background painted at the window opacity (`background-opacity-cells`).
    private let translucent = NSColor(srgbRed: 0.1, green: 0.1, blue: 0.14, alpha: 0.8)
    private let opaque = NSColor(srgbRed: 0.1, green: 0.1, blue: 0.14, alpha: 1)

    private let frame = CGRect(x: 0, y: 0, width: 320, height: 220)

    private func region(_ color: NSColor?, painted: CGRect? = nil, hidden: Bool = false) -> TerminalPaintRegion? {
        AdaptiveTerminalChrome.paintRegion(
            color: color,
            frame: frame,
            paintedRect: painted ?? paint,
            hiddenInLayout: hidden
        )
    }

    /// The pane's whole frame leaves the window tint, so its unpainted margin
    /// (libghostty's `window-padding`) can be refilled in the pane's own
    /// color — in a split, where the window keeps the configured theme, the
    /// margin used to frame the TUI in that theme. The paint itself stays
    /// uncovered: the cells already carry the color at the window opacity.
    @Test
    func a_translucently_painted_pane_claims_its_frame_and_leaves_its_paint_bare() {
        let region = region(translucent)
        #expect(region?.frame == frame)
        #expect(region?.painted == paint)
        // The pure hue: the backdrop composites it at the window opacity.
        #expect(region?.color.alpha == 1)
    }

    @Test
    func an_opaquely_painted_pane_gets_a_fill_instead_of_a_region() {
        #expect(AdaptiveTerminalChrome.paneFill(opaque) != nil)
        #expect(region(opaque) == nil)
    }

    @Test
    func no_color_or_no_sampled_paint_claims_nothing() {
        #expect(region(nil) == nil)
        #expect(
            AdaptiveTerminalChrome.paintRegion(color: translucent, frame: frame, paintedRect: nil, hiddenInLayout: false)
                == nil
        )
    }

    /// A pane zoomed away stays mounted, invisible, with its frame and its
    /// sampled paint; the hole it was cutting must go with its visibility, or
    /// the zoomed pane shows the bare material through the rectangle it left.
    @Test
    func a_pane_hidden_behind_a_zoomed_sibling_claims_nothing() {
        #expect(region(translucent, hidden: true) == nil)
    }

    /// libghostty reports an OSC 11 color as a bare RGB triple. Under the
    /// user's `background-opacity-cells` the cells carrying it are painted at
    /// the window opacity, so the report is read at that alpha — taken as
    /// opaque, it answered a translucent paint with an opaque pane fill and
    /// no tint hole (Helix 25.07 reports its background on `:theme`).
    @Test
    func a_reported_color_is_painted_at_the_cell_opacity() {
        let alpha = AdaptiveTerminalChrome.reportedPaintAlpha(backgroundOpacityCells: true, windowOpacity: 0.8)
        #expect(alpha == 0.8)
        let reported = opaque.withAlphaComponent(alpha)
        #expect(AdaptiveTerminalChrome.paneFill(reported) == nil)
        #expect(region(reported)?.painted == paint)
    }

    /// Without the flag every explicitly colored cell is opaque, and so is
    /// the report; a window at full opacity paints opaque either way.
    @Test
    func a_reported_color_is_opaque_when_cells_are() {
        #expect(AdaptiveTerminalChrome.reportedPaintAlpha(backgroundOpacityCells: false, windowOpacity: 0.8) == 1)
        #expect(AdaptiveTerminalChrome.reportedPaintAlpha(backgroundOpacityCells: true, windowOpacity: 1) == 1)
        #expect(AdaptiveTerminalChrome.reportedPaintAlpha(backgroundOpacityCells: true, windowOpacity: 1.5) == 1)
    }

    private func presentation(
        _ color: NSColor?,
        painted: CGRect? = nil,
        hidden: Bool = false,
        tintsWindow: Bool = false
    ) -> AdaptiveTerminalChrome.Presentation {
        AdaptiveTerminalChrome.presentation(
            of: color, frame: frame, paintedRect: painted, hiddenInLayout: hidden, fillAlpha: tintsWindow ? nil : 0.8
        )
    }

    /// `printf` with OSC 11 below full opacity: no cell carries the color, so
    /// a pane of a split draws it at the window opacity, and no tint stays
    /// under it. That is the one layer that a lone pane has too.
    @Test
    func a_reported_color_with_no_paint_fills_its_split_at_the_window_opacity() {
        let shown = presentation(translucent)
        #expect(shown.fill == translucent.withAlphaComponent(0.8))
        #expect(shown.region?.frame == frame)
        // No refill: the fill of the pane is the layer.
        #expect(shown.region?.painted == frame)
    }

    /// A lone pane gives its color to the window tint. A fill would be a
    /// second layer.
    @Test
    func a_reported_color_of_a_lone_pane_is_the_window_tint_only() {
        let shown = presentation(translucent, tintsWindow: true)
        #expect(shown.fill == nil)
        #expect(shown.region == nil)
    }

    /// The program paints its cells: the fill goes, and the region leaves the
    /// paint bare, as for a color that Macterm sampled.
    @Test
    func the_paint_of_the_program_takes_the_place_of_the_fill() {
        for lone in [true, false] {
            let shown = presentation(translucent, painted: paint, tintsWindow: lone)
            #expect(shown.fill == nil)
            #expect(shown.region == region(translucent))
        }
    }

    /// At full opacity each pane has its opaque fill and no region.
    @Test
    func an_opaque_color_fills_its_pane_in_each_layout() {
        for (painted, lone) in [(nil, true), (nil, false), (paint, true), (paint, false)] as [(CGRect?, Bool)] {
            let shown = presentation(opaque, painted: painted, tintsWindow: lone)
            #expect(shown.fill == opaque)
            #expect(shown.region == nil)
        }
    }

    /// The refill is the frame without the paint. Paint outside the frame gave
    /// the neighbor the color of the program.
    @Test
    func the_paint_ends_at_the_frame_of_its_pane() {
        #expect(region(translucent, painted: CGRect(x: 4, y: 6, width: 600, height: 200))?.painted
            == CGRect(x: 4, y: 6, width: 316, height: 200))
        #expect(region(translucent, painted: CGRect(x: 400, y: 0, width: 50, height: 50))?.painted.isEmpty == true)
    }

    /// Between two samples, the paint of a program moves with the top left
    /// corner of its pane. It never gets larger, and in a smaller pane it ends
    /// one cell before the old margin.
    @Test
    func the_paint_of_a_pane_moves_with_its_top_left_corner() {
        // Margins: 4 left, 16 right, 6 at the bottom, 14 at the top.
        let claim = TerminalPaintRegion(frame: frame, painted: paint, color: translucent.cgColor)
        #expect(claim.moved(to: frame, cellSize: 10) == claim)

        let larger = claim.moved(to: CGRect(x: -100, y: -50, width: 420, height: 270), cellSize: 10)
        #expect(larger.frame == CGRect(x: -100, y: -50, width: 420, height: 270))
        #expect(larger.painted == CGRect(x: -96, y: 6, width: 300, height: 200))

        let smaller = claim.moved(to: CGRect(x: 160, y: 100, width: 160, height: 120), cellSize: 10)
        #expect(smaller.painted == CGRect(x: 164, y: 116, width: 130, height: 90))

        #expect(claim.moved(to: CGRect(x: 0, y: 200, width: 12, height: 20), cellSize: 10).painted.isEmpty)
    }

    /// A pane behind a zoomed one keeps its fill, which fades with it, and
    /// has no hole in the tint. No color has neither.
    @Test
    func a_hidden_pane_keeps_its_fill_and_claims_no_tint() {
        #expect(presentation(translucent, hidden: true).fill != nil)
        #expect(presentation(translucent, hidden: true).region == nil)
        #expect(presentation(nil).fill == nil)
        #expect(presentation(nil).region == nil)
    }
}
