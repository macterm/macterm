import SwiftUI

/// One short line with the reason why a card of Macterm has nothing to show
/// (the Disk, Ports, CPU, Memory and Network cards), and the whole reason as its help text.
struct CardReasonView: View {
    let line: String
    let text: String

    static var notAvailable: String {
        String(localized: "Not available", comment: "Disk and Ports cards: the card has nothing to show here (keep it short)")
    }

    var body: some View {
        Text(verbatim: line)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .appKitHelp(verbatim: text)
            .accessibilityLabel(Text(verbatim: text))
            .padding(ExtensionCardRow.insets)
    }
}
