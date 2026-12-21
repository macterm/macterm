import CoreText
import Foundation

/// The font families of the Font menu of Settings → Appearance → Terminal:
/// the monospaced families of the Mac, one row for each family.
///
/// libghostty finds a `font-family` by its family name through CoreText, so
/// these names are the values of the setting. JetBrains Mono, libghostty's
/// built-in font, is not in the list: the menu has its own row for it, and an
/// installed copy is the same font.
struct TerminalFontCatalog: Equatable {
    struct Family: Equatable {
        /// The value of `font-family`.
        let name: String
        /// A regular member of the family, to draw the row in its font.
        let postScriptName: String
    }

    let families: [Family]

    /// The name of libghostty's built-in font.
    static let builtInName = "JetBrains Mono"

    /// CoreText is safe off the main thread, so the Settings pane reads
    /// this in a task. The task also opens the font of each row, so the menu
    /// does not open them on the main thread (about 0.1 s for 40 fonts, the
    /// first time).
    static func load() -> TerminalFontCatalog {
        let catalog = monospacedFamilies()
        for family in catalog.families {
            _ = CTFontCreateWithName(family.postScriptName as CFString, 0, nil)
        }
        return catalog
    }

    private static func monospacedFamilies() -> TerminalFontCatalog {
        let traits = [kCTFontSymbolicTrait: CTFontSymbolicTraits.traitMonoSpace.rawValue]
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary)
        let collection = CTFontCollectionCreateWithFontDescriptors([descriptor] as CFArray, nil)
        let members = (CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor]) ?? []
        return TerminalFontCatalog(members: members.compactMap { member in
            guard let family = CTFontDescriptorCopyAttribute(member, kCTFontFamilyNameAttribute) as? String,
                  let name = CTFontDescriptorCopyAttribute(member, kCTFontNameAttribute) as? String
            else { return nil }
            let traits = CTFontDescriptorCopyAttribute(member, kCTFontTraitsAttribute) as? [CFString: Any] ?? [:]
            let symbolic = CTFontSymbolicTraits(rawValue: (traits[kCTFontSymbolicTrait] as? UInt32) ?? 0)
            return Member(
                family: family,
                postScriptName: name,
                weight: (traits[kCTFontWeightTrait] as? Double) ?? 0,
                isBoldOrItalic: !symbolic.isDisjoint(with: [.traitBold, .traitItalic])
            )
        })
    }

    struct Member {
        let family: String
        let postScriptName: String
        /// CoreText's weight, -1 to 1: 0 is regular.
        let weight: Double
        let isBoldOrItalic: Bool
    }

    /// One row for each family, drawn with its upright member nearest to the
    /// regular weight. The traits, not the style name, which CoreText gives
    /// in the user's language.
    /// A hidden system family (a name that starts with a dot), the built-in
    /// font and a name that the config line cannot hold are left out.
    init(members: [Member]) {
        var byName: [String: Family] = [:]
        var bestMember: [String: Member] = [:]
        for member in members {
            let name = member.family
            guard !name.hasPrefix("."), name != Self.builtInName, TerminalSettings.canWrite(fontFamily: name) else { continue }
            if let best = bestMember[name], !Self.isBetter(member, than: best) { continue }
            bestMember[name] = member
            byName[name] = Family(name: name, postScriptName: member.postScriptName)
        }
        families = byName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func isBetter(_ member: Member, than other: Member) -> Bool {
        if member.isBoldOrItalic != other.isBoldOrItalic { return !member.isBoldOrItalic }
        return abs(member.weight) < abs(other.weight)
    }

    init(families: [Family]) {
        self.families = families
    }
}
