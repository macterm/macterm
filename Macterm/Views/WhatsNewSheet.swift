import SwiftUI

/// The What's New in Macterm 2 sheet (design/002 Decision, issue 0198): the
/// new features since v1 (research/0764, as Ethan changed it), the changes
/// that a v1 user meets, the box for the v1 sessions on hosts, and Continue.
/// `AppState.presentWhatsNewIfPending` shows it once.
struct WhatsNewSheet: View {
    let request: WhatsNewRequest
    /// Continue, with the value of the box.
    let onContinue: (_ endHostSessions: Bool) -> Void

    @State private var endHostSessions = true

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What's New in Macterm 2")
                .font(.title2.bold())
            section(String(localized: "New", comment: "Heading of the new features in the What's New sheet"), newRows)
            section(String(localized: "Changes", comment: "Heading of the changes in the What's New sheet"), changeRows)
            if !request.hostSessions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    row(String(localized: "The old sessions on your remote hosts continue to run."))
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
        .frame(width: 480)
        .interactiveDismissDisabled()
    }

    private var newRows: [String] {
        var rows = [
            String(localized: "A project can contain tabs and other projects."),
            String(localized: "Macterm installs its server on a remote host after one question. All panes of a host use one login."),
            String(localized: "Coding agents can use Macterm through its MCP server (macterm mcp). It replaces the agent skills."),
        ]
        if ProjectMemory.isSupported {
            rows.append(String(localized: "Project Insights shows where you stopped in a project, its Git state and the next commands."))
        }
        rows += [
            String(localized: "A tab and its pane show the status of a program, for example done, error or a question."),
            String(localized: "Pinch a pane on the trackpad to zoom its text."),
        ]
        return rows
    }

    private var changeRows: [String] {
        [
            String(localized: "Your windows and tabs opened again with new shells in the same folders."),
            String(localized: "The old sessions on this Mac stopped, and their scrollback is gone."),
            String(localized: "Scripts that send JSON to the control socket with nc -U must use macterm api call."),
            String(localized: "The Background SSH connections setting and Install zmx on Host are removed. Each host has one connection."),
        ]
    }

    private func section(_ title: String, _ rows: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            ForEach(rows, id: \.self) { row($0) }
        }
    }

    private func row(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "•")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
