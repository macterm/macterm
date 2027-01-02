import AppKit
import Carbon
import SwiftUI

/// The keys of one Keymaps row while it records, from behind its field.
///
/// `HotkeyCaptureState.recording` is the one state of a recording. The field
/// draws it, the key responders ask it, and this view reads it at each event.
/// `isCapturing` only installs the monitor. These end a recording: a chord, a
/// bare Delete, the clear badge, Escape, a press outside the field in the same
/// window, a window that is not the key window any more
/// (another window or app, or a closed Settings window), and a row that goes
/// away (another pane, a folded group, a search). A row that scrolls out of
/// view keeps its recording until the table gives its cell to another row.
struct HotkeyCaptureView: NSViewRepresentable {
    let binding: HotkeyBinding
    let isCapturing: Bool
    var state = HotkeyCaptureState.shared
    /// The part of the field that draws outside this view (the clear badge).
    var overhang: CGFloat = 0
    /// A bare Delete or Forward Delete: clear the row. A chord needs a
    /// modifier (`HotkeyRegistry.shortcutString`), so a bare key can never be
    /// a binding and is free to mean "no keybind".
    let onClear: () -> Void
    let onCapture: (String) -> Void

    func makeNSView(context _: Context) -> CaptureView {
        CaptureView()
    }

    func updateNSView(_ view: CaptureView, context _: Context) {
        // A table can give the view of a row to another row, in the window.
        if let old = view.parent, old.binding != binding { view.endRecording() }
        view.parent = self
        view.observes = isCapturing
    }

    static func dismantleNSView(_ view: CaptureView, coordinator _: ()) {
        view.observes = false
        view.endRecording()
    }

    final class CaptureView: NSView {
        fileprivate var parent: HotkeyCaptureView?
        private var monitor: Any?
        private var resignObserver: (any NSObjectProtocol)?

        /// Whether the event monitor and the window observer are in place.
        /// Each needs its paired removal, or it stays for the process
        /// lifetime.
        fileprivate var observes = false {
            didSet {
                guard observes != oldValue else { return }
                if observes { startObserving() } else { stopObserving() }
            }
        }

        private var isRecording: Bool {
            guard let parent else { return false }
            return parent.state.recording == parent.binding
        }

        /// The field in front owns every click.
        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        /// A view that leaves the window gets no more keys.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { endRecording() }
        }

        fileprivate func endRecording() {
            if isRecording { parent?.state.recording = nil }
        }

        private func startObserving() {
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
            ) { [weak self] event in
                guard let self, isRecording, event.window === window else { return event }
                return handle(event)
            }
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.endRecording() }
            }
        }

        private func stopObserving() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
        }

        /// Takes every key. A press goes on to its view: on another field it
        /// starts the recording of that field.
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let parent else { return event }
            guard event.type == .keyDown else {
                let field = bounds.insetBy(dx: -parent.overhang, dy: -parent.overhang)
                if !field.contains(convert(event.locationInWindow, from: nil)) { endRecording() }
                return event
            }
            let isBareDelete = [kVK_Delete, kVK_ForwardDelete].contains(Int(event.keyCode))
                && event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift])
            if Int(event.keyCode) == kVK_Escape {
                endRecording()
            } else if isBareDelete {
                endRecording()
                parent.onClear()
            } else if let shortcut = HotkeyRegistry.shortcutString(from: event) {
                endRecording()
                parent.onCapture(shortcut)
            }
            return nil
        }
    }
}
