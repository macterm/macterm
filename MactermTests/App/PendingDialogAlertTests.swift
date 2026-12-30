import AppKit
@testable import Macterm
import SwiftUI
import Testing

/// The keys of a notice of the app (`PendingDialogAlert`). Only a shown alert
/// has them, so the test shows it on a window off the screen with no alpha.
@MainActor
struct PendingDialogAlertTests {
    @Test(arguments: [(UInt16(36), "\r"), (UInt16(53), "\u{1b}")])
    func a_notice_closes_with_return_and_with_escape(keyCode: UInt16, characters: String) async throws {
        let state = TestModel.appState()
        let windowState = WindowState()
        state.registerWindow(windowState)
        let content = Color.clear.frame(width: 400, height: 300)
            .modifier(PendingDialogAlert(appState: state, windowID: windowState.id))
        let window = NSWindow(
            contentRect: .init(x: -20000, y: -20000, width: 400, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: content)
        window.orderFront(nil)
        defer {
            window.attachedSheet.map(window.endSheet)
            window.close()
        }

        state.presentLayoutError(verb: .save, message: "a\nb")
        for _ in 0 ..< 500 where window.attachedSheet == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let sheet = try #require(window.attachedSheet)
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: sheet.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode
        ))
        NSApp.sendEvent(event)
        for _ in 0 ..< 200 where state.pendingDialog != nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(state.pendingDialog == nil)
    }
}
