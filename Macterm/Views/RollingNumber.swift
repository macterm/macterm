import SwiftUI

/// The number of a card, which rolls to its new value (Ethan, issue 1372).
/// Every number card uses it: the system cards and each stat of an extension
/// card. A list row does not.
///
/// It rolls only from a number to a number. A first value, a text with no
/// number and a view that shows for the first time only switch.
/// `SystemSampler` turns the animation off for the values that it shows
/// after a time with no visible card.
private struct RollingNumber: ViewModifier {
    let text: String
    /// The value of `text`, which gives the direction. Nil for a text with
    /// no number.
    let value: Double?

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.numberRollDuration)
    private var duration

    func body(content: Content) -> some View {
        content
            .contentTransition(.numericText(value: value ?? 0))
            .animation(value == nil || reduceMotion ? nil : .easeOut(duration: duration), value: text)
            // The first number after a text with no number is a new view,
            // so it has no old value to roll from.
            .id(value != nil)
    }
}

extension View {
    /// Rolls this text, which draws `text`, when its number changes. Give
    /// the text monospaced digits, so that it keeps its place.
    func rollingNumber(_ text: String, value: Double?) -> some View {
        modifier(RollingNumber(text: text, value: value))
    }
}

extension EnvironmentValues {
    /// The time that a number takes to roll. A test makes it longer, so that
    /// a busy runner still sees the number part of the way.
    @Entry var numberRollDuration: Double = 0.3
}

/// The number in the text of a stat, which an extension writes as it likes.
enum StatNumber {
    private static let scales: [Character: Double] = ["k": 1e3, "K": 1e3, "M": 1e6, "G": 1e9, "T": 1e12]

    /// The first number of `text`, or nil when it has none. It is only the
    /// direction of a roll. Commas group digits ("1,284"), and a scale after
    /// the number counts ("1.2k", "512 MB").
    static func value(in text: String) -> Double? {
        guard let start = text.firstIndex(where: \.isWholeNumber) else { return nil }
        var digits = ""
        var end = start
        while end < text.endIndex {
            if let digit = text[end].wholeNumberValue {
                digits += String(digit)
            } else if text[end] == ".", !digits.contains(".") {
                digits += "."
            } else if text[end] != "," {
                break
            }
            end = text.index(after: end)
        }
        guard let number = Double(digits.hasSuffix(".") ? String(digits.dropLast()) : digits) else { return nil }
        let isNegative = text[..<start].last.map { $0 == "-" || $0 == "\u{2212}" } ?? false
        let scale = text[end...].first { $0 != " " }.flatMap { scales[$0] } ?? 1
        return (isNegative ? -number : number) * scale
    }
}
