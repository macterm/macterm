import AppKit
@testable import Macterm
import Testing

/// An accessory as wide as the buttons keeps the alert at its normal width,
/// with its normal row of buttons (issue 1310).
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

    /// The width of the window and the frames of the buttons.
    static func shape(_ alert: NSAlert) -> (width: CGFloat, buttons: [NSRect]) {
        alert.layout()
        return (alert.window.frame.width, alert.buttons.map { $0.convert($0.bounds, to: nil) })
    }

    /// The shape of the same alert with an empty accessory as wide as its
    /// buttons. With any accessory, NSAlert can make the alert a little
    /// wider, so that its title stays on one line ("admin@127.0.0.1에
    /// 연결하시겠습니까?"). The buttons then still fill the row.
    static func shapeWithEmptyBox(_ alert: NSAlert) -> (width: CGFloat, buttons: [NSRect]) {
        alert.accessoryView = NSView(frame: NSRect(x: 0, y: 0, width: AlertColumns(of: alert).buttons.width, height: 20))
        return shape(alert)
    }

    /// The buttons fill the row from one margin to the other, as in an
    /// alert with no accessory, and are not small buttons in the middle.
    static func fillsTheRow(_ shape: (width: CGFloat, buttons: [NSRect])) -> Bool {
        let row = shape.buttons.reduce(NSRect.null) { $0.union($1) }
        return abs(row.minX - (shape.width - row.maxX)) < 1 && row.minX < 24
    }

    @Test(arguments: languages)
    func the_host_key_question_has_the_shape_of_a_question_with_no_key(_ words: Words) {
        #expect(Self.fillsTheRow(Self.shape(Self.alert(words))))
        let empty = Self.shapeWithEmptyBox(Self.alert(words))
        for key in Self.keys {
            let alert = Self.alert(words)
            alert.accessoryView = SSHLoginPrompts.hostKeyView(key, columns: AlertColumns(of: alert))
            let shape = Self.shape(alert)
            #expect(shape.width == empty.width, "\(key.host)")
            #expect(shape.buttons == empty.buttons, "\(key.host)")
            #expect(Self.fillsTheRow(shape), "\(key.host)")
        }
    }

    /// Each value starts its own line, all of the text shows, and the
    /// wrap is not in the text, so a copy of the fingerprint is whole.
    @Test(arguments: keys)
    func the_host_key_shows_all_of_the_fingerprint(_ key: SSHPrompt.HostKey) throws {
        let alert = Self.alert(Self.languages[0])
        let columns = AlertColumns(of: alert)
        let box = SSHLoginPrompts.hostKeyView(key, columns: columns)
        let label = try #require(box.subviews.first as? NSTextField)
        #expect(label.stringValue.split(separator: "\n") == [Substring(key.host), Substring(key.type), Substring(key.fingerprint)])
        #expect(label.isSelectable)
        #expect(label.frame.maxX <= columns.buttons.width)
        #expect(label.frame.minX == columns.textInset)
        let needed = label.sizeThatFits(NSSize(width: label.frame.width, height: .greatestFiniteMagnitude))
        #expect(needed.height <= label.frame.height)
        #expect(needed.width <= label.frame.width)
        #expect(box.frame.height == label.frame.height)
    }

    @Test
    func the_link_alerts_keep_their_shape() {
        let words = Words(
            message: "Open Link from Terminal Output?",
            text: "This link opens in the default application. Continue only if you know and trust the destination.",
            accept: "Cancel",
            cancel: "Open Link"
        )
        let empty = Self.shapeWithEmptyBox(Self.alert(words))
        let alert = Self.alert(words)
        alert.accessoryView = UntrustedURLAlert.textBox(
            "myapp://open?file=/Users/someone/Documents/a-very-long-name-for-a-report-of-the-year.txt",
            in: alert
        )
        let shape = Self.shape(alert)
        #expect(shape.width == empty.width)
        #expect(shape.buttons == empty.buttons)
        #expect(Self.fillsTheRow(shape))
    }

    @Test(arguments: [ClipboardQuestion.Kind.paste, .read, .write])
    func the_clipboard_alerts_keep_their_shape(_ kind: ClipboardQuestion.Kind) throws {
        let question = ClipboardQuestion(kind: kind, text: String(repeating: "echo a long line of text to paste ", count: 20))
        let alert = ClipboardDialog.alert(for: question)
        let words = Words(message: question.title, text: question.message, accept: "", cancel: "")
        let empty = Self.shapeWithEmptyBox(Self.alert(words, buttons: alert.buttons.map(\.title)))
        let shape = Self.shape(alert)
        #expect(shape.width == empty.width)
        #expect(shape.buttons == empty.buttons)
        #expect(Self.fillsTheRow(shape))
        let box = try #require(alert.accessoryView as? NSScrollView)
        let buttons = shape.buttons.reduce(NSRect.null) { $0.union($1) }
        #expect(box.frame.width == buttons.width)
    }
}
