import Foundation

/// Whether the output of a pane ends after text on a line, as a question or a
/// prompt does, or at the start of a line. It skips escape sequences, which
/// draw nothing, and reads the column of a cursor move (a snapshot ends with
/// one). It is a guess for `PaneSession.seemsToRead`, not a terminal.
struct OutputLine {
    private enum Place {
        case text
        /// After ESC.
        case escape
        /// After ESC and an intermediate byte (a charset): one more byte.
        case designation
        /// In a CSI sequence, with its parameters.
        case control([UInt8])
        /// In an OSC, DCS, APC, PM or SOS string, until BEL or ST.
        case string
    }

    private(set) var hasText = false
    private var place = Place.text

    mutating func add(_ data: Data) {
        for byte in data {
            switch place {
            case .text: text(byte)
            case .escape: escape(byte)
            case .designation: place = .text
            case let .control(parameters): control(byte, parameters)
            case .string:
                if byte == 0x07 { place = .text } else if byte == 0x1B { place = .escape }
            }
        }
    }

    private mutating func text(_ byte: UInt8) {
        switch byte {
        case 0x1B: place = .escape
        case 0x0A,
             0x0D: hasText = false
        case 0x20 ... 0x7E,
             0x80...: hasText = true
        default: break
        }
    }

    private mutating func escape(_ byte: UInt8) {
        switch byte {
        case UInt8(ascii: "["): place = .control([])
        case UInt8(ascii: "]"),
             UInt8(ascii: "P"),
             UInt8(ascii: "X"),
             UInt8(ascii: "^"),
             UInt8(ascii: "_"): place = .string
        case 0x20 ... 0x2F: place = .designation
        default: place = .text
        }
    }

    private mutating func control(_ byte: UInt8, _ parameters: [UInt8]) {
        guard (0x40 ... 0x7E).contains(byte) else {
            // A sequence this long is not one.
            place = parameters.count < 64 ? .control(parameters + [byte]) : .text
            return
        }
        place = .text
        let numbers = String(decoding: parameters, as: UTF8.self).split(separator: ";", omittingEmptySubsequences: false)
        switch byte {
        case UInt8(ascii: "H"),
             UInt8(ascii: "f"): hasText = numbers.count > 1 && (Int(numbers[1]) ?? 1) > 1
        case UInt8(ascii: "G"): hasText = (numbers.first.flatMap { Int($0) } ?? 1) > 1
        default: break
        }
    }
}
