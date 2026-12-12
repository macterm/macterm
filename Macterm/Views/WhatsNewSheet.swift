import SwiftUI

/// The What's New in Macterm 2 sheet (design/002 Decision, issue 0198): the
/// new features since v1 (research/0764, as Ethan changed it), one page for
/// each, then the changes that a v1 user meets and the box for the v1
/// sessions on hosts on the last page. `AppState.presentWhatsNewIfPending`
/// shows it once.
///
/// The shape is Ethan's (review 0956, design/012 Decision): pages with no
/// scrolling, a rounder sheet, and a large glass button across the bottom.
/// Every piece is native: macOS has no page style of `TabView`, so the page
/// is an index in state, and Continue goes to the next page with no
/// animation. There are no page dots and no swipe, because macOS has no
/// native control for them.
struct WhatsNewSheet: View {
    let request: WhatsNewRequest
    /// Continue on the last page, with the value of the box.
    let onContinue: (_ endHostSessions: Bool) -> Void

    @State private var flow: WhatsNewFlow
    @State private var endHostSessions = true

    private let pages: [WhatsNewPage]

    init(request: WhatsNewRequest, onContinue: @escaping (_ endHostSessions: Bool) -> Void) {
        self.request = request
        self.onContinue = onContinue
        let pages = WhatsNewPage.pages()
        self.pages = pages
        _flow = State(initialValue: WhatsNewFlow(pageCount: pages.count, hasHostBox: !request.hostSessions.isEmpty))
    }

    var body: some View {
        VStack(spacing: 20) {
            Text("What's New in Macterm 2")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            page(pages[flow.pageIndex], isLast: flow.isLastPage)
                .id(flow.pageIndex)
                .frame(width: Self.contentWidth, height: Self.pageHeight, alignment: .top)
            continueButton
        }
        .padding(Self.padding)
        .frame(width: Self.contentWidth + 2 * Self.padding)
        .presentationCornerRadius(Self.cornerRadius)
        .interactiveDismissDisabled()
    }

    /// 560 pt of content: a clip of 1120 px shows at its own size on a 2x
    /// screen (design/012 section 4).
    private static let contentWidth: CGFloat = 560
    private static let padding: CGFloat = 24
    /// The tallest clip (1120 × 722 px, Project Insights) at the content
    /// width, so that every clip fits with no change of the sheet's size.
    private static let clipHeight: CGFloat = 361
    /// One height for every page, so the sheet does not change size and never
    /// scrolls: the clip and two lines of the feature.
    private static let pageHeight: CGFloat = clipHeight + 80
    /// Rounder than the system's sheet, as Ethan asked (reviews 0956 and
    /// 0959: 26 pt was rounder, and he asked for more).
    private static let cornerRadius: CGFloat = 40

    private func page(_ page: WhatsNewPage, isLast: Bool) -> some View {
        VStack(spacing: 16) {
            if let url = page.clip?.url() {
                WhatsNewClipView(url: url)
                    .frame(width: Self.contentWidth, height: Self.clipHeight)
            }
            Text(page.text)
                .font(.title3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            if isLast { changes }
        }
        .frame(maxHeight: .infinity, alignment: page.clip == nil && !isLast ? .center : .top)
    }

    /// The changes and the box. They are not features, so they go on the last
    /// page, under its feature.
    private var changes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
                .padding(.bottom, 4)
            ForEach(WhatsNewPage.changes, id: \.self) { line($0) }
            if !request.hostSessions.isEmpty {
                line(String(localized: "The old sessions on your remote hosts continue to run."))
                Toggle("End old sessions on your hosts", isOn: $endHostSessions)
                    .toggleStyle(.checkbox)
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Continue: the next page, or on the last page, close the sheet. A large
    /// button across the bottom: glass on macOS 26, bordered before.
    @ViewBuilder
    private var continueButton: some View {
        let button = Button(action: advance) {
            Text("Continue").frame(maxWidth: .infinity)
        }
        .controlSize(.extraLarge)
        .keyboardShortcut(flow.returnContinues ? .defaultAction : nil)
        if #available(macOS 26.0, *), WindowAppearance.glassSupported {
            button.buttonStyle(.glassProminent).buttonSizing(.flexible)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private func advance() {
        if flow.advance() == .finish {
            onContinue(endHostSessions && !request.hostSessions.isEmpty)
        }
    }
}

/// Where the sheet is in its pages, and what Return does there.
///
/// Return is Continue on each page, so a run of Return presses goes through
/// the pages. It must not also close the last page while the box "End old
/// sessions on your hosts" is on it: the box is on, and the user did not see
/// it (review 0959). On that page Continue is not the default button, as a
/// macOS dialog gives no default button to an action that the user can
/// regret. The user clicks Continue there. No timer: a delay would let a slow
/// run of presses through.
struct WhatsNewFlow: Equatable {
    let pageCount: Int
    /// The last page has the box for the v1 sessions on hosts.
    let hasHostBox: Bool
    private(set) var pageIndex = 0

    enum Step: Equatable {
        case nextPage
        case finish
    }

    var isLastPage: Bool { pageIndex == pageCount - 1 }

    /// Return presses Continue on this page.
    var returnContinues: Bool { !(isLastPage && hasHostBox) }

    /// Continue: the next page, or on the last page, close the sheet.
    mutating func advance() -> Step {
        guard !isLastPage else { return .finish }
        pageIndex += 1
        return .nextPage
    }
}

/// One page of the What's New sheet: one new feature, with its clip when the
/// feature has one.
struct WhatsNewPage: Equatable {
    let text: String
    let clip: WhatsNewClip?

    /// The pages in order. The Project Insights page shows only where Project
    /// Insights can run.
    static func pages(insightsSupported: Bool = ProjectMemory.isSupported) -> [WhatsNewPage] {
        var pages = [
            WhatsNewPage(text: String(localized: "A project can contain tabs and other projects."), clip: .nestedProjects),
            WhatsNewPage(
                text: String(localized: "A remote host needs no set-up, and all panes of a host use one login."),
                clip: .remoteHost
            ),
            WhatsNewPage(
                text: String(localized: "Coding agents can use Macterm through its MCP server. It replaces the agent skills."),
                clip: nil
            ),
        ]
        if insightsSupported {
            pages.append(WhatsNewPage(
                text: String(localized: "Project Insights shows where you stopped in a project, its Git state and the next commands."),
                clip: .projectInsights
            ))
        }
        pages += [
            WhatsNewPage(
                text: String(localized: "A tab and its pane show the status of a program, for example done, error or a question."),
                clip: .programStatus
            ),
            WhatsNewPage(text: String(localized: "Pinch a pane on the trackpad to zoom its text."), clip: nil),
        ]
        return pages
    }

    /// The changes that a v1 user meets, on the last page.
    static var changes: [String] {
        [
            String(localized: "Your windows and tabs opened again with new shells in the same folders."),
            String(localized: "The old sessions on this Mac stopped, and their scrollback is gone."),
            String(localized: "Scripts that send JSON to the control socket with nc -U must use macterm api call."),
            String(localized: "The Background SSH connections setting is removed."),
        ]
    }
}
