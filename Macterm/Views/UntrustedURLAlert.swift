import AppKit

/// The alerts that carry out an `UntrustedURL` decision: a confirmation before
/// a custom scheme reaches its handler, and the notice for a refused target.
/// Both show the target through `UntrustedURL.displayString`, never the raw
/// string. Ported from upstream Ghostty's `UntrustedURLAlert`.
@MainActor
enum UntrustedURLAlert {
    static func presentConfirmation(for url: URL, displayString: String, in window: NSWindow?) {
        let opener = NSWorkspace.shared
        let handler = opener.urlForApplication(toOpen: url)?.deletingPathExtension().lastPathComponent
        present(keys(of: confirmation(handler: handler, displayString: displayString), opens: true), in: window) { response in
            // Cancel is deliberately the default button.
            guard response == .alertSecondButtonReturn else { return }
            opener.open(url)
        }
    }

    /// The confirmation before a link opens in `handler`, or in the default
    /// application when it is nil.
    static func confirmation(handler: String?, displayString: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.icon = NSImage(named: NSImage.cautionName)
        alert.messageText = String(localized: "Open Link from Terminal Output?")
        alert.informativeText = if let handler {
            String(localized: "This link opens in \u{201C}\(handler)\u{201D}. Continue only if you know and trust the destination.")
        } else {
            String(localized: "This link opens in the default application. Continue only if you know and trust the destination.")
        }
        alert.addButton(withTitle: String(localized: "Cancel"))
        alert.addButton(withTitle: String(localized: "Open Link"))
        setTextBox(displayString, in: alert)
        return alert
    }

    static func presentBlock(reason: UntrustedURL.DenialReason, displayString: String, in window: NSWindow?) {
        present(keys(of: block(reason: reason, displayString: displayString), opens: false), in: window) { response in
            // A blocked target never reaches Launch Services. Copying the
            // shown, sanitized value is a deliberate way forward without a
            // one-click bypass of the policy.
            guard response == .alertSecondButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(displayString, forType: .string)
        }
    }

    /// The notice for a refused link.
    static func block(reason: UntrustedURL.DenialReason, displayString: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.icon = NSImage(named: NSImage.cautionName)
        alert.messageText = String(localized: "\(appDisplayName) Blocked This Link")
        alert.informativeText = reason.message
        alert.addButton(withTitle: String(localized: "OK"))
        alert.addButton(withTitle: String(localized: "Copy Link"))
        setTextBox(displayString, in: alert)
        return alert
    }

    /// The keys of a link alert. The safe button is the first button: Cancel,
    /// or OK. When the second button `opens` the link, no key presses it.
    static func keys(of alert: NSAlert, opens: Bool) -> AlertKeys {
        AlertKeys(alert, safe: alert.buttons[0], guarded: opens ? [alert.buttons[1]] : [])
    }

    /// A sheet on the window of the pane whose link was clicked, else a modal.
    /// A modal in an inactive app never comes forward, so the app is
    /// activated for it first — forced, since cooperative activation is
    /// refused silently (see `MacosHidden.activateForWindowRequest`).
    private static func present(
        _ keys: AlertKeys,
        in window: NSWindow?,
        completion: @escaping (NSApplication.ModalResponse) -> Void
    ) {
        if let window = window ?? NSApp.keyWindow {
            keys.beginSheet(for: window, completion: completion)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            completion(keys.runModal())
        }
    }

    /// Untrusted text in a selectable, scrollable monospaced box, so a long
    /// one is shown whole rather than truncated where the deception could hide.
    /// The box is as wide as the alert's buttons (`AlertColumns`), so the
    /// alert keeps its normal width and button row. The text wraps, and the
    /// box scrolls. It opens at the top, so the first lines show
    /// (`AlertTextView`, issue 1310). Call it after the buttons are added.
    static func setTextBox(_ text: String, in alert: NSAlert) {
        AlertColumns.setAccessory(of: alert) { textBox(text, width: $0.buttons.width) }
        // The text has the keys before the alert shows, so AppKit does not
        // move the box (`AlertTextView`).
        alert.window.makeFirstResponder((alert.accessoryView as? NSScrollView)?.documentView)
    }

    private static func textBox(_ text: String, width: CGFloat) -> NSScrollView {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: 120))
        scrollView.borderType = .bezelBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        let textView = AlertTextView(frame: scrollView.contentView.bounds)
        // A legacy scroller takes width from the clip: the text follows it.
        textView.autoresizingMask = [.width]
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.string = text
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: scrollView.contentSize.width,
            height: .greatestFiniteMagnitude
        )
        scrollView.documentView = textView
        return scrollView
    }
}

/// The text of an alert's text box. It is not a key view, and it has the
/// keys before the alert shows (`UntrustedURLAlert.setTextBox`).
///
/// When an alert shows, AppKit gives the first key view the keys, and
/// scrolls the box to the center of that view: the box opened in the middle
/// of a long text (issue 1310). The cursor at the start, or a button as the
/// window's `initialFirstResponder`, did not stop it (measured on macOS
/// 27.3, with `runModal`, as a sheet and with a window in front). A text
/// that is not a key view, and has the keys already, stays at the top. With
/// keyboard navigation off, the keys scroll it (Page Down) and select it
/// (Command-A) at once. With keyboard navigation on, the safe button has
/// the first focus (`AlertKeys`), and a Tab moves the focus into the box,
/// with no focus ring.
final class AlertTextView: NSTextView {
    override var canBecomeKeyView: Bool { false }
}
