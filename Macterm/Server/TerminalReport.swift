import Foundation

/// The input that a terminal writes by itself, told apart from what the user
/// typed. libghostty gives both on one callback.
enum TerminalReport {
    /// Whether `data` starts with a report of the terminal, by its kind:
    /// focus; mouse (X10, SGR, urxvt); a reply with a private marker; the
    /// place of the cursor, a status, a size and a mode; OSC, DCS and APC
    /// replies
    /// (Option and one key has no more).
    static func answers(_ data: Data) -> Bool {
        text(data).prefixMatch(of: report) != nil
    }

    /// Whether `data` starts with a mouse report. The user made it, so it
    /// keeps its place behind the keys.
    static func isMouse(_ data: Data) -> Bool {
        text(data).prefixMatch(of: mouse) != nil
    }

    /// Whether `data` starts with the release of a key (kitty keyboard). It
    /// belongs to a key, so it keeps its place behind the press.
    static func releasesKey(_ data: Data) -> Bool {
        text(data).prefixMatch(of: release) != nil
    }

    private static func text(_ data: Data) -> String {
        String(decoding: data.prefix(64), as: UTF8.self)
    }

    nonisolated(unsafe) private static let report = /\e(?:\[(?:[IOM]|[<=>?]|[0-9;]*(?:[MRnt]|\$y))|[\]P_].)/
    nonisolated(unsafe) private static let mouse = /\e\[(?:[M<]|[0-9;]*M)/
    nonisolated(unsafe) private static let release = /\e\[[0-9:;]*:3[A-Zu~]/
}
