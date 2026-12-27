import SwiftUI

// MARK: - Tab glyph

/// The single decision about what glyph a tab shows, shared by the sidebar row
/// and the tab switcher's cards (#344) so the two can never disagree.
///
/// The glyph is the chosen tab icon (`tabIconSymbol`, which the sidebar may
/// override per row), or the logo of a live AI agent in its place. A tab whose
/// focused pane shows a Markdown file has the document icon. The tab's
/// status is a badge in its bottom-trailing corner (`TabStatusBadge`). Agent
/// logos and badges are always on: they are not settings (issue 0670).
///
/// `Preferences.noIcon` means the user asked for no icon, so nothing is drawn
/// unless there is a live signal to show (a badge or an agent logo). In that
/// case it resolves to no view at all rather than an invisible one, which
/// both callers depend on for layout: the sidebar must not let an empty image
/// hold the Label's icon column, and the switcher's title has to start flush
/// with its preview instead of behind a reserved gap.
struct TabGlyph: View {
    let tab: TerminalTab
    /// 1-based row number, for the numbered icon variants.
    let index: Int
    /// Per-row override of the icon preference (pinned rows carry their own).
    var symbolOverride: String?
    /// Color for the symbol and the spinner, and for an agent logo in place of
    /// its brand color. nil keeps the hierarchical `.secondary` these glyphs
    /// have always used — which is NOT the same as passing `Color.secondary`,
    /// since the hierarchical style resolves against a selected sidebar row's
    /// own foreground. The sidebar passes the project's tag color; the
    /// switcher passes its selected/unselected color.
    var tint: Color?

    @AppStorage(Preferences.Keys.tabIconSymbol)
    private var tabIconSymbol: String

    /// The icon of a tab whose focused pane shows a Markdown file
    /// (design/019 §2).
    static let markdownSymbol = "doc.text"

    /// The symbol of a tab: the override of its row (a pinned or scratch row),
    /// else the document icon, else the tab icon. With the tab icon "None" and
    /// no override, a Markdown tab has no icon.
    static func symbol(for tab: TerminalTab, override: String?, preference: String) -> String {
        if let override { return override }
        if preference != Preferences.noIcon, tab.focusedPane?.markdownFile != nil { return markdownSymbol }
        return preference
    }

    var body: some View {
        TabStatusGlyph(
            badge: tab.programBadge,
            symbol: Self.symbol(for: tab, override: symbolOverride, preference: tabIconSymbol),
            index: index,
            agent: tab.agentIcon,
            tint: tint
        )
    }
}

/// The tab icon with its status badge. The icon (or the agent logo) always
/// shows, and the status is additive: a badge in the bottom-trailing corner,
/// with a clear ring cut out of the icon under it, as `app.badge.checkmark`
/// draws (Ethan, design of 2026-11-30). SF Symbols has badge variants for
/// only a few symbols, and an agent logo is an image, so the ring is a clip
/// at run time (`TabStatusBadge.Cutout`) and the badge is an overlay.
///
/// The badge is `ProgramBadge`: the spinner while a run goes on (on an agent
/// logo too: no setting hides it), a check when a run ended unseen, a cross
/// when it failed, a symbol for each way a program waits for the user, and
/// one mark for output that the user did not see.
/// A narrow glyph (`chevron.right`) loses most of its shape to the ring; the
/// approved mock accepts that. No progress percentage is ever drawn.
///
/// With no icon (`Preferences.noIcon`) and no agent, the badge alone stands
/// in the icon's place, at the icon's size.
struct TabStatusGlyph: View {
    let badge: ProgramBadge?
    let symbol: String
    let index: Int
    var agent: AgentIcon?
    /// The project tag's color, nil when untagged — see
    /// `SidebarTabRow.tagColor`, or the switcher's selection color.
    var tint: Color?
    @AppStorage(Preferences.Keys.sidebarIconSize)
    private var iconSize: SidebarIconSize

