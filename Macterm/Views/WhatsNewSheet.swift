import SwiftUI

/// The What's New in Macterm sheet (design/002 Decision, issue 0198): the
/// new features since v1 that have a demo (research/0764, as Ethan changed
/// it, and review 0966: a feature with no demo is not on the sheet), one page
/// for each, then the changes that a v1 user meets and the box for the v1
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

    /// `pageIndex` is the first page that shows: 0, except in a test that
    /// measures a page.
    init(request: WhatsNewRequest, pageIndex: Int = 0, onContinue: @escaping (_ endHostSessions: Bool) -> Void) {
        self.request = request
        self.onContinue = onContinue
        let pages = WhatsNewPage.pages()
        self.pages = pages
        _flow = State(initialValue: WhatsNewFlow(
            pageCount: pages.count,
            hasHostBox: !request.hostSessions.isEmpty,
            pageIndex: min(pageIndex, pages.count - 1)
        ))
    }

    var body: some View {
        VStack(spacing: 16) {
            Text("What's New in Macterm")
                .font(.largeTitle.bold())
                .multilineTextAlignment(.center)
            page(pages[flow.pageIndex], isLast: flow.isLastPage)
                .id(flow.pageIndex)
            continueButton
        }
        .padding(Self.padding)
        .frame(width: Self.contentWidth + 2 * Self.padding)
        .presentationCornerRadius(Self.cornerRadius)
        .interactiveDismissDisabled()
    }

    /// 560 pt of content: a clip of 1120 px shows at its own size on a 2x
    /// screen (design/012 section 4). The Project Insights clip is 664 px
    /// wide, because it shows the panel only (review 0996). It is centered at
    /// its own size.
    private static let contentWidth: CGFloat = 560
    private static let padding: CGFloat = 20
    /// The tallest clip (722 px, Project Insights) at its own size on a 2x
    /// screen, so that every clip fits with no change of the sheet's size.
    private static let clipHeight: CGFloat = 361
    /// Rounder than the system's sheet, as Ethan asked (review 0956). Review
    /// 0959 saw 26 pt rounder than the default, and review 0966 saw 40 pt the
    /// same as 26 pt: macOS limits the radius of a sheet. No other public API
    /// sets the corner of a sheet's window, and the shape is never drawn by
    /// hand.
    private static let cornerRadius: CGFloat = 40

    /// One page: the clip, its line, and on the last page the changes. The
    /// sheet's height follows the page, so Continue is a normal distance
    /// under the text of each page (review 0976). The first pages have one
    /// size; the last page is taller by its changes, and the sheet still fits
    /// above the Dock at 1440 × 900. Nothing scrolls.
    private func page(_ page: WhatsNewPage, isLast: Bool) -> some View {
        VStack(spacing: 16) {
            Group {
                if let url = page.clip.url() {
                    WhatsNewClipView(url: url)
                } else {
                    Color.clear
                }
            }
            .frame(width: Self.contentWidth, height: Self.clipHeight)
            Text(page.text)
                .font(.title3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
            if isLast { changes }
        }
        .frame(width: Self.contentWidth)
    }

    /// The changes and the box. They are not features, so they go on the last
    /// page, under its feature.
    private var changes: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
                .padding(.bottom, 4)
            ForEach(WhatsNewPage.changes, id: \.self) { line($0) }
            if !request.hostSessions.isEmpty {
                line(String(localized: "The old sessions on your remote hosts still run."))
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
    private(set) var pageIndex: Int

    init(pageCount: Int, hasHostBox: Bool, pageIndex: Int = 0) {
        self.pageCount = pageCount
        self.hasHostBox = hasHostBox
        self.pageIndex = pageIndex
    }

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

/// One page of the What's New sheet: one new feature and its demo. A
/// feature with no demo has no page (Ethan, review 0966).
struct WhatsNewPage: Equatable {
    let text: String
    let clip: WhatsNewClip

    /// The pages in order. The Project Insights page shows only where Project
    /// Insights can run.
    static func pages(insightsSupported: Bool = ProjectMemory.isSupported) -> [WhatsNewPage] {
        var pages = [
            WhatsNewPage(text: String(localized: "A project can contain tabs and other projects."), clip: .nestedProjects),
            WhatsNewPage(
                text: String(localized: "A remote host needs no set-up and only one login."),
                clip: .remoteHost
            ),
        ]
        if insightsSupported {
            pages.append(WhatsNewPage(
                text: String(localized: "Project Insights shows where you stopped in a project."),
                clip: .projectInsights
            ))
        }
        pages.append(WhatsNewPage(
            text: String(localized: "A tab shows the status of its program."),
            clip: .programStatus
        ))
        return pages
    }

    /// The changes that a v1 user meets, on the last page: only the two that
    /// every user needs (Ethan, review 0996).
    static var changes: [String] {
        [
            String(localized: "Your windows and tabs opened again with new shells in the same folders."),
            String(localized: "The old sessions on this Mac and their scrollback are gone."),
        ]
    }
}
