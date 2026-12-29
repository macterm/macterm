import AppKit
@testable import Macterm
import Testing

/// An accessory as wide as the buttons keeps the normal row of buttons of
/// an alert (issue 1310).
@MainActor
struct AlertColumnsTests {
    struct Words: CustomTestStringConvertible {
        var message: String
        var text: String
        var accept: String
        var cancel: String
        var testDescription: String { accept }
    }

    nonisolated static let languages = [
        Words(message: "Connect to admin@127.0.0.1?", text: "The key of this host is new.", accept: "Connect", cancel: "Cancel"),
        Words(message: "admin@127.0.0.1에 연결하시겠습니까?", text: "이 호스트의 키는 새 키입니다.", accept: "연결", cancel: "취소"),
        Words(message: "要连接到 admin@127.0.0.1 吗？", text: "此主机的密钥是新的。", accept: "连接", cancel: "取消"),
    ]

    nonisolated static let keys: [SSHPrompt.HostKey] = [
        .init(host: "admin@127.0.0.1", type: "ED25519", fingerprint: "SHA256:uNiVztksCsDhcc0u9e8BujQXVUpKZIDTMczCvj3tD2s"),
        .init(
            host: "build-server-number-seven.internal.example.com (203.0.113.77)",
            type: "RSA",
            fingerprint: "SHA256:vBzZ+J7l7PNkLoA9sT2xQ6c8mF0uE1rN4yWq5gHk3dU"
        ),
        .init(
            host: "[2001:db8:85a3::8a2e:370:7334]:2222",
            type: "ECDSA",
            fingerprint: "SHA256:Qm3k9Rp0sZ1aB2cD3eF4gH5iJ6kL7mN8oP9qR0sT1uV"
        ),
    ]

