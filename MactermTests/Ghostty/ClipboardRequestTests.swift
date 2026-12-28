import AppKit
import GhosttyKit
@testable import Macterm
import Testing

@MainActor
struct ClipboardRequestTests {
    /// The answers of a dialog that no user sees.
    @MainActor
    private final class FakeUser {
        var shown: [ClipboardQuestion] = []
        var allows = true

        func answer(_ question: ClipboardQuestion) -> Bool {
            shown.append(question)
            return allows
        }
    }

    @MainActor
    private final class Answers {
        var all: [Bool] = []
    }

    private func request(_ text: String = "ls\n", kind: ClipboardQuestion.Kind = .paste, into answers: Answers) -> ClipboardRequest {
        ClipboardRequest(.init(kind: kind, text: text)) { answers.all.append($0) }
    }

    /// Wait until the dialogs that were asked for had their turn.
    private func settle() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    // MARK: - Kinds

    @Test
    func each_request_of_libghostty_has_its_kind() {
        #expect(ClipboardQuestion.Kind(GHOSTTY_CLIPBOARD_REQUEST_PASTE) == .paste)
        #expect(ClipboardQuestion.Kind(GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ) == .read)
        #expect(ClipboardQuestion.Kind(GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ) == .read)
        #expect(ClipboardQuestion.Kind(GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE) == .write)
        #expect(ClipboardQuestion.Kind(GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE) == .write)
        #expect(ClipboardQuestion.Kind(GHOSTTY_CLIPBOARD_REQUEST_LIST) == nil)
    }

    @Test
    func the_text_says_which_question_it_is() {
        let paste = ClipboardQuestion(kind: .paste, text: "ls")
        #expect(paste.title == "Paste this text?")
        #expect(paste.message == "This text can run a command when you paste it.")
        #expect([paste.allowTitle, paste.denyTitle] == ["Paste", "Cancel"])

        let read = ClipboardQuestion(kind: .read, text: "secret")
        #expect(read.title == "Allow clipboard read?")
        #expect(read.message == "A terminal program wants to read this text from your clipboard.")
        #expect([read.allowTitle, read.denyTitle] == ["Allow", "Deny"])

        let write = ClipboardQuestion(kind: .write, text: "new")
        #expect(write.title == "Allow clipboard write?")
        #expect(write.message == "A terminal program wants to replace your clipboard with this text.")
    }

    /// The end of a long text is in the dialog too: it can be the line that
    /// does the harm.
    @Test
    func the_dialog_shows_the_whole_text() throws {
        let text = String(repeating: "echo hello\n", count: 500) + "rm -rf x\n"
        let alert = ClipboardDialog.alert(for: .init(kind: .paste, text: text))
        let box = try #require(alert.accessoryView as? NSScrollView)
        #expect((box.documentView as? NSTextView)?.string == text)
    }

    /// Return is the first button. A program can ask while the user types.
    @Test
    func return_pastes_but_refuses_a_program() {
        func buttons(_ kind: ClipboardQuestion.Kind) -> [String] {
            ClipboardDialog.alert(for: .init(kind: kind, text: "x")).buttons.map(\.title)
        }
        #expect(buttons(.paste) == ["Paste", "Cancel"])
        #expect(buttons(.read) == ["Deny", "Allow"])
        #expect(buttons(.write) == ["Deny", "Allow"])
    }

    // MARK: - Answers

    @Test(arguments: [true, false])
    func the_request_gets_the_answer_of_the_user(allows: Bool) async {
        let user = FakeUser()
        user.allows = allows
        let dialog = ClipboardDialog(show: user.answer)
        let answers = Answers()
        dialog.ask(request(into: answers))
        // libghostty is still in its callback here, so nothing shows yet.
        #expect(user.shown.isEmpty)
        #expect(answers.all.isEmpty)
        await settle()
        #expect(user.shown == [.init(kind: .paste, text: "ls\n")])
        #expect(answers.all == [allows])
    }

    @Test
    func a_request_during_a_dialog_gets_a_no() async {
        let user = FakeUser()
        let dialog = ClipboardDialog(show: user.answer)
        let first = Answers()
        let second = Answers()
        dialog.ask(request("first", kind: .read, into: first))
        dialog.ask(request("second", kind: .read, into: second))
        #expect(second.all == [false])
        await settle()
        #expect(user.shown.map(\.text) == ["first"])
        #expect(first.all == [true])

        // The dialog is free again.
        let third = Answers()
        dialog.ask(request("third", kind: .read, into: third))
        await settle()
        #expect(third.all == [true])
    }

    /// A closed pane answers No. Its dialog does not show, and the next
    /// request can ask.
    @Test
    func a_request_that_has_its_answer_shows_no_dialog() async {
        let user = FakeUser()
        let dialog = ClipboardDialog(show: user.answer)
        let answers = Answers()
        let closed = request(into: answers)
        dialog.ask(closed)
        closed.answer(false)
        await settle()
        #expect(user.shown.isEmpty)
        #expect(answers.all == [false])

        dialog.ask(request("next", into: answers))
        await settle()
        #expect(answers.all == [false, true])
    }

    /// The pane closes while its dialog is up: the late Yes does nothing.
    @Test
    func a_request_gets_one_answer() async {
        let answers = Answers()
        let open = request(into: answers)
        let dialog = ClipboardDialog { _ in
            open.answer(false)
            return true
        }
        dialog.ask(open)
        await settle()
        #expect(answers.all == [false])
        #expect(!open.isOpen)
    }

    // MARK: - Contents

    @Test
    func a_yes_gives_back_the_contents_that_the_user_saw() {
        let contents = ClipboardContents(
            items: [
                .init(mime: "image/png", data: Data([0x89, 0, 0xFF])),
                .init(mime: "text/plain", data: Data("ls\0x".utf8)),
                .init(mime: "text/html", data: Data()),
            ],
            available: ["text/plain", "image/png"]
        )
        var copy: ClipboardContents?
        contents.withConfirmedCompletion { complete in
            let c = complete.pointee
            #expect(c.confirmed)
            #expect(!c.remember)
            copy = ClipboardContents(ghostty_clipboard_confirm_s(
                contents: c.contents, contents_len: c.contents_len,
                available: c.available, available_len: c.available_len,
                name: nil, can_remember: false
            ))
        }
        #expect(copy == contents)
    }

    @Test
    func empty_contents_have_no_pointers() {
        ClipboardContents(items: []).withConfirmedCompletion { complete in
            #expect(complete.pointee.contents == nil)
            #expect(complete.pointee.available == nil)
        }
    }

    @Test
    func the_summary_is_the_text_or_the_type_of_each_item() {
        let image = ClipboardContents.Item(mime: "image/png", data: Data(count: 12))
        #expect(ClipboardContents(items: [image, .init(mime: "text/plain", data: Data("hi".utf8))]).summary == "hi")
        #expect(ClipboardContents(items: [image]).summary.hasPrefix("image/png ("))
    }

    /// The app gives the keys of a clipboard alert the button that refuses
    /// as the safe button (`AlertKeys`).
    @Test(arguments: [ClipboardQuestion.Kind.paste, .read, .write])
    func the_safe_button_refuses(_ kind: ClipboardQuestion.Kind) {
        let question = ClipboardQuestion(kind: kind, text: "x")
        let alert = ClipboardDialog.alert(for: question)
        #expect(ClipboardDialog.denyButton(of: alert, for: question).title == question.denyTitle)
    }
}
