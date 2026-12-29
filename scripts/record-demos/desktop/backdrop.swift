// backdrop.swift: a plain window behind a take window, so that a see-through
// window shows no wallpaper and nothing private.
//
//   backdrop <x> <y> <width> <height>    points, from the top left of the
//                                        main screen
//
// It stays below each normal window and takes no focus and no click. It
// stops when its process gets a signal.
import AppKit

let args = CommandLine.arguments.dropFirst().compactMap { Double($0) }
guard args.count == 4, let screen = NSScreen.screens.first else {
    FileHandle.standardError.write(Data("usage: backdrop <x> <y> <width> <height>\n".utf8))
    exit(2)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

let frame = NSRect(x: args[0], y: screen.frame.height - args[1] - args[3], width: args[2], height: args[3])
let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
window.ignoresMouseEvents = true
window.hasShadow = false

let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
let gradient = CAGradientLayer()
gradient.colors = [
    NSColor(srgbRed: 0.24, green: 0.36, blue: 0.52, alpha: 1).cgColor,
    NSColor(srgbRed: 0.42, green: 0.30, blue: 0.46, alpha: 1).cgColor,
]
gradient.startPoint = CGPoint(x: 0, y: 1)
gradient.endPoint = CGPoint(x: 1, y: 0)
view.layer = gradient
view.wantsLayer = true
window.contentView = view
window.orderFrontRegardless()
app.run()