    static func alert(_ words: Words, buttons: [String]? = nil) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = words.message
        alert.informativeText = words.text
        for title in buttons ?? [words.accept, words.cancel] {
            alert.addButton(withTitle: title)
        }
        return alert
    }

    /// The English title names the host of the key, as the sheet does.
    static func words(_ words: Words, for key: SSHPrompt.HostKey) -> Words {
        var words = words
        if words.accept == "Connect" { words.message = "Connect to \(key.host)?" }
        return words
    }

    static func hostKeyAlert(_ key: SSHPrompt.HostKey, _ words: Words) -> NSAlert {
        let alert = alert(Self.words(words, for: key))
        AlertColumns.setAccessory(of: alert) { SSHLoginPrompts.hostKeyView(key, columns: $0) }
        return alert
    }

    struct Shape: Equatable {
        var width: CGFloat
        var buttons: [NSRect]
        var row: NSRect { buttons.reduce(NSRect.null) { $0.union($1) } }

        /// The buttons fill the row from one margin to the other, and are
        /// not small buttons in the middle.
        var fillsTheRow: Bool { abs(row.minX - (width - row.maxX)) < 1 && row.minX < 24 }
    }

    static func shape(_ alert: NSAlert) -> Shape {
        alert.layout()
        return Shape(width: alert.window.frame.width, buttons: alert.buttons.map { $0.convert($0.bounds, to: nil) })
    }

    /// The shape of `alert` with an empty accessory as wide as its buttons.
    /// With any accessory, NSAlert can make the alert a little wider, so
    /// that its title stays on one line ("admin@127.0.0.1에
    /// 연결하시겠습니까?").
    static func shapeWithEmptyBox(_ alert: NSAlert) -> Shape {
        AlertColumns.setAccessory(of: alert) { NSView(frame: NSRect(x: 0, y: 0, width: $0.buttons.width, height: 20)) }
        return shape(alert)
    }

    /// The accessory is as wide as the row of buttons, at the same place,
    /// after the last layout of the alert.
    static func expectAccessoryOnTheRow(_ alert: NSAlert, _ comment: Comment? = nil) throws {
        let row = shape(alert).row
        let box = try #require(alert.accessoryView)
        let frame = box.convert(box.bounds, to: nil)
        #expect(frame.minX == row.minX, comment)
        #expect(frame.width == row.width, comment)
    }

    @Test(arguments: languages)
    func the_host_key_question_has_the_shape_of_a_question_with_no_key(_ words: Words) throws {
        #expect(Self.shape(Self.alert(words)).fillsTheRow)
        for key in Self.keys {
            let empty = Self.shapeWithEmptyBox(Self.alert(Self.words(words, for: key)))
            let alert = Self.hostKeyAlert(key, words)
            let shape = Self.shape(alert)
            #expect(shape == empty, "\(key.host)")
            #expect(shape.fillsTheRow, "\(key.host)")
            try Self.expectAccessoryOnTheRow(alert, "\(key.host)")
        }
    }

    /// Each value starts its own line, a long one wraps, all of the text
    /// shows, and the wrap is not in the text, so a copy of the fingerprint
    /// is whole.
    @Test(arguments: keys)
    func the_host_key_shows_all_of_the_fingerprint(_ key: SSHPrompt.HostKey) throws {
        for words in Self.languages {
            let alert = Self.hostKeyAlert(key, words)
            alert.layout()
            let box = try #require(alert.accessoryView)
            let label = try #require(box.subviews.first as? NSTextField)
            #expect(label.stringValue.split(separator: "\n") == [Substring(key.host), Substring(key.type), Substring(key.fingerprint)])
            #expect(label.isSelectable)
            let font = try #require(label.font)
            let line = NSLayoutManager().defaultLineHeight(for: font)
            // Three values in more than three lines: the fingerprint wraps.
            #expect(label.frame.height > 3.5 * line, "\(words.accept)")
            let needed = label.sizeThatFits(NSSize(width: label.frame.width, height: .greatestFiniteMagnitude))
            #expect(needed.height <= label.frame.height, "\(words.accept)")
            #expect(label.frame.maxX <= box.bounds.maxX, "\(words.accept)")
            // The lines start at the alert's text, not at its buttons.
            #expect(label.frame.minX == AlertColumns(of: alert).textInset, "\(words.accept)")
            #expect(box.frame.height == label.frame.height, "\(words.accept)")
        }
    }

    @Test(arguments: [nil, "Preview"])
    func the_link_confirmation_keeps_its_shape(_ handler: String?) throws {
        let link = "myapp://open?file=/Users/someone/Documents/a-very-long-name-for-a-report-of-the-year.txt"
        let alert = UntrustedURLAlert.confirmation(handler: handler, displayString: link)
        try Self.expectTheShapeOfAnEmptyBox(alert)
    }

    @Test(arguments: [UntrustedURL.DenialReason.unsafeCharacters, .malformedURL])
    func the_blocked_link_keeps_its_shape(_ reason: UntrustedURL.DenialReason) throws {
        try Self.expectTheShapeOfAnEmptyBox(UntrustedURLAlert.block(reason: reason, displayString: "javascript:alert(1)"))
    }

    @Test(arguments: [ClipboardQuestion.Kind.paste, .read, .write])
    func the_clipboard_alerts_keep_their_shape(_ kind: ClipboardQuestion.Kind) throws {
        let question = ClipboardQuestion(kind: kind, text: String(repeating: "echo a long line of text to paste ", count: 20))
        try Self.expectTheShapeOfAnEmptyBox(ClipboardDialog.alert(for: question))
    }

    static func expectTheShapeOfAnEmptyBox(_ alert: NSAlert) throws {
        let words = Words(message: alert.messageText, text: alert.informativeText, accept: "", cancel: "")
        let empty = shapeWithEmptyBox(Self.alert(words, buttons: alert.buttons.map(\.title)))
        let shape = shape(alert)
        #expect(shape == empty)
        #expect(shape.fillsTheRow)
        try expectAccessoryOnTheRow(alert)
    }
}