    /// The tag when tagged, else the hierarchical `.secondary` these glyphs
    /// have always used — see `SidebarTabRow.iconStyle` for why a `??` here
    /// would quietly change every untagged row.
    private var iconStyle: AnyShapeStyle {
        tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary)
    }

    private var hasIcon: Bool { symbol != Preferences.noIcon || agent != nil }

    var body: some View {
        if hasIcon {
            TabRowIcon(symbol: symbol, index: index, agent: agent, agentTint: tint)
                .foregroundStyle(iconStyle)
                .tabStatusBadge(badge, scale: iconSize.glyphScale, tint: tint)
                .appKitHelp(verbatim: badge?.help ?? String(localized: "Idle"))
        } else if let badge {
            TabStatusBadge(badge: badge, side: 16 * iconSize.glyphScale, tint: tint)
                .appKitHelp(verbatim: badge.help)
        }
    }
}

extension View {
    /// Cut a clear ring out of the bottom-trailing corner and draw `badge`
    /// in it. No badge leaves the view as it is. The badge goes on the
    /// corner of the view's own bounds, not of a fixed slot, so the row
    /// keeps its layout when a badge comes or goes.
    @ViewBuilder
    func tabStatusBadge(_ badge: ProgramBadge?, scale: CGFloat, tint: Color?) -> some View {
        if let badge {
            let metrics = TabStatusBadge.Metrics(scale: scale, badge: badge)
            clipShape(TabStatusBadge.Cutout(metrics: metrics))
                .overlay(alignment: .bottomTrailing) {
                    TabStatusBadge(badge: badge, side: metrics.side, tint: tint)
                        .offset(metrics.overhang)
                }
        } else {
            self
        }
    }
}

/// One status badge: the badge's SF Symbol in its color with a white glyph,
/// or the native mini spinner for `working`. The spinner steps between
/// control sizes and does not scale, so it stays `.mini` at every icon size.
struct TabStatusBadge: View {
    let badge: ProgramBadge
    let side: CGFloat
    var tint: Color?

    /// The sizes of the approved mock, in points at the medium icon size:
    /// an 8.5 pt badge in a 1.25 pt clear ring. The mock draws a 13 pt
    /// glyph in a 16 pt slot, and the badge sticks out of the slot by 1 pt
    /// to the trailing side and stays 0.5 pt above its bottom: from the
    /// glyph's own bounds, that is 2.5 pt to the trailing side and 1 pt
    /// down. The spinner is 10 pt at every size, so its badge is never
    /// smaller than that.
    struct Metrics {
        let scale: CGFloat
        let badge: ProgramBadge
        static let spinnerSide: CGFloat = 10
        var side: CGFloat {
            badge == .working ? max(8.5 * scale, Self.spinnerSide) : 8.5 * scale
        }

        var ring: CGFloat { 1.25 * scale }
        var hole: CGFloat { side + 2 * ring }
        var overhang: CGSize { CGSize(width: 2.5 * scale, height: 1 * scale) }
    }

    /// The clip of the icon under a badge: the icon's bounds less the
    /// badge's hole. A geometric clip keeps a vibrant icon visible. A
    /// `.destinationOut` mask draws the icon in a layer of its own, where the
    /// vibrant `.secondary` of an unselected row draws nothing (issue 0701).
    struct Cutout: Shape {
        let metrics: Metrics

        /// The hole around the badge, for an icon in `rect`. Its center is
        /// the badge's center.
        func hole(in rect: CGRect) -> CGRect {
            CGRect(
                x: rect.maxX - metrics.hole + metrics.overhang.width + metrics.ring,
                y: rect.maxY - metrics.hole + metrics.overhang.height + metrics.ring,
                width: metrics.hole,
                height: metrics.hole
            )
        }

        func path(in rect: CGRect) -> Path {
            Path(rect).subtracting(Path(ellipseIn: hole(in: rect)))
        }
    }

    var body: some View {
        if let symbol = badge.symbolName, let color = badge.color {
            Image(systemName: symbol)
                .resizable()
                .scaledToFit()
                .symbolRenderingMode(.palette)
                // The glyph is white on the badge's color, as
                // `app.badge.checkmark` draws it.
                .foregroundStyle(.white, color)
                .frame(width: side, height: side)
        } else {
            HiddenInSidebarDragImage {
                ProgressView()
                    .controlSize(.mini)
                    .tint(tint ?? .secondary)
            }
            .frame(width: side, height: side)
        }
    }
}

