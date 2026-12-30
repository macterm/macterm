import SwiftUI

/// The number of a card, which rolls to its new value (Ethan, issue 1372).
/// Every number card uses it: the system cards and each stat of an extension
/// card. A list row does not.
///
/// It rolls only to a text of the same shape (`StatNumber.shape`), because
/// SwiftUI draws a sign or a unit on the digits while it moves to its new
/// place (UI review 1413). A text of another shape (9 % to 10 %, kB/s to
/// MB/s) is a new view. The old text fades out, then the new one fades in,
/// in the time of a roll. A switch next to numbers that roll looked like a
/// glitch (issue 1475). A fade moves no glyph. A first value, a text with no number
/// and a view that shows for the first time only switch. `SystemSampler` and
/// `ExtensionCardRuns` turn the animation off for the first values after a
/// time when the card did not show, and `SystemSampler` also for the first
/// number after a read that gave none, such as from a lost host. Give the
/// text monospaced digits, so that it keeps its place.
struct RollingNumberText: View {
    let text: String
    /// The value of `text`, which gives the direction. Nil for a text with
    /// no number.
    let value: Double?

    init(_ text: String, value: Double?) {
        self.text = text
        self.value = value
    }

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion
    @Environment(\.numberRollDuration)
    private var duration
    /// Whether the text that shows has a number: only a number fades to a
    /// number of another shape.
    @State private var hadNumber = false

    var body: some View {
        let motion = reduceMotion ? nil : Animation.easeOut(duration: NumberRoll.naturalDuration)
            .speed(NumberRoll.naturalDuration / duration)
        let shape = StatNumber.shape(of: text)
        let fades = motion != nil && value != nil && hadNumber
        // One place for the old and the new text while they fade, so that a
        // stack around it does not put them one after the other.
        ZStack(alignment: .leading) {
            // The text is made here, not by the caller: a view that fades out
            // then keeps its own old text, and does not roll to the new one.
            Text(verbatim: text)
                .contentTransition(.numericText(value: value ?? 0))
                .animation(value == nil ? nil : motion, value: text)
                // A text of another shape is a new view, so it has no old
                // value to roll from.
                .id(shape)
                .transition(fades ? Self.fade(in: duration) : .identity)
        }
        .animation(fades ? motion : nil, value: shape)
        .onAppear { hadNumber = value != nil }
        .onChange(of: value != nil) { _, hasNumber in hadNumber = hasNumber }
    }

    /// The old text fades out in the first half of `time`, and the new text
    /// fades in during the second half. The two texts never show at once: a
    /// cross-fade drew them over each other for half a second, which looked
    /// busy (issue 1475).
    static func fade(in time: Double) -> AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: time / 2).delay(time / 2)),
            removal: .opacity.animation(.easeIn(duration: time / 2))
        )
    }
}

enum NumberRoll {
    /// The time of the roll of `.numericText` at speed 1. SwiftUI ignores
    /// the duration of the animation, and only its speed counts (measured on
    /// macOS 27).
    static let naturalDuration = 0.93
}

extension EnvironmentValues {
    /// The time that a number takes to roll: the system's own time (Ethan,
    /// issue 1475: the roll of 0.3 s was so fast that it looked like a
    /// glitch). It ends before the next value of the CPU and Network cards,
    /// which comes each 2 s. A test sets its own time.
    @Entry var numberRollDuration: Double = NumberRoll.naturalDuration
}

/// The number in the text of a stat, which an extension writes as it likes.
enum StatNumber {
    private static let scales: [Character: Double] = ["k": 1e3, "K": 1e3, "M": 1e6, "G": 1e9, "T": 1e12]

    /// The first number of `text`, or nil when it has none. It gives the
    /// direction of a roll, and nil means no roll. Commas group digits
    /// ("1,284"), and a scale after the number counts ("1.2k", "512 MB").
    static func value(in text: String) -> Double? {
        guard let start = text.firstIndex(where: isDigit) else { return nil }
        var digits = ""
        var end = start
        while end < text.endIndex {
            if isDigit(text[end]) {
                digits.append(text[end])
            } else if text[end] == ".", !digits.contains(".") {
                digits += "."
            } else if text[end] != "," {
                break
            }
            end = text.index(after: end)
        }
        guard let number = Double(digits.hasSuffix(".") ? String(digits.dropLast()) : digits) else { return nil }
        // The hyphen of "build-9" is not a minus.
        let before = text[..<start]
        let isNegative = before.last.map { $0 == "-" || $0 == "\u{2212}" } ?? false
            && before.dropLast().last.map { $0.isASCII && $0.isLetter } != true
        let scale = text[end...].first { $0 != " " }.flatMap { scales[$0] } ?? 1
        return (isNegative ? -number : number) * scale
    }

    /// The text with each digit as "0". Two texts of one shape have their
    /// digits, sign and unit at the same places: "12 %" and "47 %" have one
    /// shape, "99 %" and "100 %" have two. All texts with only digits have
    /// one shape, because no other character can be in the way.
    static func shape(of text: String) -> String {
        if !text.isEmpty, text.allSatisfy(isDigit) { return "0" }
        return String(text.map { isDigit($0) ? "0" : $0 })
    }

    /// An ASCII digit only: "一" is also a whole number to `Character`, and
    /// it is in usual Chinese words.
    private static func isDigit(_ character: Character) -> Bool {
        character.isASCII && character.isNumber
    }
}
