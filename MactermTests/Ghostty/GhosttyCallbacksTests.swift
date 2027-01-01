import AppKit
import GhosttyKit
@testable import Macterm
import Testing

/// Covers the pasteboard resolver that backs Cmd+V / context-menu paste —
/// specifically the image branch that lets a raw clipboard image (a screenshot,
/// "Copy Image") paste into a TUI as a temp-file path. Each test drives a
/// private, uniquely named `NSPasteboard` so it never touches the real
/// system clipboard or races with other tests.
@MainActor
struct GhosttyCallbacksTests {
    /// A fresh, isolated pasteboard for one test. Released on deinit.
    private func makePasteboard() -> NSPasteboard {
        let pb = NSPasteboard(name: NSPasteboard.Name("macterm.test.\(UUID().uuidString)"))
        pb.clearContents()
        return pb
    }

    /// A real 4×4 PNG, encoded the way the system would put one on the clipboard.
    private func samplePNG() -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        image.unlockFocus()
        let tiff = image.tiffRepresentation!
        return NSBitmapImageRep(data: tiff)!.representation(using: .png, properties: [:])!
    }

    /// A real 4×4 TIFF, for exercising the `.tiff`→PNG normalization path.
    private func sampleTIFF() -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.blue.setFill()
        NSRect(x: 0, y: 0, width: 4, height: 4).fill()
        image.unlockFocus()
        return image.tiffRepresentation!
    }

    @Test
    func plainText_returnsTheString() {
        let pb = makePasteboard()
        pb.declareTypes([.string], owner: nil)
        pb.setString("hello world", forType: .string)

        #expect(GhosttyCallbacks.readPasteboardText(from: pb) == "hello world")
    }

    @Test
    func emptyPasteboard_returnsNil() {
        let pb = makePasteboard()
        #expect(GhosttyCallbacks.readPasteboardText(from: pb) == nil)
        #expect(GhosttyCallbacks.hasPasteboardContent(in: pb) == false)
    }

    @Test
    func image_pastesPathToARealPNGFile() throws {
        let pb = makePasteboard()
        pb.declareTypes([.png], owner: nil)
        pb.setData(samplePNG(), forType: .png)

        let resolved = try #require(GhosttyCallbacks.readPasteboardText(from: pb))
        // The pasted text is a shell-escaped path; unescape spaces to hit disk.
        let path = resolved.replacingOccurrences(of: "\\", with: "")

        #expect(path.hasSuffix(".png"))
        #expect(path.contains("macterm-paste"))
        #expect(FileManager.default.fileExists(atPath: path))
        // The written file must be a decodable image, not just any bytes.
        #expect(NSImage(contentsOfFile: path) != nil)

        try? FileManager.default.removeItem(atPath: path)
    }

    @Test
    func tiffOnly_isNormalizedToAPNGFile() throws {
        let pb = makePasteboard()
        // Put a genuine TIFF (no .png type) on the board.
        pb.declareTypes([.tiff], owner: nil)
        pb.setData(sampleTIFF(), forType: .tiff)

        let resolved = try #require(GhosttyCallbacks.readPasteboardText(from: pb))
        let path = resolved.replacingOccurrences(of: "\\", with: "")

        #expect(path.hasSuffix(".png"))
        #expect(NSImage(contentsOfFile: path) != nil)

        try? FileManager.default.removeItem(atPath: path)
    }

    @Test
    func text_takesPrecedenceOverImage() {
        let pb = makePasteboard()
        pb.declareTypes([.string, .png], owner: nil)
        pb.setString("real text", forType: .string)
        pb.setData(samplePNG(), forType: .png)

        // Text wins, so normal copy/paste is never rerouted through a temp file.
        #expect(GhosttyCallbacks.readPasteboardText(from: pb) == "real text")
    }

    @Test
    func hasPasteboardContent_isSideEffectFreeForImages() {
        let pb = makePasteboard()
        pb.declareTypes([.png], owner: nil)
        pb.setData(samplePNG(), forType: .png)

        // Reports content present without writing a temp PNG (unlike the resolver).
        #expect(GhosttyCallbacks.hasPasteboardContent(in: pb) == true)
        #expect(GhosttyCallbacks.imagePasteboardPath(pb) != nil)
    }

    // MARK: - GHOSTTY_ACTION_OPEN_URL target resolution

    @Test
    func openTarget_schemeURLsPassThrough() {
        let url = GhosttyCallbacks.resolvedOpenTarget("https://example.com/a?b=c")
        #expect(url.scheme == "https")
        #expect(url.absoluteString == "https://example.com/a?b=c")
    }

    @Test
    func openTarget_plainPathsBecomeFileURLs() {
        // `write_scrollback_file:open` hands over a bare temp path; a
        // schemeless URL(string:) of it would be unopenable (ghostty#8763).
        let url = GhosttyCallbacks.resolvedOpenTarget("/tmp/foo/history.txt")
        #expect(url.isFileURL)
        #expect(url.path == "/tmp/foo/history.txt")
    }

    @Test
    func openTarget_tildeExpands() {
        let url = GhosttyCallbacks.resolvedOpenTarget("~/notes.txt")
        #expect(url.isFileURL)
        #expect(url.path == NSHomeDirectory() + "/notes.txt")
    }

    // MARK: - GHOSTTY_ACTION_TOGGLE_FULLSCREEN

    /// The chords the handler answers, read off ghostty's real defaults: ⌃⌘F
    /// is the trigger ghostty reports for `toggle_fullscreen` on macOS (the
    /// last one it defines), and ⌘↩ is bound as well. A GhosttyKit bump that
    /// moves either fails here instead of leaving a documented shortcut dead.
    @Test
    func toggleFullscreen_defaultChordsAreControlCommandFAndCommandReturn() throws {
        let config = try #require(ghostty_config_new())
        defer { ghostty_config_free(config) }
        ghostty_config_finalize(config)

        let action = "toggle_fullscreen"
        let trigger = ghostty_config_trigger(config, action, UInt(action.utf8.count))
        #expect(trigger.tag == GHOSTTY_TRIGGER_UNICODE)
        #expect(trigger.key.unicode == ("f" as Unicode.Scalar).value)
        #expect(trigger.mods.rawValue == GHOSTTY_MODS_SUPER.rawValue | GHOSTTY_MODS_CTRL.rawValue)

        var commandReturn = ghostty_input_key_s()
        commandReturn.action = GHOSTTY_ACTION_PRESS
        commandReturn.keycode = 36 // kVK_Return
        commandReturn.mods = GHOSTTY_MODS_SUPER
        #expect(ghostty_config_key_is_binding(config, commandReturn))
    }

    #if DEBUG
    /// The keybind asks in its own key press. A turn later, the next key is
    /// in the shell already (UI review 1489).
    @Test
    func prompt_surface_title_asks_before_the_key_press_ends() throws {
        let (view, window) = try manualSurface()
        defer {
            view.destroySurface()
            window.close()
        }
        var asked = false
        view.onPromptTitle = { asked = true }
        view.sendBindingAction("prompt_surface_title")
        #expect(asked)
    }

    /// A window that counts the requests and never goes to full screen.
    private final class CountingWindow: NSWindow {
        var toggles = 0
        override func toggleFullScreen(_: Any?) {
            toggles += 1
        }
    }

    /// ghostty runs the keybind again for each repeat of a held chord. The
    /// window then went in and out of full screen (UI review 1548).
    @Test
    func a_held_full_screen_chord_toggles_one_time() async throws {
        let (view, window) = try manualSurface()
        defer {
            view.destroySurface()
            window.close()
        }
        func event(_ type: NSEvent.EventType, isRepeat: Bool = false) throws -> NSEvent {
            try #require(type == .keyDown
                ? NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [.command, .control], timestamp: 0, windowNumber: 0, context: nil,
                    characters: "f", charactersIgnoringModifiers: "f", isARepeat: isRepeat, keyCode: 3
                )
                : NSEvent.otherEvent(
                    with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                    subtype: 0, data1: 0, data2: 0
                ))
        }
        /// Makes `event` the current event of the app, as in its key press.
        func take(_ event: NSEvent) {
            NSApp.postEvent(event, atStart: true)
            _ = NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true)
        }
        try take(event(.keyDown))
        view.sendBindingAction("toggle_fullscreen")
        for _ in 0 ..< 3 {
            try take(event(.keyDown, isRepeat: true))
            #expect(NSApp.currentEvent?.type == .keyDown)
            view.sendBindingAction("toggle_fullscreen")
        }
        // No other test sees a held key.
        try take(event(.applicationDefined))
        try await Task.sleep(for: .milliseconds(50))
        #expect(window.toggles == 1)
    }

    private func manualSurface() throws -> (GhosttyTerminalNSView, CountingWindow) {
        let view = GhosttyTerminalNSView(paneID: UUID(), workingDirectory: "/tmp", sessionName: "callbacks-test")
        view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        view.holdSurfaceCreation()
        let window = CountingWindow(
            contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = view
        try #require(view.makeManualSurfaceForTesting(callbacks: true))
        return (view, window)
    }
    #endif
}
