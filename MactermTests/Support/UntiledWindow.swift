import AppKit

extension NSWindow {
    /// Keeps a tiling window manager off a test window that has a title bar
    /// and can resize (issue 1415). AeroSpace tiles a standard window, also a
    /// transparent window off the screen, and gives it the size of a tile: a
    /// pane of 950 points was 218 to 631 points wide, and the text wrapped
    /// again at each change. AeroSpace lets a dialog float, so the window
    /// keeps the size that the test gives it. The subrole and the disabled
    /// zoom button were measured together. A runner has no window manager.
    func keepOffTiling() {
        setAccessibilitySubrole(.dialog)
        standardWindowButton(.zoomButton)?.isEnabled = false
    }
}
