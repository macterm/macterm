import SwiftUI

/// The What's New in Macterm 2 sheet (design/002 Decision, issue 0198): the
/// new features since v1 (research/0764, as Ethan changed it), the changes
/// that a v1 user meets, the box for the v1 sessions on hosts, and Continue.
/// `AppState.presentWhatsNewIfPending` shows it once. A feature line shows
/// its clip (`WhatsNewClip`) when the bundle has it.
struct WhatsNewSheet: View {
    let request: WhatsNewRequest
    /// Continue, with the value of the box.
    let onContinue: (_ endHostSessions: Bool) -> Void

    @State private var endHostSessions = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What's New in Macterm 2")
                .font(.title2.bold())
            ViewThatFits(in: .vertical) {
                lines
                ScrollView { lines }
                    .frame(height: Self.scrollHeight)
            }
            if !request.hostSessions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    line(String(localized: "The old sessions on your remote hosts continue to run."))
                    Toggle("End old sessions on your hosts", isOn: $endHostSessions)
                        .toggleStyle(.checkbox)
                }
            }
            HStack {
                Spacer()
                Button("Continue") { onContinue(endHostSessions && !request.hostSessions.isEmpty) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: Self.width)
        .interactiveDismissDisabled()
    }

    /// 560 pt of content: a clip of 1120 px shows at its own size on a 2x
    /// screen (design/012 section 4).
    private static let width: CGFloat = 600
    /// The height of the lines when they do not fit, so that the sheet fits on
    /// a small screen.
    private static let scrollHeight: CGFloat = 520

    /// The new features, each with its clip when the bundle has it, a divider
    /// and the changes. Every line has the full width, so the two blocks have
    /// the same right edge.
    private var lines: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(newRows, id: \.text) { row in
                VStack(alignment: .leading, spacing: 8) {
                    line(row.text)
                    if let url = row.clip?.url() { WhatsNewClipView(url: url) }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                ForEach(changeRows, id: \.self) { line($0) }
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct NewRow {
        let text: String
        let clip: WhatsNewClip?
    }

    private var newRows: [NewRow] {
        var rows = [
            NewRow(text: String(localized: "A project can contain tabs and other projects."), clip: .nestedProjects),
            NewRow(
                text: String(localized: "A remote host needs no set-up, and all panes of a host use one login."),
                clip: .remoteHost
            ),
            NewRow(
                text: String(localized: "Coding agents can use Macterm through its MCP server. It replaces the agent skills."),
                clip: nil
            ),
        ]
        if ProjectMemory.isSupported {
            rows.append(NewRow(
                text: String(localized: "Project Insights shows where you stopped in a project, its Git state and the next commands."),
                clip: .projectInsights
            ))
        }
        rows += [
            NewRow(
                text: String(localized: "A tab and its pane show the status of a program, for example done, error or a question."),
                clip: .programStatus
            ),
            NewRow(text: String(localized: "Pinch a pane on the trackpad to zoom its text."), clip: nil),
        ]
        return rows
    }

    private var changeRows: [String] {
        [
            String(localized: "Your windows and tabs opened again with new shells in the same folders."),
            String(localized: "The old sessions on this Mac stopped, and their scrollback is gone."),
            String(localized: "Scripts that send JSON to the control socket with nc -U must use macterm api call."),
            String(localized: "The Background SSH connections setting is removed."),
        ]
    }
}
