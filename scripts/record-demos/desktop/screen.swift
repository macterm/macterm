// What desktop/lib.sh reads from the screen, with no Apple Events:
//
//   screen windows   the windows on the screen, front to back, one a line:
//                    <pid>|<owner>|<layer>|<x>|<y>|<width>|<height>|<title>
//                    in points, top-left origin (CGEvent and System Events)
//   screen grants    accessibility=<0|1> screen=<0|1>: the grants of the
//                    process that runs this program (TCC asks the app that
//                    started it: the terminal of the take)
//   screen main      <scale> <width> <height> of the main display (the one
//                    with the menu bar, at 0,0): the screen that ffmpeg
//                    captures as "Capture screen 0". Its size is in points.
//
// lib.sh compiles it one time into the folder of the take.
import AppKit
import ApplicationServices
import CoreGraphics

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "windows":
    let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID)
        as? [[String: Any]] ?? []
    for window in windows {
        let pid = window[kCGWindowOwnerPID as String] as? Int ?? 0
        let owner = window[kCGWindowOwnerName as String] as? String ?? ""
        let layer = window[kCGWindowLayer as String] as? Int ?? 0
        let title = window[kCGWindowName as String] as? String ?? ""
        guard let bounds = window[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
        else { continue }
        print("\(pid)|\(owner)|\(layer)|\(Int(rect.minX))|\(Int(rect.minY))|\(Int(rect.width))|\(Int(rect.height))|\(title)")
    }
case "grants":
    let accessibility = AXIsProcessTrusted() ? 1 : 0
    let screen = CGPreflightScreenCaptureAccess() ? 1 : 0
    print("accessibility=\(accessibility) screen=\(screen)")
case "main":
    // NSScreen.screens.first is the display at 0,0. NSScreen.main is the
    // screen of the key window, which can be another one.
    guard let screen = NSScreen.screens.first else { exit(1) }
    print("\(Int(screen.backingScaleFactor)) \(Int(screen.frame.width)) \(Int(screen.frame.height))")
default:
    FileHandle.standardError.write(Data("usage: screen windows | grants | main\n".utf8))
    exit(2)
}