extension AgentIcon {
    /// The agent's brand tint. These are vendor identity colors, not theme
    /// colors, the same in every theme. Monochrome brands (Cursor, Grok, opencode) use
    /// `.primary` so they stay black-on-light / white-on-dark like the brand.
    var brandColor: Color {
        switch self {
        case .claude: Color(red: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255) // Anthropic coral
        case .codex: Color(red: 0xAB / 255, green: 0xAB / 255, blue: 0xAB / 255) // OpenAI light gray
        case .gemini: Color(red: 0x42 / 255, green: 0x85 / 255, blue: 0xF4 / 255) // Google blue
        case .copilot: Color(red: 0x89 / 255, green: 0x57 / 255, blue: 0xE5 / 255) // GitHub purple
        case .antigravity: Color(red: 0x31 / 255, green: 0x86 / 255, blue: 0xFF / 255) // Google Antigravity blue
        case .omp: Color(red: 0x93 / 255, green: 0x62 / 255, blue: 0xF4 / 255) // omp violet
        case .opencode,
             .cursor,
             .grok,
             .pi: .primary
        }
    }
}

struct TabRowIcon: View {
    let symbol: String
    let index: Int
    var agent: AgentIcon?
    /// The project tag's color, which outranks the agent's brand color: a
    /// tagged project claims every icon in its rows, so the logo's SHAPE says
    /// which agent and the color says which project. Coral sitting among a
    /// red project's icons read as a mistake rather than as a brand. Nil
    /// (untagged) keeps the brand color.
    var agentTint: Color?
    @AppStorage(Preferences.Keys.sidebarIconSize)
    private var iconSize: SidebarIconSize
    /// Scales with the user's text size like the sibling SF Symbols do; a
    /// fixed 15pt would stay small next to enlarged row text.
    @ScaledMetric(relativeTo: .body)
    private var agentIconSize: CGFloat = 15

    private var size: SidebarIconSize {
        iconSize
    }

    var body: some View {
        if let agent {
            // A live AI agent in the tab overrides the user's chosen icon —
            // the logo is a status signal, tinted with the agent's brand color
            // (overriding the row's .secondary tint) unless the project's own
            // tag claims it.
            let side = agentIconSize * size.glyphScale
            Image(agent.rawValue)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: side, height: side)
                .foregroundStyle(agentTint ?? agent.brandColor)
        } else if Preferences.numberIconChoices.contains(symbol) {
            NumberGlyph(index: index, variant: symbol, size: size)
        } else {
            Image(systemName: symbol)
                .imageScale(size.imageScale)
        }
    }
}

extension SidebarIconSize {
    /// SwiftUI's own symbol scaling, which sizes a symbol against whatever font
    /// the row hands it. `medium` is the default, so the middle case leaves an
    /// icon exactly the size it was before this preference existed rather than
    /// pinning it to a point size of our own.
    var imageScale: Image.Scale {
        switch self {
        case .small: .small
        case .medium: .medium
        case .large: .large
        }
    }
}

private struct NumberGlyph: View {
    let index: Int
    let variant: String
    var size: SidebarIconSize = .medium
    /// The `.body` point size, as a metric so the digits keep tracking the
    /// user's text size once `glyphScale` has been applied — `imageScale` is
    /// no help here, since these variants draw text rather than a symbol.
    @ScaledMetric(relativeTo: .body)
    private var bodyFontSize: CGFloat = 13

    private var digitFont: Font {
        .system(size: bodyFontSize * size.glyphScale).monospacedDigit()
    }

    var body: some View {
        if variant == Preferences.numberIconPlain {
            Text(verbatim: "\(index)")
                .font(digitFont)
        } else if let suffix = shapeSuffix, (1 ... 50).contains(index) {
            // SF Symbols ships `1.<shape>` through `50.<shape>`; beyond that,
            // fall back to plain digits so we don't render a missing glyph.
            Image(systemName: "\(index).\(suffix)")
                .imageScale(size.imageScale)
        } else {
            Text(verbatim: "\(index)")
                .font(digitFont)
        }
    }

    /// Maps the sentinel token (e.g. `number.circle.fill`) to the suffix used
    /// by the indexed SF Symbol (e.g. `circle.fill` in `1.circle.fill`).
    private var shapeSuffix: String? {
        switch variant {
        case Preferences.numberIconCircleFill: "circle.fill"
        case Preferences.numberIconCircle: "circle"
        case Preferences.numberIconSquareFill: "square.fill"
        case Preferences.numberIconSquare: "square"
        default: nil
        }
    }
}
