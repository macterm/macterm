import AppKit

/// Outcome of a responder examining a key event.
enum KeyDisposition {
    /// Consume the event — no further responders, no system dispatch.
    case handled
    /// Pass through — the next responder gets a look, and if none handle it,
    /// the system dispatches normally.
    case passThrough
}

/// Something that can consume keyDown events before they reach the AppKit
/// responder chain. Order matters — earlier-registered responders get first
/// look.
@MainActor
protocol KeyResponder: AnyObject {
    func handle(_ event: NSEvent) -> KeyDisposition
}

/// Routes `NSEvent.keyDown` through an ordered list of responders. Installed
/// once via `NSEvent.addLocalMonitorForEvents`; each responder owns its own
/// slice of hotkeys.
@MainActor
final class KeyRouter {
    static let shared = KeyRouter()

    private var responders: [KeyResponder] = []
    private var keyMonitor: Any?
    private var flagsMonitor: Any?
    private var flagsHandlers: [(NSEvent) -> Void] = []
    private var keyObservers: [() -> Void] = []

    /// Start intercepting key events. Safe to call more than once — only the
    /// first call wires up the monitors.
    func install() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.keyObservers.forEach { $0() }
            if self?.dispatch(event) == true { return nil }
            // A text field takes its text from the input context too.
            (NSApp.keyWindow?.firstResponder as? NSView)?.inputContext?.takeOver()
            return event
        }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.flagsHandlers.forEach { $0(event) }
            return event
        }
    }

    /// Stop intercepting key events. Only tests call it: the app's router
    /// lives as long as the app.
    func uninstall() {
        for monitor in [keyMonitor, flagsMonitor].compactMap(\.self) {
            NSEvent.removeMonitor(monitor)
        }
        keyMonitor = nil
        flagsMonitor = nil
    }

    func register(_ responder: KeyResponder) {
        responders.append(responder)
    }

    /// Flags-changed events don't go through responders (they fire for
    /// every modifier press/release). Instead, interested parties subscribe
    /// here — currently only the tab-cycle commit.
    func registerFlagsHandler(_ handler: @escaping (NSEvent) -> Void) {
        flagsHandlers.append(handler)
    }

    /// Call `observer` at each key, before a responder can consume it. A
    /// monitor that another object installs later does not see a key that
    /// this router consumed.
    func registerKeyObserver(_ observer: @escaping () -> Void) {
        keyObservers.append(observer)
    }

    /// Gives `event` to the responders. True when one of them consumed it.
    func dispatch(_ event: NSEvent) -> Bool {
        // One owner per chord: a chord Carbon holds as a system-wide hot key
        // belongs to `GlobalHotkeys`, which will run its action from the
        // hot-key event. Yielding it here is what stops a global-flagged
        // binding firing twice while Macterm is frontmost. Consumed rather
        // than passed through, so the chord never reaches a terminal surface
        // and types instead.
        if GlobalHotkeys.shared.yieldsToCarbon(event) { return true }
        for responder in responders {
            switch responder.handle(event) {
            case .handled: return true
            case .passThrough: continue
            }
        }
        return false
    }
}

extension NSTextInputContext {
    /// Makes this context the current one. After a change of the key window,
    /// AppKit can keep the context of the old window for the first keys.
    /// `interpretKeyEvents` then gives their text to the old window's view,
    /// and both views type it.
    func takeOver(from current: NSTextInputContext? = .current) {
        guard current !== self else { return }
        activate()
    }
}
