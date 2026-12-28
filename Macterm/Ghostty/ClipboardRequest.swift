import AppKit
import GhosttyKit

/// What a clipboard dialog asks, and the text that it shows.
struct ClipboardQuestion: Equatable {
    enum Kind: Equatable {
        /// The user pastes text that can run a command
        /// (`clipboard-paste-protection`).
        case paste
        /// A program wants the contents of the clipboard
        /// (`clipboard-read = ask`).
        case read
        /// A program wants to replace the contents of the clipboard
        /// (`clipboard-write = ask`).
        case write

        /// nil for a request that libghostty never asks about.
        init?(_ request: ghostty_clipboard_request_e) {
            switch request {
            case GHOSTTY_CLIPBOARD_REQUEST_PASTE: self = .paste
            case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ,
                 GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ: self = .read
            case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE,
                 GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE: self = .write
            default: return nil
            }
        }
    }

    let kind: Kind
    let text: String

    var title: String {
        switch kind {
        case .paste: String(localized: "Paste this text?")
        case .read: String(localized: "Allow clipboard read?")
        case .write: String(localized: "Allow clipboard write?")
        }
    }

    var message: String {
        switch kind {
        case .paste: String(localized: "This text can run a command when you paste it.")
        case .read: String(localized: "A terminal program wants to read this text from your clipboard.")
        case .write: String(localized: "A terminal program wants to replace your clipboard with this text.")
        }
    }

    /// Whether Return says Yes. The user asked for the paste. A program asks
    /// at any time, also while the user types, so there Return says No.
    var allowsByDefault: Bool { kind == .paste }

    var allowTitle: String {
        kind == .paste
            ? String(localized: "Paste")
            : String(localized: "Allow", comment: "Button of a permission alert")
    }

    var denyTitle: String {
        kind == .paste
            ? String(localized: "Cancel")
            : String(localized: "Deny", comment: "Button of a permission alert")
    }
}

/// A clipboard request that waits for the user. It gets one answer: the
/// first. libghostty keeps the memory of a request until its answer.
@MainActor
final class ClipboardRequest {
    let question: ClipboardQuestion
    private var finish: ((Bool) -> Void)?

    init(_ question: ClipboardQuestion, finish: @escaping (Bool) -> Void) {
        self.question = question
        self.finish = finish
    }

    var isOpen: Bool { finish != nil }

    func answer(_ allowed: Bool) {
        let finish = finish
        self.finish = nil
        finish?(allowed)
    }
}

/// Asks the user about the clipboard requests, one at a time.
@MainActor
final class ClipboardDialog {
    static let shared = ClipboardDialog()

    private let show: @MainActor (ClipboardQuestion) -> Bool
    private(set) var isAsking = false

    init(show: @escaping @MainActor (ClipboardQuestion) -> Bool = ClipboardDialog.runAlert) {
        self.show = show
    }

    /// Show the dialog in a later turn of the main queue, because the alert
    /// runs the main loop and libghostty is still in its callback. While one
    /// dialog is up, the answer to each other request is No: a program in a
    /// loop must not stack dialogs. A request that got its answer before its
    /// turn (its pane closed) shows no dialog.
    func ask(_ request: ClipboardRequest) {
        guard !isAsking else {
            request.answer(false)
            return
        }
        isAsking = true
        DispatchQueue.main.async {
            defer { self.isAsking = false }
            guard request.isOpen else { return }
            request.answer(self.show(request.question))
        }
    }

    private static func runAlert(_ question: ClipboardQuestion) -> Bool {
        let alert = alert(for: question)
        let response = keys(of: alert, for: question).runModal()
        return response == (question.allowsByDefault ? .alertFirstButtonReturn : .alertSecondButtonReturn)
    }

    /// The keys of a clipboard alert. The safe button refuses: Cancel for a
    /// paste, Deny for a program. A paste guards nothing, because the user
    /// asked for it and Return pastes. A program's alert guards Allow.
    static func keys(of alert: NSAlert, for question: ClipboardQuestion) -> AlertKeys {
        let (allow, deny) = question.allowsByDefault
            ? (alert.buttons[0], alert.buttons[1])
            : (alert.buttons[1], alert.buttons[0])
        return AlertKeys(alert, safe: deny, guarded: question.allowsByDefault ? [] : [allow])
    }

    /// The whole text is in a box that scrolls: a cut text could hide the
    /// line that does the harm.
    static func alert(for question: ClipboardQuestion) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = question.title
        alert.informativeText = question.message
        let titles = [question.allowTitle, question.denyTitle]
        for title in question.allowsByDefault ? titles : titles.reversed() {
            alert.addButton(withTitle: title)
        }
        UntrustedURLAlert.setTextBox(question.text, in: alert)
        return alert
    }
}

/// The contents of a clipboard request, copied from the memory of libghostty,
/// which is valid only during the callback. A Yes gives libghostty the
/// contents that the user saw, not the clipboard of that later moment.
struct ClipboardContents: Equatable {
    struct Item: Equatable {
        let mime: String
        let data: Data
    }

    let items: [Item]
    let available: [String]

    init(items: [Item], available: [String] = []) {
        self.items = items
        self.available = available
    }

    init(_ confirm: ghostty_clipboard_confirm_s) {
        items = UnsafeBufferPointer(start: confirm.contents, count: confirm.contents == nil ? 0 : confirm.contents_len)
            .map { Item(mime: String(cString: $0.mime), data: Data(bytes: $0.data, count: $0.len)) }
        available = UnsafeBufferPointer(start: confirm.available, count: confirm.available == nil ? 0 : confirm.available_len)
            .map { String(cString: $0) }
    }

    var text: String? {
        items.first { $0.mime.hasPrefix("text/") }.map { String(decoding: $0.data, as: UTF8.self) }
    }

    /// The text, or the type and the size of each item when there is none.
    var summary: String {
        text ?? items.map { "\($0.mime) (\($0.data.count.formatted(.byteCount(style: .file))))" }.joined(separator: "\n")
    }

    /// Run `body` with a confirmed completion of these contents. Its pointers
    /// are valid only in `body`.
    func withConfirmedCompletion(_ body: (UnsafePointer<ghostty_clipboard_complete_s>) -> Void) {
        var copies: [UnsafeMutableRawPointer] = []
        defer { copies.forEach { $0.deallocate() } }
        /// Each copy ends with a NUL that its length does not count.
        func copy(_ bytes: Data) -> UnsafePointer<CChar> {
            let pointer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count + 1, alignment: 1)
            pointer.copyBytes(from: bytes)
            pointer[bytes.count] = 0
            let base = pointer.baseAddress.unsafelyUnwrapped
            copies.append(base)
            return UnsafePointer(base.assumingMemoryBound(to: CChar.self))
        }
        let contents = items.map {
            ghostty_clipboard_content_s(mime: copy(Data($0.mime.utf8)), data: copy($0.data), len: $0.data.count)
        }
        let mimes = available.map { copy(Data($0.utf8)) }
        contents.withUnsafeBufferPointer { contentsBuffer in
            mimes.withUnsafeBufferPointer { mimesBuffer in
                var complete = ghostty_clipboard_complete_s(
                    contents: contentsBuffer.isEmpty ? nil : contentsBuffer.baseAddress,
                    contents_len: contentsBuffer.count,
                    available: mimesBuffer.isEmpty ? nil : mimesBuffer.baseAddress,
                    available_len: mimesBuffer.count,
                    confirmed: true,
                    remember: false
                )
                body(&complete)
            }
        }
    }
}
